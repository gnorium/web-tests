import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A locution is nullified, never deleted (user, 2026-10-18). Its Nullify
/// asks first in a dialog with no title: one sentence, Cancel and a red
/// solid Nullify. Cancelled, nothing changes; confirmed, its words and every
/// earlier instance's are erased, its rows and numbers stay, it reads
/// "[nullified]", and the thread says so—"‹user› nullified locution ‹id›"—
/// beside its Correction's act, "corrected locution ‹id› instance 1 to
/// instance 2".
@Suite("Locution nullification", .serialized)
struct LocutionNullifyTests {
  static let sentence =
    "This erases the locution with all its instances for everyone, and can’t be undone."
  static let words = ["The catchword is misread.", "The catchword is misread on this page."]

  @Test(arguments: [BrowserEngine.chrome])
  func nullifyAsksFirstThenErasesTheWordsAndKeepsTheActs(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: reader) } catch { try await reader.remove(after: error) }
    let locutionID = UUID().uuidString
    let madrigalID = scratch.madrigalID
    func removeLocutions() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)';
        COMMIT;
        """)
    }
    do {
      let readerID = try reader.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(readerID)',
                  '\(Self.words[1])', 2, now() - interval '2 minutes');
        INSERT INTO locution_instances (id, locution_id, instance, body, superseded_by, superseded_at)
          VALUES (gen_random_uuid(), '\(locutionID)', 1, '\(Self.words[0])', '\(readerID)', now() - interval '1 minute');
        COMMIT;
        """)
      let id = locutionID
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(id)")
        let moreActions = locution.locator(".reactions-actions-trigger")
        let menu = locution.locator(".reactions-actions-menu")
        let nullify = locution.locator(".locution-nullify")
        let dialog = locution.locator(".locution-nullify-dialog")
        try await expect(moreActions).toHaveAttribute("aria-controls", "actions-\(id)-menu")
        try await moreActions.click()
        try await expect(menu).toBeVisible()
        try await expect(moreActions).toHaveAttribute("aria-expanded", "true")
        let menuInTopLayer = try await menu.evaluate(
          "el => typeof el.showPopover !== 'function' || el.matches(':popover-open')").bool == true
        #expect(menuInTopLayer, "[⋯] menu opens in the top layer")
        try await expect(nullify).toHaveText("Nullify")
        try await expect(dialog).toBeHidden()

        // Asked: menu hands off cleanly to top-layer `:modal` confirmation dialog
        // (no title, the one sentence, Cancel and a red solid Nullify).
        try await nullify.click()
        try await expect(menu).toBeHidden()
        try await expect(moreActions).toHaveAttribute("aria-expanded", "false")
        let menuClosedTopLayer = try await menu.evaluate(
          "el => typeof el.showPopover !== 'function' || !el.matches(':popover-open')").bool == true
        #expect(menuClosedTopLayer, "[⋯] menu leaves the top layer when confirmation dialog opens")
        try await expect(dialog).toBeVisible()
        try await expect(locution.locator(".locution-nullify-dialog:modal")).toHaveCount(1)
        try await expect(dialog.locator(".dialog-header")).toHaveCount(0)
        try await expect(dialog.locator(".dialog-body")).toHaveText(Self.sentence)
        let cancel = dialog.locator(".dialog-default-button button")
        let confirm = dialog.locator(".dialog-primary-button button")
        try await expect(dialog.locator(".dialog-footer-actions button")).toHaveCount(2)
        try await expect(cancel).toHaveText("Cancel")
        // Cancel wears the x before its label (user, 2026-10-21).
        try await expect(cancel.locator(".x-icon-view")).toHaveCount(1)
        try await expect(confirm).toHaveText("Nullify")
        try await expect(confirm).toHaveAttribute("data-color", "red")
        try await expect(confirm).toHaveAttribute("data-weight", "solid")

        // Cancelled: nothing nullified and modal leaves top layer.
        try await cancel.click()
        try await expect(dialog).toBeHidden()
        try await expect(locution.locator(".locution-nullify-dialog:modal")).toHaveCount(0)
        #expect(try TestAdmin.query("SELECT (nullified_at IS NULL)::text FROM locutions WHERE id = '\(locutionID)'") == "true")
        try await expect(locution.locator(".locution-page:not([hidden]) .locution-body-rendered")).toHaveText(Self.words[1])

        // Confirmed: nullified, as it now reads.
        try await moreActions.click()
        try await expect(menu).toBeVisible()
        try await nullify.click()
        try await expect(menu).toBeHidden()
        try await expect(locution.locator(".locution-nullify-dialog:modal")).toHaveCount(1)
        try await confirm.click()
        let body = page.locator("#locution-\(id) .locution-body")
        try await expect(body, timeout: .seconds(15)).toHaveAttribute("data-nullified", "true")
        try await expect(body.locator(".locution-body-rendered")).toHaveText("[nullified]")
        try await expect(page.locator("#locution-\(id) .locution-nullify")).toHaveCount(0)
        try await expect(page.locator("#locution-\(id) .locution-pages-nav")).toHaveCount(0)

        // The acts stay: its Correction's, a new instance, and its nullification.
        let acts = page.locator(".thread-event-line")
        try await expect(acts.filter(hasText: "corrected locution \(id) instance 1 to instance 2"))
          .toHaveCount(1)
        try await expect(page.locator("#locution-\(id) .locution-header .locution-instance"))
          .toHaveAttribute("data-locution-instances", "2")
        try await expect(page.locator("#locution-\(id) .locution-header .locution-instance a")).toHaveCount(0)
        let nullification = acts.filter(hasText: "nullified locution \(id)")
        try await expect(nullification).toHaveCount(1)
        try await expect(nullification).toContainText("\(reader.username) nullified locution \(id)")
        try await page.expectNoErrors()
      }

      // Its words and its earlier instance's erased; its rows, its numbers
      // and the logged act kept.
      #expect(try TestAdmin.query("""
        SELECT l.content || '|' || l.instance_count || '|' || count(i.id) || '|' || coalesce(string_agg(i.body, ','), '')
        FROM locutions l LEFT JOIN locution_instances i ON i.locution_id = l.id
        WHERE l.id = '\(locutionID)' GROUP BY l.id
        """) == "|2|1|")
      #expect(try TestAdmin.query("""
        SELECT count(*) FROM event_logs WHERE action = 'nullify' AND resource_id = '\(locutionID)' AND user_id = '\(readerID)'
        """) == "1")
    } catch {
      removeLocutions()
      scratch.remove()
      try await reader.remove(after: error)
    }
    removeLocutions()
    scratch.remove()
    try await reader.remove()
  }
}
