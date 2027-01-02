import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Browser tests for recovered toggle hydration and timeline replacement pruning:
/// 1. When an admin recovers a discarded human locution while a non-admin
///    reader already has the thread open, `ThreadEvents.refresh()` inserts the
///    recovered `.locution-markdown-toggle` directly and hydrates it via
///    `ToggleButtonHydration.hydrate(in: readControl)`. Root-self hydration
///    binds the control so clicking it switches the locution to raw Markdown
///    and back cleanly without double-firing across subsequent refreshes.
/// 2. Repeated in-place `?locate=` timeline replacements across a multi-page
///    thread prune disconnected toggle controllers and keep newly mounted
///    Markdown toggles cleanly bound and responsive on every page.
@Suite("Toggle recovery and timeline replacement", .serialized)
struct ToggleRecoveryAndLeakTests {
  static let rawMarkdown = "The **catchword** on folio 1 uses `italic`."
  static let renderedMarkdown = "The catchword on folio 1 uses italic."

  @Test(arguments: [BrowserEngine.chrome])
  func recoveredLocutionMarkdownToggleSwitchesToRawAfterThreadRefresh(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let author: TestAdmin
    do { author = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch { try await admin.remove(after: error) }
    let reader: TestAdmin
    do { reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch {
      try? await author.remove()
      try await admin.remove(after: error)
    }
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: author) }
    catch {
      try? await reader.remove()
      try? await author.remove()
      try await admin.remove(after: error)
    }

    let madrigalID = scratch.madrigalID
    let locutionID = UUID().uuidString

    func removeLocutions() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)' AND parent_id IS NOT NULL;
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)';
        COMMIT;
        """)
    }

    do {
      let authorID = try author.column("id")
      _ = try TestAdmin.query("""
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, discarded_at, discarded_by, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(authorID)',
                  '\(Self.rawMarkdown)', 1, now() - interval '1 minute', '\(admin.username)', now() - interval '2 minutes')
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { pageReader in
        try await pageReader.addInitScript("""
          if (location.hash === '#toggle-recovery') {
            const RealFetch = window.fetch.bind(window);
            window.__threadFetchDone = 0;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=thread')) return RealFetch(input, init);
              return RealFetch(input, init).then(response => {
                response.clone().text().catch(() => {}).finally(() => { window.__threadFetchDone += 1; });
                return response;
              });
            };
          }
          """)

        try await pageReader.openHydrated(scratch.madrigalPath + "#toggle-recovery")
        try await expect(pageReader.locator("body"), timeout: .seconds(15))
          .toHaveAttribute("data-locate-bound", "true")

        // 1. Reader initially sees the discarded locution withheld with no Markdown toggle.
        let readerLocution = pageReader.locator("#locution-\(locutionID)")
        try await expect(readerLocution.locator(".locution-body")).toHaveAttribute("data-withheld", "true")
        try await expect(readerLocution.locator(".locution-body-rendered")).toHaveText("[discarded]")
        try await expect(readerLocution.locator(".locution-markdown-toggle")).toHaveCount(0)

        // 2. Admin recovers the discarded locution in a separate tab.
        try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { pageAdmin in
          try await pageAdmin.openHydrated(scratch.madrigalPath)
          let adminLocution = pageAdmin.locator("#locution-\(locutionID)")
          try await expect(adminLocution.locator(".locution-discarded-note")).toBeVisible()
          try await adminLocution.locator(".reactions-actions-trigger").click()
          try await adminLocution.locator(".locution-recover").click()
          try await expect(adminLocution.locator(".locution-discarded-note"), timeout: .seconds(15)).toHaveCount(0)
          try await expect(pageAdmin.locator("html"), timeout: .seconds(20))
            .toHaveAttribute("data-wasm-status", "started")
          try await pageAdmin.expectNoErrors()
        }

        // 3. Reader tab returns and triggers `ThreadEvents.refresh()` in place.
        let refresh1Done = try await pageReader.evaluate("""
          (async () => {
            document.dispatchEvent(new Event('visibilitychange'));
            for (let i = 0; i < 120 && window.__threadFetchDone < 1; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchDone >= 1;
          })()
          """, as: Bool.self)
        #expect(refresh1Done, "ThreadEvents.refresh() must complete after visibilitychange")

        let toggle = readerLocution.locator(".locution-markdown-toggle")
        let toggleButton = toggle.locator("button")
        let rendered = readerLocution.locator(".locution-body-rendered")
        let raw = readerLocution.locator(".locution-body-raw")

        try await expect(readerLocution.locator(".locution-body"), timeout: .seconds(15))
          .toHaveAttribute("data-withheld", "false")
        try await expect(rendered).toHaveText(Self.renderedMarkdown)
        try await expect(toggle).toHaveCount(1)
        try await expect(toggle).toHaveAttribute("data-toggle-button", "true")
        try await expect(toggle).toHaveAttribute("data-toggle-hydrated", "true")
        try await expect(toggle).toHaveAttribute("data-pressed", "false")
        try await expect(toggleButton).toHaveAttribute("aria-pressed", "false")
        try await expect(rendered).toBeVisible()
        try await expect(raw).toBeHidden()

        // 4. Clicking the newly inserted Markdown toggle switches to raw Markdown.
        try await toggleButton.click()
        try await expect(readerLocution).toHaveAttribute("data-raw", "true")
        try await expect(toggle).toHaveAttribute("data-pressed", "true")
        try await expect(toggleButton).toHaveAttribute("aria-pressed", "true")
        try await expect(raw).toBeVisible()
        try await expect(raw).toHaveText(Self.rawMarkdown)
        try await expect(rendered).toBeHidden()

        // 5. Clicking a second time switches cleanly back to rendered Markdown.
        try await toggleButton.click()
        try await expect(readerLocution).toHaveAttribute("data-raw", "false")
        try await expect(toggle).toHaveAttribute("data-pressed", "false")
        try await expect(toggleButton).toHaveAttribute("aria-pressed", "false")
        try await expect(rendered).toBeVisible()
        try await expect(raw).toBeHidden()

        // 6. A subsequent redundant refresh must keep the toggle bound once (never double-bound).
        let refresh2Done = try await pageReader.evaluate("""
          (async () => {
            document.dispatchEvent(new Event('visibilitychange'));
            for (let i = 0; i < 120 && window.__threadFetchDone < 2; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchDone >= 2;
          })()
          """, as: Bool.self)
        #expect(refresh2Done, "Second redundant ThreadEvents.refresh() must complete")

        try await toggleButton.click()
        try await expect(readerLocution).toHaveAttribute("data-raw", "true")
        try await expect(raw).toBeVisible()
        try await toggleButton.click()
        try await expect(readerLocution).toHaveAttribute("data-raw", "false")
        try await expect(rendered).toBeVisible()

        try await pageReader.expectNoErrors()
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try? await reader.remove()
      try? await author.remove()
      try await admin.remove(after: error)
    }

    removeLocutions()
    scratch.remove()
    try await reader.remove()
    try await author.remove()
    try await admin.remove()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func multiPageLocateReplacementsHydrateAndToggleCleanlyAcrossSwaps(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let page1LocutionID = UUID().uuidString
    let page2LocutionID = UUID().uuidString
    let page1Markdown = "Page one **bold** note."
    let page2Markdown = "Page two *italic* note."

    func removeLocutions() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)' AND parent_id IS NOT NULL;
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)';
        COMMIT;
        """)
    }

    do {
      let contributorID = try contributor.column("id")
      var values: [String] = [
        "('\(page1LocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', '\(page1Markdown)', 1, now() - interval '200 minutes')"
      ]
      for i in 1...99 {
        let fillerID = UUID().uuidString
        let minutesAgo = 200 - i
        values.append(
          "('\(fillerID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', 'Filler note \(i).', 1, now() - interval '\(minutesAgo) minutes')"
        )
      }
      values.append(
        "('\(page2LocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', '\(page2Markdown)', 1, now() - interval '1 minute')"
      )
      _ = try TestAdmin.query("""
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
        VALUES \(values.joined(separator: ",\n       "))
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(page.locator("body"), timeout: .seconds(15))
          .toHaveAttribute("data-locate-bound", "true")

        let locutionsSection = page.locator(".disputorium-core-locutions .thread-section")
        try await expect(locutionsSection).toHaveAttribute("data-pages", "2")
        try await expect(locutionsSection).toHaveAttribute("data-page", "2")
        try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(0)

        for _ in 0..<3 {
          // Jump to page 1 via in-place `?locate=` timeline replacement.
          _ = try await page.evaluate("(() => { window.location.hash = '#locution-\(page1LocutionID)'; return true; })()", as: Bool.self)
          try await expect(locutionsSection, timeout: .seconds(15)).toHaveAttribute("data-page", "1")
          let page1Entry = page.locator("#locution-\(page1LocutionID)")
          try await expect(page1Entry).toHaveCount(1)
          try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(0)

          let allPage1Hydrated = try await page.evaluate("""
            (() => {
              const toggles = [...document.querySelectorAll('.disputorium-core-locutions .thread-timeline .locution-markdown-toggle')];
              return toggles.length === 100 && toggles.every(t => t.getAttribute('data-toggle-hydrated') === 'true');
            })()
            """, as: Bool.self)
          #expect(allPage1Hydrated, "All 100 page-1 Markdown toggles must be hydrated after ?locate= replacement")

          let page1Button = page1Entry.locator(".locution-markdown-toggle button")
          try await page1Button.click()
          try await expect(page1Entry).toHaveAttribute("data-raw", "true")
          try await expect(page1Entry.locator(".locution-body-raw")).toBeVisible()
          try await expect(page1Entry.locator(".locution-body-raw")).toHaveText(page1Markdown)
          try await page1Button.click()
          try await expect(page1Entry).toHaveAttribute("data-raw", "false")
          try await expect(page1Entry.locator(".locution-body-rendered")).toBeVisible()

          // Jump back to page 2 via in-place `?locate=` timeline replacement.
          _ = try await page.evaluate("(() => { window.location.hash = '#locution-\(page2LocutionID)'; return true; })()", as: Bool.self)
          try await expect(locutionsSection, timeout: .seconds(15)).toHaveAttribute("data-page", "2")
          let page2Entry = page.locator("#locution-\(page2LocutionID)")
          try await expect(page2Entry).toHaveCount(1)
          try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(0)
          try await expect(page2Entry.locator(".locution-markdown-toggle")).toHaveAttribute("data-toggle-hydrated", "true")

          let page2Button = page2Entry.locator(".locution-markdown-toggle button")
          try await page2Button.click()
          try await expect(page2Entry).toHaveAttribute("data-raw", "true")
          try await expect(page2Entry.locator(".locution-body-raw")).toBeVisible()
          try await expect(page2Entry.locator(".locution-body-raw")).toHaveText(page2Markdown)
          try await page2Button.click()
          try await expect(page2Entry).toHaveAttribute("data-raw", "false")
          try await expect(page2Entry.locator(".locution-body-rendered")).toBeVisible()
        }

        try await page.expectNoErrors()
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try await contributor.remove(after: error)
    }

    removeLocutions()
    scratch.remove()
    try await contributor.remove()
  }

  /// Submitting an unchanged stale locution tab or replacing its composer on a
  /// live thread refresh must never overwrite a newer draft persisted by
  /// another tab for the same thread.
  @Test(arguments: [BrowserEngine.chrome])
  func staleLocutionTabSubmitAndComposerReplacementPreserveNewerDraft(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }

    func removeLocutions() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(scratch.madrigalID)');
        DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(scratch.madrigalID)');
        DELETE FROM locutions WHERE locutable_id = '\(scratch.madrigalID)' AND parent_id IS NOT NULL;
        DELETE FROM locutions WHERE locutable_id = '\(scratch.madrigalID)';
        COMMIT;
        """)
    }

    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { tabA in
        try await tabA.openHydrated(scratch.madrigalPath)
        let bodyA = tabA.locator("#thread-locution-body")
        try await bodyA.fill("Draft X locution body")

        let draftKey = try await tabA.evaluate(
          """
          (() => {
            const keys = Object.keys(localStorage).filter((k) => k.startsWith('gnorium:locution-draft:') && k.includes('\(scratch.madrigalID)'));
            return keys[0] || '';
          })()
          """, as: String.self)
        #expect(!draftKey.isEmpty, "Locution draft should be saved in localStorage")

        // Tab B restores Draft X and edits to newer Draft Y.
        let tabB = try await tabA.context.newPage()
        tabB.defaultTimeout = gnorium.defaultTimeout
        try await tabB.setViewport(.desktop)
        try await tabB.openHydrated(scratch.madrigalPath)
        let bodyB = tabB.locator("#thread-locution-body")
        try await expect(bodyB, timeout: .seconds(15)).toHaveValue("Draft X locution body")
        try await bodyB.fill("Draft Y newer locution body")

        var storedY = ""
        for _ in 0..<20 {
          storedY = try await tabB.evaluate("localStorage.getItem('\(draftKey)') || ''", as: String.self)
          if storedY.contains("Draft Y newer locution body") { break }
          try await Task.sleep(for: .milliseconds(150))
        }
        #expect(storedY.contains("Draft Y newer locution body"))

        // 1. Trigger a live composer availability change on stale Tab A via ThreadEvents.refresh().
        let refreshCompleted = try await tabA.evaluate(
          """
          (async () => {
            const realFetch = window.fetch.bind(window);
            let done = false;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=thread')) return realFetch(input, init);
              return realFetch(input, init).then(async (resp) => {
                const html = await resp.text();
                // Toggle composer disabled attribute in incoming fragment to exercise syncComposer replacement.
                const patched = html.replace('id="thread-locution-body"', 'id="thread-locution-body" disabled="disabled"');
                done = true;
                return new Response(patched, { status: 200, headers: { 'Content-Type': 'text/html' } });
              });
            };
            document.dispatchEvent(new Event('visibilitychange'));
            for (let i = 0; i < 60 && !done; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => setTimeout(r, 200));
            window.fetch = realFetch;
            return done;
          })()
          """, as: Bool.self)
        #expect(refreshCompleted)
        let afterComposerSwap = try await tabB.evaluate("localStorage.getItem('\(draftKey)') || ''", as: String.self)
        #expect(afterComposerSwap.contains("Draft Y newer locution body"), "Live composer replacement on stale tab must preserve Tab B's newer draft")

        // 2. Reopen Tab A on Draft X, restore Draft Y in storage, and submit stale Tab A.
        let parsedY = afterComposerSwap
        _ = try await tabA.evaluate(
          """
          (() => {
            const obj = JSON.parse(localStorage.getItem('\(draftKey)') || '{}');
            obj.body = 'Draft X locution body';
            obj.rev = 'tab-a-rev-x';
            localStorage.setItem('\(draftKey)', JSON.stringify(obj));
            return true;
          })()
          """)
        try await tabA.openHydrated(scratch.madrigalPath)
        try await expect(bodyA, timeout: .seconds(15)).toHaveValue("Draft X locution body")
        let encodedY = String(data: try JSONEncoder().encode(parsedY), encoding: .utf8)!
        _ = try await tabB.evaluate("(() => { localStorage.setItem('\(draftKey)', \(encodedY)); return true; })()")

        try await tabA.locator("#thread-form button[type='submit']").click()
        try await expect(tabA.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        let afterSubmit = try await tabB.evaluate("localStorage.getItem('\(draftKey)') || ''", as: String.self)
        #expect(afterSubmit.contains("Draft Y newer locution body"), "Submitting unchanged stale locution tab must preserve Tab B's newer draft")

        _ = try await tabB.evaluate("(() => { localStorage.removeItem('\(draftKey)'); return true; })()")
        try await tabB.expectNoErrors()
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try await contributor.remove(after: error)
    }

    removeLocutions()
    scratch.remove()
    try await contributor.remove()
  }

  /// A delayed pre-midnight `?locate=` response delivered after UTC midnight
  /// rollover closes a Tribunal sitting must never reopen the composer, edit
  /// buttons, reply buttons, or reaction picker.
  @Test(arguments: [BrowserEngine.chrome])
  func latePreMidnightLocateResponseDoesNotReopenClosedTribunal(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let contributorID = try contributor.column("id")
    let calendar = Calendar(identifier: .gregorian)
    let utc = TimeZone(secondsFromGMT: 0)!
    let parts = calendar.dateComponents(in: utc, from: Date())
    let today = String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
    let insertedTribunalID = UUID().uuidString
    let existingTribunal = try TestAdmin.query(
      "SELECT id FROM tribunals WHERE kind = 'bibliographic' AND day = '\(today)' LIMIT 1;"
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let createdTribunal = existingTribunal.isEmpty
    let tribunalID = createdTribunal ? insertedTribunalID : existingTribunal
    var insertedLocutionIDs: [String] = []

    func cleanUp() {
      if !insertedLocutionIDs.isEmpty {
        let quoted = insertedLocutionIDs.map { "'\($0)'" }.joined(separator: ",")
        _ = try? TestAdmin.query("""
          BEGIN;
          DELETE FROM reactions WHERE reactable_id IN (\(quoted));
          DELETE FROM locution_instances WHERE locution_id IN (\(quoted));
          DELETE FROM locutions WHERE id IN (\(quoted));
          COMMIT;
          """)
      }
      if createdTribunal {
        _ = try? TestAdmin.query("DELETE FROM tribunals WHERE id = '\(tribunalID)';")
      }
    }

    do {
      if createdTribunal {
        _ = try TestAdmin.query(
          "INSERT INTO tribunals (id, kind, day, created_at) VALUES ('\(tribunalID)', 'bibliographic', '\(today)', now());")
      }
      let page1ID = UUID().uuidString
      insertedLocutionIDs.append(page1ID)
      var values: [String] = [
        "('\(page1ID)', 'bibliographic_tribunal', '\(tribunalID)', '\(contributorID)', 'Page one tribunal note.', 1, now() - interval '220 minutes')"
      ]
      for i in 1...100 {
        let lid = UUID().uuidString
        insertedLocutionIDs.append(lid)
        let mins = 220 - i
        values.append(
          "('\(lid)', 'bibliographic_tribunal', '\(tribunalID)', '\(contributorID)', 'Tribunal filler \(i).', 1, now() - interval '\(mins) minutes')"
        )
      }
      _ = try TestAdmin.query("""
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
        VALUES \(values.joined(separator: ",\n       "))
        """)

      let canonicalPath = "/mission-control/tribunals/bibliographic/\(tribunalID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        // Hold the `?locate=` open-sitting response, let rollover close the sitting
        // shortly after page load, and return a closed fragment on post-rollover refresh.
        try await page.addInitScript(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            window.__heldLocate = null;
            window.__closedRefreshDone = false;
            window.__tribunalRolledOver = false;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (url.includes('locate=')) {
                return realFetch(input, init).then(async (resp) => {
                  const html = await resp.text();
                  return new Promise((resolve) => {
                    window.__heldLocate = () => resolve(new Response(html, {
                      status: 200,
                      headers: { 'Content-Type': 'text/html' }
                    }));
                  });
                });
              }
              if (window.__tribunalRolledOver && url.includes('part=thread')) {
                return realFetch(input, init).then(async (resp) => {
                  const html = await resp.text();
                  const doc = new DOMParser().parseFromString(html, 'text/html');
                  for (const sel of ['.thread-compose', '.locution-edit-button', '.locution-reply-button', '.reaction-picker-view']) {
                    for (const el of doc.querySelectorAll(sel)) el.remove();
                  }
                  const content = doc.querySelector('.thread-section-content');
                  if (content && !content.querySelector('.thread-settled')) {
                    const settled = doc.createElement('div');
                    settled.className = 'note-box-view thread-settled';
                    settled.innerHTML = '<p class="note-box-text"><span>This tribunal is no longer current; its locutions are closed.</span></p>';
                    content.appendChild(settled);
                  }
                  window.__closedRefreshDone = true;
                  return new Response(doc.body.innerHTML, {
                    status: 200,
                    headers: { 'Content-Type': 'text/html' }
                  });
                });
              }
              return realFetch(input, init);
            };
            // Schedule midnight rollover ~4000ms after `.tribunal-content[data-closes-at]`
            // enters the DOM (before WASM TribunalHydration reads the attributes) so the
            // page starts open, triggers `?locate=`, then rolls over cleanly.
            let patchedRollover = false;
            const patchRollover = () => {
              if (patchedRollover) return true;
              const root = document.querySelector('.tribunal-content[data-closes-at]');
              if (!root) return false;
              patchedRollover = true;
              const now = Date.now();
              root.setAttribute('data-server-now', String(now));
              root.setAttribute('data-closes-at', String(now + 4000));
              return true;
            };
            const obs = new MutationObserver(() => {
              if (patchRollover()) obs.disconnect();
            });
            obs.observe(document, { childList: true, subtree: true });
            document.addEventListener('DOMContentLoaded', () => {
              if (patchRollover()) obs.disconnect();
            });
          })()
          """)

        try await page.openHydrated(canonicalPath)
        try await expect(page.locator(".tribunal-content")).toHaveCount(1)

        // Start an off-page locate request while the sitting is still open.
        _ = try await page.evaluate(
          "(() => { window.location.hash = '#locution-\(page1ID)'; return true; })()",
          as: Bool.self)

        // Wait for the pre-midnight locate response to be captured in flight.
        let capturedLocate = try await page.evaluate(
          """
          (async () => {
            for (let i = 0; i < 60 && !window.__heldLocate; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return !!window.__heldLocate;
          })()
          """, as: Bool.self)
        #expect(capturedLocate, "Pre-midnight ?locate= request should have started before rollover")

        // Let UTC midnight rollover close the sitting.
        _ = try await page.evaluate("(() => { window.__tribunalRolledOver = true; return true; })()", as: Bool.self)
        try await expect(page.locator(".thread-settled"), timeout: .seconds(15)).toHaveCount(1)
        try await expect(page.locator(".thread-compose")).toHaveCount(0)

        // Deliver the held pre-midnight open locate response after closure.
        _ = try await page.evaluate(
          """
          (async () => {
            if (window.__heldLocate) window.__heldLocate();
            await new Promise(r => setTimeout(r, 400));
            return true;
          })()
          """, as: Bool.self)

        // Closed tribunal must remain monotonically closed with no reopened controls.
        try await expect(page.locator(".thread-settled")).toHaveCount(1)
        try await expect(page.locator(".thread-compose")).toHaveCount(0)
        try await expect(page.locator(".locution-edit-button")).toHaveCount(0)
        try await expect(page.locator(".locution-reply-button")).toHaveCount(0)
        try await expect(page.locator(".reaction-picker-view")).toHaveCount(0)
        try await page.expectNoErrors()
      }
    } catch {
      cleanUp()
      try await contributor.remove(after: error)
    }

    cleanUp()
    try await contributor.remove()
  }

  /// Removing the final inline `.expandable-attachment-view` during an active
  /// drag without inserting any replacement must immediately prune the detached
  /// viewer and remove its window-level mousemove/mouseup/blur drag listeners.
  @Test(arguments: [BrowserEngine.chrome])
  func removingLastAttachmentDuringActiveDragReleasesWindowDragListeners(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.addInitScript(
        """
        (() => {
          const realAdd = window.addEventListener.bind(window);
          const realRemove = window.removeEventListener.bind(window);
          const dragTypes = new Set(['mousemove', 'mouseup', 'blur']);
          window.__dragWindowListeners = { mousemove: 0, mouseup: 0, blur: 0 };
          window.addEventListener = function(type, listener, options) {
            if (dragTypes.has(type)) window.__dragWindowListeners[type] += 1;
            return realAdd(type, listener, options);
          };
          window.removeEventListener = function(type, listener, options) {
            if (dragTypes.has(type)) window.__dragWindowListeners[type] = Math.max(0, window.__dragWindowListeners[type] - 1);
            return realRemove(type, listener, options);
          };
        })()
        """)
      try await page.openHydrated("/mission-control/submit/testament")

      let result = try await page.evaluate(
        """
        (async () => {
          // Mount one inline attachment viewer with a real 1200x800 SVG image so zoom > fit is possible.
          const svg = encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="800"><rect width="1200" height="800" fill="#4682b4"/></svg>');
          const host = document.createElement('div');
          host.id = 'inline-attachment-removal-host';
          host.style.cssText = 'position:fixed;left:0;top:0;width:300px;height:200px;';
          host.innerHTML = `
            <div class="expandable-attachment-view" data-kind="image" data-presentation="inline">
              <div class="expandable-attachment-image-viewport" style="width:300px;height:200px;overflow:hidden;">
                <img class="expandable-attachment-image-canvas" src="data:image/svg+xml,${svg}" width="1200" height="800" />
              </div>
            </div>`;
          document.body.appendChild(host);

          // Wait for MutationObserver hydration and image measurement.
          for (let i = 0; i < 40; i++) {
            const view = host.querySelector('.expandable-attachment-view');
            if (view && view.dataset.attachmentHydrated === 'true' && view.dataset.imageLoaded === 'true') break;
            await new Promise(r => setTimeout(r, 50));
          }
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));

          const viewport = host.querySelector('.expandable-attachment-image-viewport');
          // Zoom in via wheel so atFit becomes false and mousedown starts a drag.
          const rect = viewport.getBoundingClientRect();
          viewport.dispatchEvent(new WheelEvent('wheel', {
            deltaY: -120, clientX: rect.left + 100, clientY: rect.top + 80, bubbles: true, cancelable: true
          }));
          await new Promise(r => setTimeout(r, 50));

          const beforeDrag = { ...window.__dragWindowListeners };
          viewport.dispatchEvent(new MouseEvent('mousedown', {
            button: 0, clientX: rect.left + 100, clientY: rect.top + 80, bubbles: true, cancelable: true
          }));
          const duringDrag = { ...window.__dragWindowListeners };

          // Removal-only mutation: remove the sole attachment with NO replacement inserted.
          host.remove();
          await new Promise(r => setTimeout(r, 100));
          const afterRemoval = { ...window.__dragWindowListeners };

          return { beforeDrag, duringDrag, afterRemoval };
        })()
        """)

      let beforeMove = result["beforeDrag"]["mousemove"].int ?? -1
      let duringMove = result["duringDrag"]["mousemove"].int ?? -1
      let afterMove = result["afterRemoval"]["mousemove"].int ?? -1
      let afterUp = result["afterRemoval"]["mouseup"].int ?? -1
      let afterBlur = result["afterRemoval"]["blur"].int ?? -1
      let beforeUp = result["beforeDrag"]["mouseup"].int ?? -1
      let beforeBlur = result["beforeDrag"]["blur"].int ?? -1
      #expect(duringMove == beforeMove + 1, "Active drag should register a window mousemove listener")
      #expect(afterMove == beforeMove, "Removal-only mutation must remove window mousemove drag listener")
      #expect(afterUp == beforeUp, "Removal-only mutation must remove window mouseup drag listener")
      #expect(afterBlur == beforeBlur, "Removal-only mutation must remove window blur drag listener")
      try await page.expectNoErrors()
    }
  }
}
