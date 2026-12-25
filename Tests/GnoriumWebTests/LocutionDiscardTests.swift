import Foundation
import Testing
import WebTests
import WebTestsTesting

/// An admin's Discard of a locution (user, 2026-10-21): a link in the small
/// row under it, beside Respond, Correct and Nullify, wearing the trash; asks
/// first in a confirmation dialog (Cancel leaves it untouched; blue solid
/// Discard confirms). The public then reads "[discarded]" and is offered
/// nothing on it; its author reads the words with a note that an admin
/// discarded it; an admin reads them with Recover (the archive taken back)
/// in Discard's place. The thread says "‹admin› discarded locution ‹id›"
/// and, once recovered, "‹admin› recovered locution ‹id›".
@Suite("Locution discard", .serialized)
struct LocutionDiscardTests {
  static let words = "The catchword is misread on this page."
  static let note = "An admin discarded this locution; only its author and admins can read it."
  static let warning = "Only the author and admins can read a discarded locution until it is recovered."

  @Test(arguments: [BrowserEngine.chrome])
  func anAdminDiscardsAndRecoversAndEachReaderReadsWhatTheRulesSay(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let reader: TestAdmin
    do { reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) } catch { try await admin.remove(after: error) }
    let other: TestAdmin
    do { other = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) } catch {
      try await reader.remove(); try await admin.remove(after: error)
    }
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: reader) } catch {
      try await other.remove(); try await reader.remove(); try await admin.remove(after: error)
    }
    let locutionID = UUID().uuidString
    let madrigalID = scratch.madrigalID
    func removeLocutions() {
      _ = try? TestAdmin.query("DELETE FROM locutions WHERE locutable_id = '\(madrigalID)'")
    }
    func removeAll() async throws {
      removeLocutions()
      scratch.remove()
      try await other.remove()
      try await reader.remove()
      try await admin.remove()
    }
    do {
      let readerID = try reader.column("id")
      _ = try TestAdmin.query("""
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(readerID)',
                  '\(Self.words)', 1, now() - interval '2 minutes')
        """)
      let id = locutionID

      // An admin: Discard, beside Nullify, wearing the trash; asks first in its modal.
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(id)")
        let moreActions = locution.locator(".reactions-actions-trigger")
        let menu = locution.locator(".reactions-actions-menu")
        let discard = locution.locator(".locution-discard")
        let dialog = locution.locator(".locution-discard-dialog")
        try await expect(moreActions).toHaveAttribute("aria-controls", "actions-\(id)-menu")
        try await moreActions.click()
        try await expect(menu).toBeVisible()
        try await expect(moreActions).toHaveAttribute("aria-expanded", "true")
        let menuInTopLayer = try await menu.evaluate(
          "el => typeof el.showPopover !== 'function' || el.matches(':popover-open')").bool == true
        #expect(menuInTopLayer, "[⋯] menu opens in the top layer")
        try await expect(discard).toHaveText("Discard")
        try await expect(discard.locator(".trash-2-icon-view")).toHaveCount(1)
        try await expect(locution.locator(".locution-recover")).toHaveCount(0)
        try await expect(locution.locator(".locution-nullify")).toHaveCount(1)
        try await expect(dialog).toBeHidden()

        // Asked: menu hands off cleanly to top-layer `:modal` confirmation dialog
        // (no title, the warning sentence, Cancel and a blue solid Discard).
        try await discard.click()
        try await expect(menu).toBeHidden()
        try await expect(moreActions).toHaveAttribute("aria-expanded", "false")
        let menuClosedTopLayer = try await menu.evaluate(
          "el => typeof el.showPopover !== 'function' || !el.matches(':popover-open')").bool == true
        #expect(menuClosedTopLayer, "[⋯] menu leaves the top layer when confirmation dialog opens")
        try await expect(dialog).toBeVisible()
        try await expect(locution.locator(".locution-discard-dialog:modal")).toHaveCount(1)
        try await expect(dialog.locator(".dialog-header")).toHaveCount(0)
        try await expect(dialog.locator(".dialog-body")).toHaveText(Self.warning)
        let cancel = dialog.locator(".dialog-default-button button")
        let confirm = dialog.locator(".dialog-primary-button button")
        try await expect(dialog.locator(".dialog-footer-actions button")).toHaveCount(2)
        try await expect(cancel).toHaveText("Cancel")
        try await expect(cancel.locator(".x-icon-view")).toHaveCount(1)
        try await expect(confirm).toHaveText("Discard")
        try await expect(confirm).toHaveAttribute("data-color", "blue")
        try await expect(confirm).toHaveAttribute("data-weight", "solid")

        // Cancelled: nothing discarded and modal leaves top layer.
        try await cancel.click()
        try await expect(dialog).toBeHidden()
        try await expect(locution.locator(".locution-discard-dialog:modal")).toHaveCount(0)
        try await expect(locution.locator(".locution-discard")).toHaveCount(1)
        try await expect(locution.locator(".locution-recover")).toHaveCount(0)
        #expect(try TestAdmin.query("SELECT coalesce(discarded_by, '') FROM locutions WHERE id = '\(locutionID)'") == "")

        // Confirmed: discarded, with the note, and Recover stands where Discard stood.
        try await moreActions.click()
        try await expect(menu).toBeVisible()
        try await discard.click()
        try await expect(menu).toBeHidden()
        try await expect(locution.locator(".locution-discard-dialog:modal")).toHaveCount(1)
        try await confirm.click()

        // Discarded: the admin still reads the words, with the note, and
        // Recover stands where Discard stood.
        let body = page.locator("#locution-\(id) .locution-body")
        try await expect(page.locator("#locution-\(id) .locution-discarded-note"), timeout: .seconds(15)).toHaveText(Self.note)
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(body.locator(".locution-body-rendered")).toHaveText(Self.words)
        try await expect(page.locator("#locution-\(id) .locution-discard")).toHaveCount(0)
        try await page.locator("#locution-\(id) .reactions-actions-trigger").click()
        let recover = page.locator("#locution-\(id) .locution-recover")
        try await expect(recover).toBeVisible()
        try await expect(recover).toHaveText("Recover")
        try await expect(recover.locator(".archive-restore-icon-view")).toHaveCount(1)
        let discarding = page.locator(".thread-event-line").filter(hasText: "discarded locution \(id)")
        try await expect(discarding).toHaveCount(1)
        try await expect(discarding).toContainText("\(admin.username) discarded locution \(id)")
        try await page.expectNoErrors()
      }
      #expect(try TestAdmin.query("SELECT discarded_by FROM locutions WHERE id = '\(locutionID)'") == admin.username)
      #expect(try TestAdmin.query("""
        SELECT count(*) FROM event_logs WHERE action = 'discard' AND resource_id = '\(locutionID)'
        """) == "1")

      // Its author: the words and the note; no Edit, Reply or Discard.
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(id)")
        try await expect(locution.locator(".locution-body-rendered")).toHaveText(Self.words)
        try await expect(locution.locator(".locution-discarded-note")).toHaveText(Self.note)
        try await expect(locution.locator(".locution-edit-button")).toHaveCount(0)
        try await expect(locution.locator(".locution-reply-button")).toHaveCount(0)
        try await expect(locution.locator(".locution-discard")).toHaveCount(0)
        try await expect(locution.locator(".locution-recover")).toHaveCount(0)
        try await expect(locution.locator(".locution-nullify")).toHaveCount(1)
      }

      // The public: the placeholder, nothing else, and the act in the thread.
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [other.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(id)")
        try await expect(locution.locator(".locution-body")).toHaveAttribute("data-withheld", "true")
        try await expect(locution.locator(".locution-body-rendered")).toHaveText("[discarded]")
        try await expect(locution.locator(".locution-discarded-note")).toHaveCount(0)
        try await expect(locution.locator(".locution-reply-button")).toHaveCount(0)
        try await expect(locution.locator(".locution-nullify")).toHaveCount(0)
        try await expect(page.locator(".thread-event-line").filter(hasText: "discarded locution \(id)"))
          .toHaveCount(1)
        let html = try await page.evaluate("document.documentElement.outerHTML").string ?? ""
        #expect(!html.contains(Self.words), "the words never reach the public page")
      }

      // Recover: it stands again, and the thread says so.
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        try await page.locator("#locution-\(id) .reactions-actions-trigger").click()
        try await page.locator("#locution-\(id) .locution-recover").click()
        try await expect(page.locator("#locution-\(id) .locution-discarded-note"), timeout: .seconds(15)).toHaveCount(0)
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#locution-\(id) .reactions-actions-trigger").click()
        try await expect(page.locator("#locution-\(id) .locution-discard")).toBeVisible()
        let recovering = page.locator(".thread-event-line").filter(hasText: "recovered locution \(id)")
        try await expect(recovering).toHaveCount(1)
        try await expect(recovering).toContainText("\(admin.username) recovered locution \(id)")
        try await page.expectNoErrors()
      }
      #expect(try TestAdmin.query("SELECT coalesce(discarded_by, '') FROM locutions WHERE id = '\(locutionID)'") == "")
      #expect(try TestAdmin.query("""
        SELECT count(*) FROM event_logs WHERE action = 'recover' AND resource_id = '\(locutionID)'
        """) == "1")
    } catch {
      removeLocutions()
      scratch.remove()
      try await other.remove()
      try await reader.remove()
      try await admin.remove(after: error)
    }
    try await removeAll()
  }
}
