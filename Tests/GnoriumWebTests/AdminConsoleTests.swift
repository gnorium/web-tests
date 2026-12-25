import CryptoKit
import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The admin console, as a throwaway admin uses it. Every page is drawn with
/// its own stylesheet; MFA goes from setup to its recovery codes (shown
/// once), a sign-in with a recovery code, new codes and off again; bulk
/// delete in the table browser is a POST behind a dialog. The MFA codes are
/// worked out here from the secret the page shows, which is never printed.
/// Nothing is changed but the test admin's own MFA and sessions; the account
/// is removed afterwards.
///
/// `GNORIUM_SCREENSHOT_DIR` keeps a screenshot of every page.
@Suite("Admin console", .serialized)
struct AdminConsoleTests {
  @Test(arguments: gnorium.engines, Layout.allCases)
  func everyPageIsStyled(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let viewport = layout.viewport(for: engine)
    let assignmentID = UUID().uuidString
    func removeAssignment() {
      _ = try? TestAdmin.query("DELETE FROM computorium_worker_assignments WHERE id = '\(assignmentID)';")
    }
    do {
      _ = try TestAdmin.query("""
        INSERT INTO computorium_worker_assignments (id, worker_number, task_id, owner, process, kind, started_at, finished_at, outcome)
          VALUES ('\(assignmentID)', 1, gen_random_uuid(), '\(admin.username)', 'explication', 'bibliographic', now() - interval '1 minute', now(), 'finished');
        """)
      try await withPage(engine, gnorium, viewport: viewport, cookies: [admin.cookie]) { page in
        // Setup: the page, then the code from its secret; the recovery codes after.
        _ = try await Self.enableMFA(page, username: admin.username, layout: layout)
        try await page.locator("a.recovery-codes-continue").click()
        try await expect(page).toHaveURL("/admin-console")

        let userID = try admin.column("id")
        try await Self.open(page, "/admin-console", sheet: "admin-console-dashboard-view", layout: layout, name: "dashboard")
        try await Self.open(page, "/admin-console/users", sheet: "users-view", layout: layout, name: "users")
        try await Self.open(page, "/admin-console/users/\(userID)", sheet: "admin-console-user-view", layout: layout, name: "user")
        try await Self.open(page, "/admin-console/database", sheet: "database-view", layout: layout, name: "database")
        // Its own sidebar sheet, apart from the shared sidebar's.
        try await expect(page.locator(".admin-sidebar-view.admin-console-sidebar-view").first).toBeAttached()
        try await Self.expectLinked(page, sheet: "admin-sidebar-view", name: "database")
        // Protected schema table: readable, strictly read-only (no edit/delete controls).
        try await page.locator("a[href='/admin-console/database/_fluent_migrations']").click()
        try await expect(page).toHaveURL("/admin-console/database/_fluent_migrations")
        try await Self.check(page, sheet: "table-browser-view", layout: layout, name: "table")
        try await expect(page.locator(".table-action-toolbar")).toHaveCount(0)
        try await expect(page.locator(".action-edit")).toHaveCount(0)
        try await expect(page.locator(".action-delete")).toHaveCount(0)
        try await expect(page.locator("form.table-browser-delete-form")).toHaveCount(0)
        try await expect(page.locator("input[name='row-selection']")).toHaveCount(0)
        let rowID = try #require(
          try await page.locator(".table-browser-data tbody tr").first.getAttribute("data-row-id"))
        try await Self.open(
          page, "/admin-console/database/_fluent_migrations/\(rowID)", sheet: "table-row-details-view",
          layout: layout, name: "row")
        try await expect(page.locator(".row-detail-actions")).toHaveCount(0)
        try await expect(page.locator(".btn-edit-row")).toHaveCount(0)
        try await expect(page.locator(".btn-delete-row")).toHaveCount(0)
        let editStatus = try await page.evaluate(
          "fetch('/admin-console/database/_fluent_migrations/\(rowID)/edit', { credentials: 'same-origin' }).then(r => r.status)",
          as: Int.self)
        #expect(editStatus == 403, "protected table _fluent_migrations edit must return 403, got \(editStatus)")
        try await page.clearDiagnostics()

        // Editable operational table: row editor renders and is styled.
        try await Self.open(
          page, "/admin-console/database/computorium_worker_assignments/\(assignmentID)/edit",
          sheet: "table-row-editor-view", layout: layout, name: "row-edit")
        try await Self.open(page, "/account/authentication/manage", sheet: "manage-mfa-view", layout: layout, name: "mfa-manage")
        // Verify: the step after a password sign-in.
        try await Self.open(page, "/account/authentication/verify", sheet: "verify-mfa-view", layout: layout, name: "mfa-verify")
        let verify = page.locator("form.verify-mfa-form")
        try await expect(verify.getByLabel("Code")).toHaveAttribute("inputmode", "numeric")
        try await expect(verify.getByLabel("Code")).toHaveAttribute("maxlength", "6")
        try await expect(page.locator("form.verify-mfa-recovery-form #verify-mfa-recovery-code")).toBeVisible()
      }
    } catch {
      removeAssignment()
      try await admin.remove(after: error)
    }
    removeAssignment()
    try await admin.remove()
  }

  /// MFA end to end: on, its recovery codes shown once, signed out and in
  /// again with one of them (which then works no more), new codes in place
  /// of the old on a current code, and off with a current code.
  @Test(arguments: gnorium.engines, Layout.allCases)
  func mfaRecoveryCodesAndManagement(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let viewport = layout.viewport(for: engine)
    do {
      try await withPage(engine, gnorium, viewport: viewport, cookies: [admin.cookie]) { page in
        let (secret, codes) = try await Self.enableMFA(page, username: admin.username, layout: layout)
        #expect(try admin.column("totp_enabled") == "true")
        let stored = try admin.column("recovery_codes_hash")
        for code in codes { #expect(!stored.contains(code), "only hashes are stored") }

        // Shown once: Security now leads to the management page, which
        // never shows a code.
        try await page.locator("a.recovery-codes-continue").click()
        try await expect(page).toHaveURL("/admin-console")
        try await expect(page.locator(".admin-console-sidebar-view a[href='/account/authentication/manage']").first)
          .toBeAttached()
        try await page.openHydrated("/account/authentication/setup")
        try await expect(page).toHaveURL("/account/authentication/manage")
        try await Self.check(page, sheet: "manage-mfa-view", layout: layout, name: "mfa-manage")
        try await expect(page.locator(".recovery-codes-list")).toHaveCount(0)
        let shownAgain = try await page.evaluate(
          "document.documentElement.outerHTML.includes(\(Self.quoted(codes[0])))", as: Bool.self)
        #expect(!shownAgain, "a recovery code is never shown again")
        try await expect(page.locator(".manage-mfa-view")).toContainText("8 of 8 unused")

        // Signed out (from the navbar's menu) and in again, with a recovery code.
        try await page.openHydrated("/account")
        try await page.locator("[data-navbar-ellipsis]").filter(visible: true).first.click()
        // Once the menu has finished opening: a click while it slides in
        // lands wherever the button was a frame ago.
        _ = try await page.evaluate(
          "Promise.all(document.getAnimations().filter(a => a.effect?.getTiming().iterations !== Infinity).map(a => a.finished.catch(() => null))).then(() => 1)", as: Int.self)
        try await page.locator("#navbar-ellipsis-menu form[action='/auth/sign-out'] button[type='submit']").click()
        try await expect(page.locator("a.ellipsis-menu-link[href='/auth/sign-in']"), timeout: .seconds(20))
          .toHaveCount(1)
        try await page.openHydrated("/admin-console/sign-in")
        try await page.locator("#username").fill(admin.username)
        try await page.locator("#password").fill(admin.password)
        try await page.locator("form:has(#password) button[type='submit']").click()
        try await expect(page).toHaveURL("/auth/verify-authentication")
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#verify-mfa-recovery-code").fill(codes[0])
        try await page.getByRole(.button, name: "Use Recovery Code").click()
        try await expect(page).toHaveURL("/admin-console")

        // It worked once.
        try await page.openHydrated("/account/authentication/verify")
        try await page.locator("#verify-mfa-recovery-code").fill(codes[0])
        try await page.getByRole(.button, name: "Use Recovery Code").click()
        try await expect(page).toHaveURL("/account/authentication/verify?error=invalid-recovery-code")
        try await expect(page.locator(".page-alerts .alert-view")).toContainText("used already")
        try await page.openHydrated("/account/authentication/manage")
        try await expect(page.locator(".manage-mfa-view")).toContainText("7 of 8 unused")

        // New codes take a current code: a wrong one changes nothing and
        // says so under its field.
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        let codesBefore = try admin.column("recovery_codes_hash")
        try await page.locator("#manage-mfa-regenerate-code").fill(try Self.invalidCode(secret: secret))
        try await page.getByRole(.button, name: "Regenerate Recovery Codes").click()
        try await expect(page).toHaveURL("/account/authentication/manage?error=invalid-regenerate")
        try await expect(page.locator("#manage-mfa-regenerate-code-validation-message")).toContainText("didn't match")
        #expect(try admin.column("recovery_codes_hash") == codesBefore)

        // New codes, shown once; the old ones are gone.
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#manage-mfa-regenerate-code").fill(try await Self.code(secret: secret, offset: 0))
        try await page.getByRole(.button, name: "Regenerate Recovery Codes").click()
        try await expect(page.locator(".recovery-codes-view")).toBeVisible()
        try await Self.check(page, sheet: "recovery-codes-view", layout: layout, name: "mfa-regenerated")
        let fresh = try await Self.shownCodes(page)
        #expect(fresh.count == 8)
        #expect(Set(fresh).isDisjoint(with: codes))
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("a.recovery-codes-continue").click()
        try await expect(page).toHaveURL("/account/authentication/manage")
        try await expect(page.locator(".manage-mfa-view")).toContainText("8 of 8 unused")

        // Off, with a current code: a wrong one changes nothing.
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#manage-mfa-code").fill(try Self.invalidCode(secret: secret))
        try await page.getByRole(.button, name: "Turn Off MFA").click()
        try await expect(page).toHaveURL("/account/authentication/manage?error=invalid-disable")
        try await expect(page.locator("#manage-mfa-code-validation-message")).toContainText("didn't match")
        #expect(try admin.column("totp_enabled") == "true")
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#manage-mfa-code").fill(try await Self.code(secret: secret, offset: 1))
        try await page.getByRole(.button, name: "Turn Off MFA").click()
        try await expect(page).toHaveURL("/account/authentication/setup?notice=disabled")
        try await expect(page.locator(".page-alerts .alert-view")).toContainText("is off")
        #expect(try admin.column("totp_enabled") == "false")
        #expect(try admin.column("totp_secret") == "")
        #expect(try admin.column("recovery_codes_hash") == "")
        try await page.openHydrated("/admin-console")
        try await expect(page.locator(".admin-console-sidebar-view a[href='/account/authentication/setup']").first)
          .toBeAttached()
      }
      let actions = try TestAdmin.query(
        "SELECT string_agg(event_logs.action, ',' ORDER BY event_logs.created_at) FROM event_logs JOIN users ON users.id = event_logs.user_id WHERE users.username = '\(admin.username)' AND event_logs.action IN ('mfa_enable','recovery_code_use','recovery_codes_regenerate','mfa_disable');"
      )
      #expect(actions == "mfa_enable,recovery_code_use,recovery_codes_regenerate,mfa_disable", "logged: \(actions)")
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  /// Protected tables (`sessions`, `_fluent_migrations`) are strictly
  /// read-only under `AdminDatabasePolicy` (no edit/delete controls and 403 on
  /// direct mutation requests). Editable operational tables
  /// (`computorium_worker_assignments`) support bulk delete via POST behind a
  /// confirmation dialog.
  @Test(arguments: gnorium.engines, Layout.allCases)
  func protectedTablesAreReadOnlyAndOperationalBulkDeletePostsAfterDialog(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let viewport = layout.viewport(for: engine)
    let throwawayRow = UUID().uuidString
    func removeThrowawayRow() {
      _ = try? TestAdmin.query("DELETE FROM computorium_worker_assignments WHERE id = '\(throwawayRow)';")
    }
    do {
      try await admin.signIn()
      let throwawaySession = try admin.newestSessionID()
      let sessionsBefore = try admin.sessionCount()
      _ = try TestAdmin.query("""
        INSERT INTO computorium_worker_assignments (id, worker_number, task_id, owner, process, kind, started_at, finished_at, outcome)
          VALUES ('\(throwawayRow)', 1, gen_random_uuid(), '\(admin.username)', 'explication', 'bibliographic', now() - interval '1 minute', now(), 'finished');
        """)
      try await withPage(engine, gnorium, viewport: viewport, cookies: [admin.cookie]) { page in
        // 1. Protected confidential table (`sessions`): read-only, no selection/delete controls, POST refused with 403.
        try await Self.open(page, "/admin-console/database/sessions", sheet: "table-browser-view", layout: layout, name: "sessions")
        try await expect(page.locator("form.table-browser-delete-form")).toHaveCount(0)
        try await expect(page.locator(".table-action-toolbar")).toHaveCount(0)
        try await expect(page.locator(".action-delete")).toHaveCount(0)
        try await expect(page.locator("input[name='row-selection']")).toHaveCount(0)
        let deleteProtectedStatus = try await page.evaluate(
          """
          fetch('/admin-console/database/sessions/delete', {
            method: 'POST',
            credentials: 'same-origin',
            headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
            body: 'ids=' + encodeURIComponent(JSON.stringify(['\(throwawaySession)']))
          }).then(r => r.status)
          """, as: Int.self)
        #expect(deleteProtectedStatus == 403, "protected table sessions delete must return 403, got \(deleteProtectedStatus)")
        try await page.clearDiagnostics()
        #expect(try admin.sessionCount() == sessionsBefore, "protected sessions row must remain untouched")

        // 2. Editable operational table (`computorium_worker_assignments`): bulk delete is a POST after a dialog.
        try await Self.open(
          page, "/admin-console/database/computorium_worker_assignments", sheet: "table-browser-view",
          layout: layout, name: "worker-assignments")
        try await expect(
          page.locator(
            "form.table-browser-delete-form[method='post'][action='/admin-console/database/computorium_worker_assignments/delete']"
          )
        ).toHaveCount(1)
        let throwawayBox = page.locator("input[name='row-selection'][value='\(throwawayRow)']")
        try await throwawayBox.check()
        try await expect(page.locator(".selection-count")).toHaveText("1 selected")

        // Unchecking the last selected row must clear selection to 0 (never fall back to callbackId).
        try await throwawayBox.uncheck()
        try await expect(page.locator(".selection-count")).toHaveText("0 selected")
        try await expect(page.locator(".action-delete")).toBeDisabled()
        try await throwawayBox.check()
        try await expect(page.locator(".selection-count")).toHaveText("1 selected")

        // Cancel deletes nothing.
        let dialog = page.locator(".table-browser-delete-dialog")
        try await page.locator(".action-delete").click()
        try await expect(dialog).toBeVisible()
        try await expect(dialog.locator(".dialog-header-title")).toHaveText("Delete 1 row?")
        try await dialog.locator(".dialog-default-button button").click()
        try await expect(dialog).not.toBeVisible()
        #expect(
          try TestAdmin.query("SELECT COUNT(*) FROM computorium_worker_assignments WHERE id = '\(throwawayRow)';") == "1")

        try await page.locator(".action-delete").click()
        try await dialog.locator(".dialog-primary-button button").click()
        // The answer is the table again, without the row.
        try await expect(throwawayBox).toHaveCount(0)
        try await expect(page).toHaveURL("/admin-console/database/computorium_worker_assignments")
        try await expect(page.locator(".table-browser-view")).toBeVisible()
      }
      #expect(
        try TestAdmin.query("SELECT COUNT(*) FROM computorium_worker_assignments WHERE id = '\(throwawayRow)';") == "0",
        "the throwaway operational row is deleted")
    } catch {
      removeThrowawayRow()
      try await admin.remove(after: error)
    }
    removeThrowawayRow()
    try await admin.remove()
  }

  /// Sets up MFA from the setup page and returns its secret and the
  /// recovery codes the next page shows.
  static func enableMFA(_ page: Page, username: String, layout: Layout) async throws -> (secret: String, codes: [String]) {
    try await Self.open(page, "/account/authentication/setup", sheet: "setup-mfa-view", layout: layout, name: "mfa-setup")
    let form = page.locator("form.setup-mfa-form")
    try await expect(form.getByLabel("Code")).toHaveAttribute("inputmode", "numeric")
    try await expect(form.getByLabel("Code")).toHaveAttribute("autocomplete", "one-time-code")
    try await expect(page.locator(".setup-mfa-qr-code img")).toBeVisible()
    let secret = try await page.locator(".setup-mfa-secret code").textContent()
    try await form.getByLabel("Code").fill(try await Self.code(secret: secret, offset: -1))
    try await form.getByRole(.button, name: "Enable MFA").click()

    // The recovery codes, once: to copy, or to download as a text file.
    // Hydrated before anything is clicked: a click on Continue while the
    // page still loads is lost.
    try await expect(page.locator(".recovery-codes-view")).toBeVisible()
    try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
    try await Self.check(page, sheet: "recovery-codes-view", layout: layout, name: "mfa-recovery-codes")
    try await Self.expectLinked(page, sheet: "copyable-code-view", name: "mfa-recovery-codes")
    try await expect(page.locator(".page-alerts .alert-view")).toContainText("won't be shown again")
    try await expect(page.locator(".recovery-codes-list .copyable-code-copy")).toHaveAttribute(
      "aria-label", "Copy recovery codes")
    let download = page.locator("a.recovery-codes-download")
    try await expect(download).toHaveAttribute("download", "gnorium-recovery-codes-\(username).txt")
    let href = try #require(try await download.getAttribute("href"))
    #expect(href.hasPrefix("data:text/plain;charset=utf-8,"))
    let codes = try await Self.shownCodes(page)
    #expect(codes.count == 8)
    for code in codes { #expect(href.contains(code), "the file holds \(code)") }
    return (secret, codes)
  }

  /// The recovery codes the page shows, one a line.
  static func shownCodes(_ page: Page) async throws -> [String] {
    // The raw text, lines and all (a locator's text is whitespace-normalized).
    let text = try await page.evaluate(
      "document.querySelector('.recovery-codes-list code').textContent", as: String.self)
    let codes = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    for code in codes {
      #expect(code.range(of: "^[A-Z2-9]{4}-[A-Z2-9]{4}$", options: .regularExpression) != nil, "\(code)")
    }
    return codes
  }

  static func quoted(_ text: String) -> String {
    "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
  }

  static func open(_ page: Page, _ path: String, sheet: String, layout: Layout, name: String) async throws {
    try await page.openHydrated(path)
    try await check(page, sheet: sheet, layout: layout, name: name)
  }

  /// The page's view is there, `all.css` is linked, AND representative
  /// component styles actually took effect (catching missing component rules
  /// even when `all.css` is linked).
  static func check(_ page: Page, sheet: String, layout: Layout, name: String) async throws {
    try await expect(page.locator(".\(sheet)").first).toBeAttached()
    try await expectLinked(page, sheet: sheet, name: name)
    try await expectComponentStyled(page, sheet: sheet, name: name)
    if let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] {
      try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("admin-\(layout)-\(name).png"))
    }
    try await page.expectNoHorizontalOverflow()
    try await page.expectNoErrors()
  }

  static func expectLinked(_ page: Page, sheet: String, name: String) async throws {
    let linked = try await page.evaluate(
      "[...document.querySelectorAll('link[rel=stylesheet]')].map(l => new URL(l.href).pathname)", as: [String].self)
    #expect(linked.contains { $0 == "/style-sheets/all.css" }, "\(name): all.css is not linked: \(linked)")
    if sheet == "admin-sidebar-view" {
      let styled = try await page.evaluate(
        """
        (() => {
          const list = document.querySelector('.admin-sidebar-view .admin-sidebar-list');
          if (!list) return false;
          const s = getComputedStyle(list);
          return s.display === 'flex' && s.flexDirection === 'column' && s.listStyleType === 'none';
        })()
        """, as: Bool.self)
      #expect(styled, "\(name): admin-sidebar-view component rules did not apply")
    }
  }

  static func expectComponentStyled(_ page: Page, sheet: String, name: String) async throws {
    let checkJS: String? = switch sheet {
    case "admin-console-dashboard-view":
      """
      (() => {
        const c = document.querySelector('.console-container');
        if (!c) return false;
        const s = getComputedStyle(c);
        return s.display === 'flex' && s.flexDirection === 'column' && parseFloat(s.rowGap) >= 24;
      })()
      """
    case "users-view":
      """
      (() => {
        const el = document.querySelector('.users-view');
        if (!el) return false;
        const s = getComputedStyle(el);
        return s.display === 'flex' && s.flexDirection === 'column' && parseFloat(s.rowGap) >= 24;
      })()
      """
    case "admin-console-user-view":
      """
      (() => {
        const el = document.querySelector('.admin-console-user');
        const dl = document.querySelector('.admin-console-user-details');
        if (!el || !dl) return false;
        const es = getComputedStyle(el), ds = getComputedStyle(dl);
        return es.display === 'flex' && es.flexDirection === 'column' && ds.display === 'grid';
      })()
      """
    case "database-view", "table-browser-view", "table-row-details-view", "table-row-editor-view",
      "manage-mfa-view", "verify-mfa-view":
      """
      (() => {
        const el = document.querySelector('.\(sheet)');
        if (!el) return false;
        const s = getComputedStyle(el);
        return s.display === 'flex' && s.flexDirection === 'column' && parseFloat(s.rowGap) >= 16;
      })()
      """
    case "setup-mfa-view":
      """
      (() => {
        const el = document.querySelector('.setup-mfa-view');
        const qr = document.querySelector('.setup-mfa-qr-code');
        if (!el || !qr) return false;
        const es = getComputedStyle(el), qs = getComputedStyle(qr);
        return es.display === 'flex' && es.flexDirection === 'column' && qs.display === 'flex' && parseFloat(qs.paddingTop) >= 12;
      })()
      """
    case "recovery-codes-view":
      """
      (() => {
        const el = document.querySelector('.recovery-codes-view');
        const actions = document.querySelector('.recovery-codes-actions');
        if (!el || !actions) return false;
        const es = getComputedStyle(el), as_ = getComputedStyle(actions);
        return es.display === 'flex' && es.flexDirection === 'column' && as_.display === 'flex' && as_.flexDirection === 'column';
      })()
      """
    default:
      nil
    }
    if let checkJS {
      let styled = try await page.evaluate(checkJS, as: Bool.self)
      #expect(styled, "\(name): component stylesheet rules for .\(sheet) did not apply")
    }
  }

  /// Generates a 6-digit code guaranteed not to match `secret` in the ±2 step window.
  static func invalidCode(secret: String) throws -> String {
    let valid = Set(try (-2...2).map { try Self.totpCode(secret: secret, offset: Int64($0)) })
    for candidate in ["000000", "111111", "222222", "333333", "444444", "555555", "666666"] {
      if !valid.contains(candidate) { return candidate }
    }
    return "999999"
  }

  /// An RFC 6238 code (SHA-1, 30 seconds, 6 digits) for a base32 secret at
  /// `currentCounter + offset`. When `offset == -1` near the end of a 30s
  /// tick, waits briefly for the next tick so the `-1` code stays within the
  /// server's `window: 1` acceptance range.
  static func code(secret: String, offset: Int64 = 0) async throws -> String {
    if offset < 0 {
      let rem = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 30)
      if rem > 26.0 {
        try await Task.sleep(for: .milliseconds(Int((30.2 - rem) * 1000)))
      }
    }
    return try totpCode(secret: secret, offset: offset)
  }

  private static func totpCode(secret: String, offset: Int64) throws -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var bits = 0
    var value = 0
    var key: [UInt8] = []
    for character in secret.uppercased() where character != "=" && !character.isWhitespace {
      guard let index = alphabet.firstIndex(of: character) else { throw WebTestError("The secret is not base32.") }
      value = (value << 5) | index
      bits += 5
      if bits >= 8 {
        key.append(UInt8((value >> (bits - 8)) & 0xFF))
        bits -= 8
      }
    }
    let step = Int64(floor(Date().timeIntervalSince1970 / 30)) + offset
    var counter = UInt64(max(0, step)).bigEndian
    let message = Data(bytes: &counter, count: 8)
    let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
    let offset = Int(mac[mac.count - 1] & 0x0F)
    let number =
      (UInt32(mac[offset] & 0x7F) << 24) | (UInt32(mac[offset + 1]) << 16) | (UInt32(mac[offset + 2]) << 8)
      | UInt32(mac[offset + 3])
    return String(format: "%06d", number % 1_000_000)
  }
}
