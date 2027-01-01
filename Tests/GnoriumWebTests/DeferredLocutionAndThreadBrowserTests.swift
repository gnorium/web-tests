import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Headless Chrome verification for deferred locution failure/retry UI,
/// pre-deferred instance selection parity, persistent explicit instance
/// selection across thread refreshes, and stale in-flight thread GET
/// invalidation after inline revision rejection.
@Suite("Deferred locution and thread lifecycle", .serialized)
struct DeferredLocutionAndThreadBrowserTests {
  static let sessionsTable = "bibliographic_arbitration_sessions"

  private static func sessionTrace(text: String, roundLabel: String) -> [[String: String]] {
    [
      ["type": "task_prompt_instance", "content": "Answer this query about \(roundLabel)."],
      ["type": "chat_template_input", "content": "<｜User｜>Check \(roundLabel)."],
      ["type": "thinking", "content": "Inspecting \(roundLabel) carefully."],
      ["type": "text", "content": text],
      ["type": "chat_template_output", "content": text, "end": "<｜end▁of▁sentence｜>"],
    ]
  }

  private static func removeMadrigalLocutions(_ madrigalID: String) {
    _ = try? TestAdmin.query("""
      BEGIN;
      DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
      DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
      DELETE FROM locutions WHERE locutable_id = '\(madrigalID)' AND kind = 'reply';
      UPDATE locutions SET arbitration_session_id = NULL WHERE locutable_id = '\(madrigalID)';
      \(SessionTrace.delete(table: Self.sessionsTable, where: "locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)'"))
      DELETE FROM bibliographic_arbitration_sessions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
      DELETE FROM locutions WHERE locutable_id = '\(madrigalID)' AND parent_id IS NOT NULL;
      DELETE FROM locutions WHERE locutable_id = '\(madrigalID)';
      COMMIT;
      """)
  }

  // MARK: - Deferred Load Failure / Missing Fragment Error & Retry + Working Raw Toggle

