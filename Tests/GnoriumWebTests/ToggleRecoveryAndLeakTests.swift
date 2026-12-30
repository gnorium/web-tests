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
          if (location.hash === '#wave17-toggle-recovery') {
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

        try await pageReader.openHydrated(scratch.madrigalPath + "#wave17-toggle-recovery")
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
}
