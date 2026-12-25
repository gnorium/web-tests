import Foundation
import Testing
import WebTests
import WebTestsTesting

/// An object's thread is its own (user, 2026-10-10): the act that created
/// it, each commit of it, and the locutions written on it—never an earlier
/// version's acts or locutions, though they share an argument; its pedigree
/// shows those. The count counts what it shows.
@Suite("Locution thread scope", .serialized)
struct ThreadScopeTests {
  @Test(arguments: [BrowserEngine.chrome])
  func aMadrigalsThreadShowsOnlyItsOwnActsAndLocutions(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }
    let antiphonID = UUID().uuidString
    let laterID = UUID().uuidString
    let earlierLocutionID = UUID().uuidString
    let laterLocutionID = UUID().uuidString
    func removeLater() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM locutions WHERE id IN ('\(earlierLocutionID)', '\(laterLocutionID)');
        DELETE FROM bibliographic_madrigals WHERE id = '\(laterID)';
        DELETE FROM bibliographic_antiphons WHERE id = '\(antiphonID)';
        COMMIT;
        """)
    }
    do {
      let user = try contributor.column("id")
      // The scratch madrigal committed into an antiphon, submitted as a
      // later version in its argument.
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status, created_at, updated_at)
          VALUES ('\(antiphonID)', '\(scratch.madrigalID)', '\(user)', '[]', 'submitted', now(), now());
        INSERT INTO bibliographic_madrigals (id, thread_id, bibliographic_antiphon_id, proposed_content_json, metadata_json, processing_status, created_at, updated_at)
          VALUES ('\(laterID)', '\(scratch.madrigalID)', '\(antiphonID)', '{"teiXml":""}', '{"language":"eng","sourceUrl":"\(ScratchCommit.sourceURL)","sourceType":"iiif-manifest"}', 'pending', now(), now());
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
          VALUES ('\(earlierLocutionID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(user)', 'On the earlier reading.', now()),
                 ('\(laterLocutionID)', 'bibliographic_madrigal', '\(laterID)', '\(user)', 'On the later reading.', now());
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        // The later version: its creation and its own locution alone.
        try await page.openHydrated("/mission-control/madrigals/bibliographic/\(laterID)")
        let events = page.locator(".thread-event")
        try await expect(events).toHaveCount(1)
        try await expect(page.locator("#creation-\(laterID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(laterLocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(earlierLocutionID)")).toHaveCount(0)
        // Its one locution: the events beside it are not counted.
        try await expect(page.locator(".thread-count")).toHaveText("1")

        // The earlier one: its creation and its commit, never the later's.
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(events).toHaveCount(2)
        try await expect(page.locator("#creation-\(scratch.madrigalID)")).toHaveCount(1)
        try await expect(page.locator("#creation-\(antiphonID)")).toHaveCount(1)
        try await expect(page.locator("#creation-\(laterID)")).toHaveCount(0)
        try await expect(page.locator("#locution-\(earlierLocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(laterLocutionID)")).toHaveCount(0)
        try await expect(page.locator(".thread-count")).toHaveText("1")
        try await page.expectNoErrors()
      }
    } catch {
      removeLater()
      scratch.remove()
      try await contributor.remove(after: error)
    }
    removeLater()
    scratch.remove()
    try await contributor.remove()
  }

  /// A Commit done elsewhere is in the thread without a reload (user,
  /// 2026-11-01): the page read again when its tab is shown again (or
  /// restored from the back-forward cache) sets the act last in the
  /// timeline, and the closed note in place of the composer, under it.
  @Test(arguments: [BrowserEngine.chrome])
  func aCommitDoneElsewhereIsSetLastLiveWithTheClosedNote(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }
    let antiphonID = UUID().uuidString
    func removeCommit() {
      _ = try? TestAdmin.query("DELETE FROM bibliographic_antiphons WHERE id = '\(antiphonID)'")
    }
    do {
      let user = try contributor.column("id")
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(page.locator(".thread-compose")).toHaveCount(1)
        try await expect(page.locator(".thread-settled")).toHaveCount(0)
        // Committed in another tab while this one waits.
        _ = try TestAdmin.query(
          """
          BEGIN;
          INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status, created_at, updated_at)
            VALUES ('\(antiphonID)', '\(scratch.madrigalID)', '\(user)', '[]', 'submitted', now(), now());
          UPDATE bibliographic_madrigals SET processing_status = 'committed' WHERE id = '\(scratch.madrigalID)';
          COMMIT;
          """)
        // The tab shown again.
        _ = try await page.evaluate("document.dispatchEvent(new Event('visibilitychange'))")
        let commit = page.locator(".thread-timeline > .thread-entry").last
        try await expect(commit).toHaveAttribute("id", "creation-\(antiphonID)")
        try await expect(commit).toContainText("committed")
        try await expect(page.locator(".thread-compose")).toHaveCount(0)
        try await expect(page.locator(".thread-view .thread-timeline + .thread-settled")).toHaveCount(1)
        try await expect(page.locator(".thread-settled")).toContainText("This madrigal has been committed")
        try await page.expectNoErrors()
      }
    } catch {
      removeCommit()
      scratch.remove()
      try await contributor.remove(after: error)
    }
    removeCommit()
    scratch.remove()
    try await contributor.remove()
  }

  /// A reply quotes what it answers (user, 2026-10-11): Reply on a
  /// locution sets the composer, which shows the quote; posted, the reply
  /// sits in time order with a quote card above its words, linked to the
  /// quoted locution. The card keeps the words as they were when quoted (an
  /// edit leaves it); nullified, the original's quote reads "[nullified]";
  /// hidden, the card is left out for whoever is not shown the original.
  @Test(arguments: [BrowserEngine.chrome])
  func aReplyQuotesTheLocutionItAnswers(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }
    // The quoted locution is another's, so its hiding hides it from the
    // reader.
    let other: TestAdmin
    do { other = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch { scratch.remove(); try await contributor.remove(after: error) }
    let quotedID = UUID().uuidString
    func removeLocutions() {
      _ = try? TestAdmin.query("DELETE FROM locutions WHERE locutable_id = '\(scratch.madrigalID)'")
    }
    do {
      let user = try other.column("id")
      _ = try TestAdmin.query(
        """
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
          VALUES ('\(quotedID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(user)', 'The **first** page is misread.', now() - interval '1 minute')
        """)
      let quoted = "#locution-\(quotedID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        // Nothing above the thread moves once drawn (user, 2026-10-11): the
        // prompts' loading boxes stand as tall as the previews that replace
        // them, and no shift has moved the thread.
        try await expect(page.locator(".prompt-previews-slot").first, timeout: .seconds(30)).toHaveAttribute("aria-busy", "false")
        let reserved = try await page.evaluate("""
          fetch(location.href).then(r => r.text()).then(html => {
            const doc = new DOMParser().parseFromString(html, 'text/html');
            const n = doc.querySelectorAll('.prompt-previews-loading').length;
            return JSON.stringify({n, loaded: Math.round(document.querySelector('.prompt-previews-slot').getBoundingClientRect().height)});
          })
          """).string ?? ""
        struct Reserved: Decodable { let n: Int; let loaded: Int }
        let heights = try JSONDecoder().decode(Reserved.self, from: Data(reserved.utf8))
        #expect(heights.n > 0 && heights.loaded == heights.n * 56 + (heights.n - 1) * 16, "Reserved as loaded: \(reserved)")
        let shifted = try await page.evaluate("""
          new Promise(done => { let sum = 0; new PerformanceObserver(list => { for (const e of list.getEntries())
            if (e.sources.some(x => x.node && x.node.closest && x.node.closest('.disputorium-core-locutions'))) sum += e.value; })
            .observe({type: 'layout-shift', buffered: true}); setTimeout(() => done(sum), 500); })
          """).double ?? -1
        #expect(shifted == 0, "No layout shift in the thread: \(shifted)")
        try await page.locator("\(quoted) .reactions-actions-trigger").click()
        let replyButton = page.locator("\(quoted) .locution-reply-button")
        try await expect(replyButton).toBeVisible()
        try await expect(replyButton).toHaveAttribute("href", "?reply=\(quotedID)#thread-form")
        try await replyButton.click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the page answering it", where: {
          $0.absoluteString.contains("reply=\(quotedID)")
        })
        let replying = page.locator(".thread-replying")
        try await expect(replying.locator(".locution-quote-author")).toHaveText(other.username)
        try await expect(replying.locator(".locution-quote-text")).toHaveText("The first page is misread.")
        try await page.locator("#thread-locution-body").fill("Agreed; it reads 1611.")
        try await page.locator(".thread-submit").click()
        for _ in 0..<60 {
          let count = try TestAdmin.query(
            "SELECT count(*) FROM locutions WHERE parent_id = '\(quotedID)'")
          if count.trimmingCharacters(in: .whitespacesAndNewlines) == "1" { break }
          try await Task.sleep(for: .milliseconds(250))
        }
        let replyID = try TestAdmin.query("SELECT upper(id::text) FROM locutions WHERE parent_id = '\(quotedID)'")
          .trimmingCharacters(in: .whitespacesAndNewlines)
        try await page.openHydrated(scratch.madrigalPath)
        let reply = page.locator("#locution-\(replyID)")
        let card = reply.locator(".locution-quote-view a")
        try await expect(card).toHaveAttribute("href", "#locution-\(quotedID)")
        try await expect(card.locator(".locution-quote-text")).toHaveText("The first page is misread.")
        try await expect(reply.locator(".locution-body")).toContainText("Agreed; it reads 1611.")
        // In time order: the reply after what it answers.
        let order = try await page.evaluate(
          "[...document.querySelectorAll('.thread-entry')].map(e => e.id).join(' ')"
        ).string ?? ""
        let answered = order.range(of: "locution-\(quotedID)")?.lowerBound
        let answering = order.range(of: "locution-\(replyID)")?.lowerBound
        #expect(answered != nil && answering != nil && answered! < answering!, "In time order: \(order)")
        // Edited: the quote keeps what it quoted.
        _ = try TestAdmin.query("UPDATE locutions SET content = 'The first page is right.' WHERE id = '\(quotedID)'")
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(card.locator(".locution-quote-text")).toHaveText("The first page is misread.")
        // Discarded: the reader, not shown the original's words, is not
        // shown its quote's either (user, 2026-10-21).
        _ = try TestAdmin.query("UPDATE locutions SET discarded_at = now(), discarded_by = 'admin' WHERE id = '\(quotedID)'")
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(card.locator(".locution-quote-text")).toHaveText("[discarded]")
        // Nullified: "[nullified]".
        _ = try TestAdmin.query("UPDATE locutions SET discarded_at = NULL, discarded_by = NULL, nullified_at = now(), content = '' WHERE id = '\(quotedID)'")
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(card.locator(".locution-quote-text")).toHaveText("[nullified]")
        try await page.expectNoErrors()
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try? await other.remove()
      try await contributor.remove(after: error)
    }
    removeLocutions()
    scratch.remove()
    try await other.remove()
    try await contributor.remove()
  }

  /// Manual page-number jumps on a 101+ locution thread navigate using the
  /// section's own query parameter (`?locutions=N#locutions`), never falling
  /// back to `?page=N` and always stripping any stale `locate=` parameter so
  /// the requested page is actually rendered.
  @Test(arguments: [BrowserEngine.chrome])
  func manualPageJumpOnPagedThreadUsesSectionParamAndStripsLocate(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: contributor) }
    catch { try await contributor.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let page1LocutionID = UUID().uuidString
    let page2LocutionID = UUID().uuidString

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
        "('\(page1LocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', 'First locution on page one.', 1, now() - interval '200 minutes')"
      ]
      for i in 1...99 {
        let fillerID = UUID().uuidString
        let minutesAgo = 200 - i
        values.append(
          "('\(fillerID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', 'Filler locution \(i).', 1, now() - interval '\(minutesAgo) minutes')"
        )
      }
      values.append(
        "('\(page2LocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(contributorID)', 'Latest locution on page two.', 1, now() - interval '1 minute')"
      )
      _ = try TestAdmin.query("""
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
        VALUES \(values.joined(separator: ",\n       "))
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        let section = page.locator(".disputorium-core-locutions .thread-section")
        let pager = page.locator(".disputorium-core-locutions .thread-pages .pagination-view")
        let box = pager.locator(".page-box")
        let expectedPage1URL = "\(scratch.madrigalPath)?locutions=1#locutions"

        // 1. Default landing on page 2 -> manual jump to page 1.
        try await page.openHydrated(scratch.madrigalPath)
        try await expect(section).toHaveAttribute("data-pages", "2")
        try await expect(section).toHaveAttribute("data-page", "2")
        try await expect(pager).toHaveAttribute("data-page-param", "locutions")
        try await expect(pager).toHaveAttribute("data-page-strip", "locate")
        try await expect(pager).toHaveAttribute("data-page-fragment", "locutions")
        try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(0)
        try await expect(box).toHaveValue("2")

        try await box.fill("1")
        try await box.press("Enter")
        try await expect(page, timeout: .seconds(15)).toHaveURL(expectedPage1URL)
        try await expect(page.locator("html"), timeout: .seconds(20))
          .toHaveAttribute("data-wasm-status", "started")
        let urlAfterPlainJump = try await page.evaluate("location.href", as: String.self)
        #expect(!urlAfterPlainJump.contains("page=1"), "Must not fall back to ?page=1: \(urlAfterPlainJump)")
        #expect(!urlAfterPlainJump.contains("locate="), "Must not carry locate=: \(urlAfterPlainJump)")
        try await expect(section).toHaveAttribute("data-page", "1")
        try await expect(box).toHaveValue("1")
        try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(0)

        // 2. Landing on page 2 with `?locate=` -> manual jump to page 1 strips `locate=`.
        try await page.openHydrated(
          "\(scratch.madrigalPath)?locate=locution-\(page2LocutionID)#locution-\(page2LocutionID)")
        try await expect(section).toHaveAttribute("data-pages", "2")
        try await expect(section).toHaveAttribute("data-page", "2")
        try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(0)
        try await expect(box).toHaveValue("2")

        try await box.fill("1")
        try await box.press("Enter")
        try await expect(page, timeout: .seconds(15)).toHaveURL(expectedPage1URL)
        try await expect(page.locator("html"), timeout: .seconds(20))
          .toHaveAttribute("data-wasm-status", "started")
        let urlAfterLocateJump = try await page.evaluate("location.href", as: String.self)
        #expect(!urlAfterLocateJump.contains("page=1"), "Must not fall back to ?page=1: \(urlAfterLocateJump)")
        #expect(!urlAfterLocateJump.contains("locate="), "Must strip stale locate=: \(urlAfterLocateJump)")
        try await expect(section).toHaveAttribute("data-page", "1")
        try await expect(box).toHaveValue("1")
        try await expect(page.locator("#locution-\(page1LocutionID)")).toHaveCount(1)
        try await expect(page.locator("#locution-\(page2LocutionID)")).toHaveCount(0)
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

  /// Submitting an inline Reject verdict while a concurrent `ThreadEvents.refresh()`
  /// grafts the verdict drumroll first reconciles the existing entry in place
  /// when the delayed POST response arrives—never inserting a duplicate
  /// `.thread-entry` for the same verdict ID.
  @Test(arguments: [BrowserEngine.chrome])
  func concurrentRefreshAndInlineRejectDeduplicatesVerdictEntry(engine: BrowserEngine) async throws {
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
          (() => {
            const RealFetch = window.fetch.bind(window);
            window.__rejectServerDone = false;
            window.__threadFetchDone = 0;
            window.__rejectGate = new Promise((resolve) => {
              window.__releaseReject = resolve;
            });
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              const method = (init && init.method ? String(init.method) : 'GET').toUpperCase();
              if (url.includes('/revisions/\(revisionID)/reject') && method === 'POST') {
                return RealFetch(input, init).then(async (response) => {
                  const text = await response.text();
                  const contentType = response.headers.get('Content-Type') || 'text/html; charset=utf-8';
                  window.__rejectServerDone = true;
                  await window.__rejectGate;
                  return new Response(text, {
                    status: response.status,
                    statusText: response.statusText,
                    headers: { 'Content-Type': contentType }
                  });
                });
              }
              if (url.includes('part=thread')) {
                return RealFetch(input, init).then((response) => {
                  response.clone().text().finally(() => { window.__threadFetchDone += 1; });
                  return response;
                });
              }
              return RealFetch(input, init);
            };
          })();
          """)

        try await page.openHydrated(scratch.madrigalPath)
        _ = try await page.evaluate("(() => { window.__notReloaded = true; return true; })()", as: Bool.self)

        let suggestion = page.locator(".thread-timeline #revision-\(revisionID)")
        let rejectButton = suggestion.locator("form.thread-verdict[action$='/reject'] button[type='submit']")
        let verdictEntries = page.locator(".thread-timeline .thread-entry[id='\(verdictID)']")

        try await expect(suggestion).toHaveCount(1)
        try await expect(rejectButton).toHaveCount(1)
        try await expect(verdictEntries).toHaveCount(0)

        // 1. Submit inline Reject; the POST commits server-side, then waits on `__rejectGate`.
        try await rejectButton.click()
        let serverCommitted = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 120 && !window.__rejectServerDone; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__rejectServerDone === true;
          })()
          """, as: Bool.self)
        #expect(serverCommitted, "Delayed Reject POST must complete on the server before triggering refresh")
        try await expect(suggestion.locator(".thread-event-verdicts[data-verdict-busy='true']")).toHaveCount(1)
        try await expect(verdictEntries).toHaveCount(0)

        // 2. Trigger `ThreadEvents.refresh()` via `visibilitychange` so the verdict arrives via refresh first.
        let refreshArrived = try await page.evaluate("""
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
        #expect(refreshArrived, "Concurrent ThreadEvents.refresh() must complete before POST response is released")
        try await expect(verdictEntries, timeout: .seconds(15)).toHaveCount(1)
        try await expect(suggestion.locator(".thread-event-verdicts[data-verdict-busy='true']")).toHaveCount(1)

        // 3. Release the delayed POST response and wait for `ThreadVerdictHydration` + trailing refresh.
        let postAndTrailingRefreshDone = try await page.evaluate("""
          (async () => {
            const before = window.__threadFetchDone;
            window.__releaseReject();
            for (let i = 0; i < 120 && window.__threadFetchDone <= before; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchDone > before;
          })()
          """, as: Bool.self)
        #expect(postAndTrailingRefreshDone, "Trailing ThreadEvents.refresh() must finish after POST response settles")

        // 4. Strictly ONE `.thread-entry` with the verdict ID exists in `.thread-timeline` (zero duplicates).
        try await expect(suggestion.locator("form.thread-verdict"), timeout: .seconds(15)).toHaveCount(0)
        try await expect(suggestion.locator(".thread-event-sharpen"), timeout: .seconds(15)).toHaveCount(0)
        try await expect(verdictEntries).toHaveCount(1)
        try await expect(verdictEntries.locator(".thread-event-line"))
          .toContainText("evaluated revision \(revisionID) as rejected", useInnerText: true)
        try await expect(verdictEntries.locator(".thread-event-outcome[data-tone='red']")).toHaveText("rejected")

        let domDuplicateCheck = try await page.evaluate("""
          (() => {
            const entries = [...document.querySelectorAll('.thread-timeline .thread-entry')];
            const matching = entries.filter(e => e.id === '\(verdictID)').length;
            const ids = entries.map(e => e.id).filter(Boolean);
            const unique = new Set(ids).size;
            return JSON.stringify({ matching, totalWithID: ids.length, unique });
          })()
          """, as: String.self)
        struct DuplicateCheck: Decodable {
          let matching: Int
          let totalWithID: Int
          let unique: Int
        }
        let check = try JSONDecoder().decode(DuplicateCheck.self, from: Data(domDuplicateCheck.utf8))
        #expect(check.matching == 1, "Expected strictly 1 verdict entry, got: \(domDuplicateCheck)")
        #expect(check.totalWithID == check.unique, "Timeline must have no duplicate entry IDs: \(domDuplicateCheck)")
        #expect(try await page.evaluate("window.__notReloaded === true", as: Bool.self), "Page must stay in place")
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