  @Test(arguments: [BrowserEngine.chrome])
  func deferredReplyFailureShowsErrorAndRetryLoadsSessions(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let callID = UUID().uuidString
    let sessionID = UUID().uuidString
    let replyID = UUID().uuidString
    let expectedAnswer = "Deferred retry loaded the recorded session cleanly."

    do {
      let adminID = try admin.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(callID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  '@gnorium Verify deferred retry handling.', 'call', 'done', 'Verify deferred retry handling.', now() - interval '3 minutes');
        INSERT INTO bibliographic_arbitration_sessions (id, call_locution_id, locutable_type, locutable_id,
          instance, provider, model, result, committed_by_user_id, duration_ms, created_at, finished_at)
          VALUES ('\(sessionID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  1, 'deepseek', 'deepseek-flash', 'passed', '\(adminID)', 1800, now() - interval '2 minutes', now() - interval '1 minute');
        \(try SessionTrace.append(Self.sessionTrace(text: expectedAnswer, roundLabel: "retry-check"), table: Self.sessionsTable, id: sessionID))
        UPDATE locutions SET arbitration_session_id = '\(sessionID)' WHERE id = '\(callID)';
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, kind, arbitration_session_id, created_at)
          VALUES ('\(replyID)', 'bibliographic_madrigal', '\(madrigalID)',
                  (SELECT id FROM users WHERE username = 'gnorium'), '\(callID)', '\(expectedAnswer)', 'reply', '\(sessionID)', now() - interval '1 minute');
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.search.includes('wave35=defer-retry')) {
            const RealFetch = window.fetch.bind(window);
            window.__deferMode = 'fail503';
            window.__deferCalls = 0;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (url.includes('part=locution')) {
                window.__deferCalls += 1;
                if (window.__deferMode === 'fail503') {
                  return Promise.resolve(new Response('Service Unavailable', {
                    status: 503,
                    headers: { 'Content-Type': 'text/plain' }
                  }));
                }
                if (window.__deferMode === 'empty200') {
                  return Promise.resolve(new Response('<div></div>', {
                    status: 200,
                    headers: { 'Content-Type': 'text/html; charset=utf-8' }
                  }));
                }
              }
              return RealFetch(input, init);
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "?wave35=defer-retry")
        let reply = page.locator("#locution-\(replyID)")
        let deferred = reply.locator(".locution-deferred")

        // Expand the folded deferred reply while `part=locution` fails with 503.
        try await reply.locator(".locution-collapse").click()

        let errorAlert = deferred.locator(".locution-deferred-error")
        let retryButton = deferred.locator(".locution-deferred-retry")
        try await expect(errorAlert, timeout: .seconds(15)).toBeVisible()
        try await expect(errorAlert).toHaveAttribute("role", "alert")
        try await expect(errorAlert).toContainText("The sessions could not be loaded.")
        try await expect(deferred.locator(".rotating-spoked-ring-sector-view")).toHaveCount(0)
        try await expect(deferred).toHaveAttribute("data-defer-failed", "true")
        try await expect(retryButton).toBeVisible()
        try await expect(retryButton).toHaveText("Retry")

        // Attempt 2: HTTP 200 missing the expected `.locution-fragment` also surfaces the error + Retry control.
        _ = try await page.evaluate("(() => { window.__deferMode = 'empty200'; return true; })()", as: Bool.self)
        let callsBeforeEmpty = try await page.evaluate("window.__deferCalls", as: Int.self)
        try await retryButton.click()
        let emptySettled = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 120 && window.__deferCalls <= \(callsBeforeEmpty); i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__deferCalls > \(callsBeforeEmpty);
          })()
          """, as: Bool.self)
        #expect(emptySettled, "Retry must issue a fresh part=locution request")
        try await expect(errorAlert, timeout: .seconds(15)).toBeVisible()
        try await expect(deferred.locator(".rotating-spoked-ring-sector-view")).toHaveCount(0)

        // Attempt 3: real server fragment succeeds and replaces the error slot with the session.
        _ = try await page.evaluate("(() => { window.__deferMode = 'real'; return true; })()", as: Bool.self)
        try await retryButton.click()
        try await expect(deferred, timeout: .seconds(15)).toHaveCount(0)
        let session = reply.locator(".computorium-session-view")
        try await expect(session, timeout: .seconds(15)).toHaveCount(1)
        try await expect(session).toContainText(expectedAnswer)

        // Sibling footer Raw toggle works after deferred fragment mounts.
        let rawButton = reply.locator(".reactions-raw-info .computorium-session-raw-toggle button")
        try await rawButton.click()
        try await expect(session, timeout: .seconds(15)).toHaveAttribute("data-raw-view", "true")
        try await expect(session.locator(".chat-template-raw-view").first).toBeVisible()
        try await rawButton.click()
        try await expect(session, timeout: .seconds(15)).toHaveAttribute("data-raw-view", "false")

        try await page.expectNoErrors(ignoring: ["part=locution", "Fragment load", "503"])
      }
    } catch {
      Self.removeMadrigalLocutions(madrigalID)
      scratch.remove()
      try await admin.remove(after: error)
    }

    Self.removeMadrigalLocutions(madrigalID)
    scratch.remove()
    try await admin.remove()
  }

  // MARK: - Instance Selection Before Deferred Fragment Arrives

  @Test(arguments: [BrowserEngine.chrome])
  func instanceSelectionBeforeDeferredLoadAppliesChosenInstanceOnArrival(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let callID = UUID().uuidString
    let session1ID = UUID().uuidString
    let session2ID = UUID().uuidString
    let replyID = UUID().uuidString
    let instance1Answer = "Instance one trace answer."
    let instance2Answer = "Instance two trace answer."

    do {
      let adminID = try admin.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(callID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  '@gnorium Compare instances before deferred load.', 'call', 'done', 'Compare instances before deferred load.', now() - interval '5 minutes');
        INSERT INTO bibliographic_arbitration_sessions (id, call_locution_id, locutable_type, locutable_id,
          instance, provider, model, result, committed_by_user_id, duration_ms, created_at, finished_at)
          VALUES ('\(session1ID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  1, 'deepseek', 'deepseek-flash', 'failed', '\(adminID)', 1100, now() - interval '4 minutes', now() - interval '3 minutes'),
                 ('\(session2ID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  2, 'deepseek', 'deepseek-flash', 'passed', '\(adminID)', 1900, now() - interval '2 minutes', now() - interval '1 minute');
        \(try SessionTrace.append(Self.sessionTrace(text: instance1Answer, roundLabel: "instance-1"), table: Self.sessionsTable, id: session1ID))
        \(try SessionTrace.append(Self.sessionTrace(text: instance2Answer, roundLabel: "instance-2"), table: Self.sessionsTable, id: session2ID))
        UPDATE locutions SET arbitration_session_id = '\(session2ID)' WHERE id = '\(callID)';
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, kind, arbitration_session_id, created_at)
          VALUES ('\(replyID)', 'bibliographic_madrigal', '\(madrigalID)',
                  (SELECT id FROM users WHERE username = 'gnorium'), '\(callID)', '\(instance2Answer)', 'reply', '\(session2ID)', now() - interval '1 minute');
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.search.includes('wave35=preselect-defer')) {
            const RealFetch = window.fetch.bind(window);
            window.__deferWaiting = 0;
            window.__deferGate = new Promise(resolve => { window.__releaseDefer = resolve; });
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=locution')) return RealFetch(input, init);
              window.__deferWaiting += 1;
              return RealFetch(input, init).then(async response => {
                const text = await response.text();
                const contentType = response.headers.get('Content-Type') || 'text/html; charset=utf-8';
                await window.__deferGate;
                return new Response(text, {
                  status: response.status,
                  statusText: response.statusText,
                  headers: { 'Content-Type': contentType }
                });
              });
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "?wave35=preselect-defer")
        let reply = page.locator("#locution-\(replyID)")
        let pager = reply.locator(".locution-pages-nav")

        // Expand reply so footer pager is visible while deferred load is held pending.
        try await reply.locator(".locution-collapse").click()
        let deferInFlight = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 120 && window.__deferWaiting < 1; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__deferWaiting >= 1;
          })()
          """, as: Bool.self)
        #expect(deferInFlight, "Deferred part=locution fetch must be in flight before pager interaction")

        try await expect(reply.locator(".locution-deferred")).toHaveCount(1)
        try await expect(reply.locator(".locution-page")).toHaveCount(0)
        try await expect(pager).toHaveAttribute("data-count", "2")
        try await expect(pager).toHaveAttribute("data-index", "2")

        // Select instance 1 BEFORE deferred session pages exist in the DOM.
        try await pager.locator(".pagination-prev").click()
        try await expect(pager).toHaveAttribute("data-index", "1")
        try await expect(pager.locator(".page-box")).toHaveValue("1")
        try await expect(pager.locator(".pagination-prev")).toBeDisabled()

        // Release deferred fragment and confirm instance 1 (NOT default latest instance 2) is shown.
        _ = try await page.evaluate("(() => { window.__releaseDefer(); return true; })()", as: Bool.self)
        try await expect(reply.locator(".locution-deferred"), timeout: .seconds(15)).toHaveCount(0)
        try await expect(reply.locator(".locution-page"), timeout: .seconds(15)).toHaveCount(2)

        let visiblePage = reply.locator(".locution-page:not([hidden])")
        try await expect(visiblePage).toHaveCount(1)
        try await expect(visiblePage).toHaveAttribute("data-page", "1")
        try await expect(reply.locator(".locution-page").first).toHaveAttribute("data-page", "1")
        try await expect(visiblePage).toContainText(instance1Answer)
        try await expect(reply.locator(".locution-page[data-page='2']")).toBeHidden()
        try await expect(pager).toHaveAttribute("data-index", "1")
        try await expect(pager.locator(".page-box")).toHaveValue("1")

        // Switching forward to instance 2 still reveals instance 2 cleanly.
        try await pager.locator(".pagination-next").click()
        try await expect(visiblePage).toHaveAttribute("data-page", "2")
        try await expect(visiblePage).toContainText(instance2Answer)
        try await page.expectNoErrors()
      }
    } catch {
      Self.removeMadrigalLocutions(madrigalID)
      scratch.remove()
      try await admin.remove(after: error)
    }

    Self.removeMadrigalLocutions(madrigalID)
    scratch.remove()
    try await admin.remove()
  }

  // MARK: - Explicit Instance Selection Survives Repeated Thread Refresh

  @Test(arguments: [BrowserEngine.chrome])
  func explicitInstanceSwitchSurvivesRepeatedThreadRefreshWithoutSnappingBack(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: reader) }
    catch { try await reader.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let locutionID = UUID().uuidString
    let graftedLocutionID = UUID().uuidString
    let instance1Body = "Original first reading of folio 1."
    let instance2Body = "Revised second reading of folio 1."

    do {
      let readerID = try reader.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(readerID)',
                  '\(instance2Body)', 2, now() - interval '3 minutes');
        INSERT INTO locution_instances (id, locution_id, instance, body, superseded_by, superseded_at)
          VALUES (gen_random_uuid(), '\(locutionID)', 1, '\(instance1Body)', '\(readerID)', now() - interval '2 minutes');
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { page in
        try await page.addInitScript("""
          if (location.search.includes('wave35=target-persist')) {
            const RealFetch = window.fetch.bind(window);
            window.__threadFetchDone = 0;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=thread')) return RealFetch(input, init);
              return RealFetch(input, init).then(response => {
                response.clone().text().finally(() => { window.__threadFetchDone += 1; });
                return response;
              });
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "?wave35=target-persist#locution-\(locutionID)-instance-1")
        let locution = page.locator("#locution-\(locutionID)")
        let pager = locution.locator(".locution-pages-nav")
        let shown = locution.locator(".locution-page:not([hidden]) .locution-body-rendered")

        // Initial deep-link reveals instance 1.
        try await expect(pager, timeout: .seconds(15)).toHaveAttribute("data-index", "1")
        try await expect(shown).toHaveText(instance1Body)

        // Explicitly switch to instance 2.
        try await pager.locator(".pagination-next").click()
        try await expect(pager).toHaveAttribute("data-index", "2")
        try await expect(shown).toHaveText(instance2Body)
        let syncedHash = try await page.evaluate("location.hash", as: String.self)
        #expect(syncedHash == "#locution-\(locutionID)-instance-2")

        // Insert a second locution so ThreadEvents.refresh() grafts and re-runs LocutionPagesHydration.hydrate().
        _ = try TestAdmin.query("""
          INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
            VALUES ('\(graftedLocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(readerID)',
                    'Subsequent note triggering re-hydration.', 1, now() - interval '10 seconds')
          """)

        let refreshDone = try await page.evaluate("""
          (async () => {
            const before = window.__threadFetchDone;
            document.dispatchEvent(new Event('visibilitychange'));
            for (let i = 0; i < 120 && window.__threadFetchDone <= before; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchDone > before;
          })()
          """, as: Bool.self)
        #expect(refreshDone, "ThreadEvents.refresh() must complete after visibilitychange")

        // Newly grafted entry is present AND instance 2 stayed selected without snapping back to instance 1.
        try await expect(page.locator("#locution-\(graftedLocutionID)"), timeout: .seconds(15)).toHaveCount(1)
        try await expect(pager).toHaveAttribute("data-index", "2")
        try await expect(locution.locator(".locution-page:not([hidden])")).toHaveAttribute("data-page", "2")
        try await expect(shown).toHaveText(instance2Body)
        try await page.expectNoErrors()
      }
    } catch {
      Self.removeMadrigalLocutions(madrigalID)
      scratch.remove()
      try await reader.remove(after: error)
    }

    Self.removeMadrigalLocutions(madrigalID)
    scratch.remove()
    try await reader.remove()
  }

  // MARK: - Stale In-Flight Thread GET Cannot Undo Successful Rejection

  @Test(arguments: [BrowserEngine.chrome])
  func staleInFlightThreadRefreshCannotUndoSuccessfulRejection(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    do {
      let revisionID = try scratch.addOpenRevision()
      let verdictID = "revision-\(revisionID)-verdict-1"

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.search.includes('wave35=stale-reject')) {
            const RealFetch = window.fetch.bind(window);
            window.__threadGets = 0;
            window.__staleGetCaptured = false;
            window.__freshGetStarted = false;
            window.__freshGetDone = false;
            window.__staleGetGate = new Promise(resolve => { window.__releaseStaleGet = resolve; });
            window.__freshGetGate = new Promise(resolve => { window.__releaseFreshGet = resolve; });
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=thread')) return RealFetch(input, init);
              window.__threadGets += 1;
              const callIndex = window.__threadGets;
              if (callIndex === 1) {
                // Capture pre-rejection HTML immediately, then hold until after Reject succeeds.
                return RealFetch(input, init).then(async response => {
                  const text = await response.text();
                  const contentType = response.headers.get('Content-Type') || 'text/html; charset=utf-8';
                  window.__staleGetCaptured = true;
                  await window.__staleGetGate;
                  return new Response(text, {
                    status: response.status,
                    statusText: response.statusText,
                    headers: { 'Content-Type': contentType }
                  });
                });
              }
              if (callIndex === 2) {
                // Hold trailing post-rejection refresh briefly so we assert stale GET #1 was discarded on its own.
                window.__freshGetStarted = true;
                return RealFetch(input, init).then(async response => {
                  const text = await response.text();
                  const contentType = response.headers.get('Content-Type') || 'text/html; charset=utf-8';
                  await window.__freshGetGate;
                  window.__freshGetDone = true;
                  return new Response(text, {
                    status: response.status,
                    statusText: response.statusText,
                    headers: { 'Content-Type': contentType }
                  });
                });
              }
              return RealFetch(input, init);
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "?wave35=stale-reject")
        _ = try await page.evaluate("(() => { window.__notReloaded = true; return true; })()", as: Bool.self)

        let suggestion = page.locator(".thread-timeline #revision-\(revisionID)")
        let rejectButton = suggestion.locator("form.thread-verdict[action$='/reject'] button[type='submit']")
        let verdictEntries = page.locator(".thread-timeline .thread-entry[id='\(verdictID)']")

        try await expect(suggestion).toHaveCount(1)
        try await expect(rejectButton).toHaveCount(1)
        try await expect(verdictEntries).toHaveCount(0)

        // 1. Start a pre-rejection `ThreadEvents.refresh()` GET and wait until it has captured the old HTML.
        let staleCaptured = try await page.evaluate("""
          (async () => {
            document.dispatchEvent(new Event('visibilitychange'));
            for (let i = 0; i < 120 && !window.__staleGetCaptured; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__staleGetCaptured === true;
          })()
          """, as: Bool.self)
        #expect(staleCaptured, "Pre-rejection ?part=thread GET must be captured before clicking Reject")

        // 2. Click inline Reject while GET #1 is still in flight; POST succeeds and mutates DOM locally.
        try await rejectButton.click()
        try await expect(verdictEntries, timeout: .seconds(15)).toHaveCount(1)
        try await expect(suggestion.locator("form.thread-verdict")).toHaveCount(0)
        try await expect(suggestion.locator(".action-gate-view")).toHaveCount(0)

        // 3. Release stale GET #1 (carrying old pre-rejection HTML) while holding fresh GET #2.
        let staleSettledAndFreshQueued = try await page.evaluate("""
          (async () => {
            window.__releaseStaleGet();
            for (let i = 0; i < 120 && !window.__freshGetStarted; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__freshGetStarted === true;
          })()
          """, as: Bool.self)
        #expect(staleSettledAndFreshQueued, "Releasing stale GET #1 must trigger the queued post-mutation refresh")

        // Stale GET #1 must have been discarded: rejected event remains and obsolete verdict gate is NOT restored.
        try await expect(verdictEntries).toHaveCount(1)
        try await expect(suggestion.locator("form.thread-verdict")).toHaveCount(0)
        try await expect(suggestion.locator(".action-gate-view")).toHaveCount(0)

        // 4. Release trailing fresh GET #2 and verify final settled state without page reload.
        let freshDone = try await page.evaluate("""
          (async () => {
            window.__releaseFreshGet();
            for (let i = 0; i < 120 && !window.__freshGetDone; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__freshGetDone === true;
          })()
          """, as: Bool.self)
        #expect(freshDone, "Trailing post-mutation refresh must complete cleanly")

        try await expect(verdictEntries).toHaveCount(1)
        try await expect(suggestion.locator("form.thread-verdict")).toHaveCount(0)
        try await expect(suggestion.locator(".action-gate-view")).toHaveCount(0)
        #expect(try await page.evaluate("window.__notReloaded === true", as: Bool.self))
        try await page.expectNoErrors()
      }
    } catch {
      scratch.remove()
      try await admin.remove(after: error)
    }

    scratch.remove()
    try await admin.remove()
  }

  // MARK: - Implicit Cross-Tab Composer Draft Persistence

  @Test(arguments: [BrowserEngine.chrome])
  func implicitCrossTabComposerDraftShowsNoConflictBanner(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)

        let draftKey = try await page.evaluate("""
          (() => {
            const form = document.querySelector('#thread-form');
            const scope = document.querySelector('.thread-section[data-draft-scope]')?.getAttribute('data-draft-scope')
              || document.querySelector('.thread-view[data-draft-scope]')?.getAttribute('data-draft-scope')
              || document.body.getAttribute('data-draft-scope')
              || 'anon';
            const locAnchor = form?.closest('[data-draft-key]')
              || document.querySelector('.thread-view')?.closest('[data-draft-key]')
              || document.querySelector('[data-draft-key]');
            const loc = locAnchor?.getAttribute('data-draft-key') || window.location.pathname;
            const formScope = form?.closest('.thread-view')?.getAttribute('data-section-key')
              || document.querySelector('.thread-view[data-section-key]')?.getAttribute('data-section-key')
              || 'thread-form';
            const parentInput = form?.querySelector("input[name='parent']");
            const parent = (parentInput?.value || form?.getAttribute('data-reply-parent') || '').trim();
            const target = parent ? ('reply:' + parent) : 'top';
            return 'gnorium:locution-draft:' + scope + ':' + loc + ':' + formScope + ':' + target;
          })()
          """, as: String.self)

        _ = try await page.evaluate("""
          (() => {
            const key = \(String(data: try JSONEncoder().encode(draftKey), encoding: .utf8)!);
            localStorage.removeItem(key);
            return true;
          })()
          """, as: Bool.self)

        let composer = page.locator("#thread-locution-body")
        try await expect(composer).toHaveValue("")

        // 1. Empty composer silently restores a draft saved by another tab on storage event.
        _ = try await page.evaluate("""
          (() => {
            const key = \(String(data: try JSONEncoder().encode(draftKey), encoding: .utf8)!);
            const payload = JSON.stringify({ body: 'Draft from another tab', rev: 'other-tab-rev-1' });
            localStorage.setItem(key, payload);
            window.dispatchEvent(new StorageEvent('storage', {
              key,
              newValue: payload,
              storageArea: localStorage,
            }));
            return true;
          })()
          """, as: Bool.self)
        try await expect(composer, timeout: .seconds(5)).toHaveValue("Draft from another tab")
        try await expect(page.locator(".thread-draft-conflict")).toHaveCount(0)

        // 2. Non-empty composer stays undisturbed when another tab updates the draft; no dirty alert appears.
        try await composer.fill("Local edit in this tab")
        try await expect(composer).toHaveValue("Local edit in this tab")
        _ = try await page.evaluate("""
          (() => {
            const key = \(String(data: try JSONEncoder().encode(draftKey), encoding: .utf8)!);
            const payload = JSON.stringify({ body: 'Newer edit from other tab', rev: 'other-tab-rev-2' });
            localStorage.setItem(key, payload);
            window.dispatchEvent(new StorageEvent('storage', {
              key,
              newValue: payload,
              storageArea: localStorage,
            }));
            return true;
          })()
          """, as: Bool.self)
        try await Task.sleep(for: .milliseconds(200))
        try await expect(composer).toHaveValue("Local edit in this tab")
        try await expect(page.locator(".thread-draft-conflict")).toHaveCount(0)

        // 3. Subsequent local edit writes directly to the main draft key with zero conflict fork keys.
        try await composer.fill("Local edit in this tab updated")
        let savedAfterEdit = try await page.evaluate("""
          (() => {
            const key = \(String(data: try JSONEncoder().encode(draftKey), encoding: .utf8)!);
            const conflictKeys = Object.keys(localStorage).filter((k) => k.includes(':conflict:'));
            return JSON.stringify({ value: localStorage.getItem(key) || '', conflictCount: conflictKeys.length });
          })()
          """, as: String.self)
        #expect(savedAfterEdit.contains("Local edit in this tab updated"))
        #expect(savedAfterEdit.contains("\"conflictCount\":0"))
        try await expect(page.locator(".thread-draft-conflict")).toHaveCount(0)

        _ = try await page.evaluate("""
          (() => {
            const key = \(String(data: try JSONEncoder().encode(draftKey), encoding: .utf8)!);
            localStorage.removeItem(key);
            return true;
          })()
          """, as: Bool.self)
        try await page.expectNoErrors()
      }
    } catch {
      scratch.remove()
      try await admin.remove(after: error)
    }

    scratch.remove()
    try await admin.remove()
  }
}
