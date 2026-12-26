import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Fast authenticated fixture smoke tests verifying the full same-origin
/// registration lifecycle (`TestMailSink` -> `/auth/verify-email` ->
/// second-stage `/auth/register` with `confirmPassword`), browser sign-in, and
/// both cleanup paths (`F01`, `F02`).
@Suite("Wave 60 auth fixture smoke")
struct Wave60AuthFixtureSmokeTests {
  @Test(arguments: gnorium.engines)
  func beginVerifiedRegistrationRendersSecondStageFormInBrowser(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let verified = try await TestAdmin.beginVerifiedRegistration(baseURL: gnorium.baseURL)
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine), cookies: verified.cookies) { page in
      try await page.openHydrated("/auth/register")
      try await expect(page.locator("#full-name")).toBeVisible()
      try await expect(page.locator("#username")).toBeVisible()
      try await expect(page.locator("#password")).toBeVisible()
      try await expect(page.locator("#confirmPassword")).toBeVisible()
      try await expect(page.locator("#terms-and-policy")).toBeVisible()
      try await expect(page.locator("#email")).toHaveCount(0)
      try await page.expectNoErrors()
    }
  }

  @Test(arguments: gnorium.engines)
  func createAccountSignsInAndDirectDeletesWhenUncontributed(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let account = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    do {
      // Subsequent same-origin HTTP sign-in works and creates another session.
      _ = try await account.signIn()
      let sessionsAfterHTTP = try account.sessionCount()
      #expect(sessionsAfterHTTP >= 2)

      // Subsequent browser sign-in works through the live /auth/sign-in form.
      try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine)) { page in
        try await page.openHydrated("/auth/sign-in")
        try await page.locator("#email-or-username").fill(account.username)
        try await page.locator("#password").fill(account.password)
        try await page.locator("form.sign-in-form button[type='submit']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("home after sign-in") { $0.path == "/" }
        try await page.openHydrated("/account")
        try await expect(page.locator(".account-core-subtitle")).toContainText("@\(account.username)")
        try await page.expectNoErrors()
      }
    } catch {
      try await account.remove(after: error)
    }

    // Uncontributed cleanup path: direct DELETE removes the throwaway row outright.
    try await account.remove()
    let remainingState = try TestAdmin.query(TestAdmin.removalStateQuery(account.username))
    #expect(remainingState.isEmpty, "expected uncontributed account row to be deleted, got: \(remainingState)")
  }

  @Test
  func contributedAccountSoftDeletesThroughDeleteAccountDuringCleanup() async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let account = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    do {
      // Attach an immutable event_logs row referencing this throwaway account so
      // `remove()` MUST take the same-origin sign-in + POST /account/delete path.
      _ = try TestAdmin.query(
        """
        INSERT INTO event_logs (
          id, actor_type, user_id, action, outcome, resource_type, resource_id,
          details, record_hash, hash_rule, created_at
        )
        SELECT
          gen_random_uuid(), 'user', id, 'profile_update', 'success', 'user', id,
          'Wave 60 smoke fixture contribution',
          encode(sha256(convert_to('wave60-smoke-' || id::text, 'UTF8')), 'hex'),
          'v1', now()
        FROM users
        WHERE username = '\(account.username)';
        """
      )
      let stateBefore = try TestAdmin.query(TestAdmin.removalStateQuery(account.username))
      #expect(stateBefore == "false true")

      try await account.remove()
      let deletedAndErased = try TestAdmin.query(
        "SELECT (deleted_at IS NOT NULL AND email IS NULL)::text FROM users WHERE username = '\(account.username)';"
      )
      #expect(deletedAndErased == "true")

      // Repeated cleanup on an already soft-deleted account is an idempotent no-op.
      try await account.remove()
    } catch {
      try await account.remove(after: error)
    }
  }
}
