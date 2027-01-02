import Foundation
import Security
import WebTests

/// A throwaway admin account for one test (or, with `admin: false`, a plain
/// one), signed in by cookie.
///
/// Nobody's password is typed or stored. The account is registered over the
/// ordinary same-origin HTTP lifecycle against the isolated run server:
/// step-1 `POST /auth/register` with its sealed `form-token`, genuine email
/// verification read from `TestMailSink` (`GNORIUM_TEST_MAIL_SINK_DIR`), and
/// step-2 `POST /auth/register` with matching `confirmPassword` and any hidden
/// attempt fields. A random password is generated here and held only in memory,
/// so the server hashes it its own way; if `admin == true`, the account is made
/// an admin with one UPDATE in the run's database (`WebTestServer`: never
/// `gnorium_dev`).
///
/// `remove()` never touches the event log, which is history: its rows name
/// their user, and `event_logs.user_id` is ON DELETE RESTRICT (server
/// migration 0385). Submitted input, palinodes, committed prompt vignettes, and
/// locutions are history too, so an account any of those name cannot lose its
/// row either. One shared contribution predicate (`hasContributionsSQL`) drives
/// both ordinary removal and the stale-account sweep: an account none of those
/// tables name is deleted outright (one DELETE verified to remove 1 row, as
/// the run's database's owner; its sessions go by cascade); an account any of
/// them names is deleted the way its owner deletes it, through Delete account
/// with its password (`AccountDeletion`: private data erased, the row kept
/// for the username, as for every deleted account). Either way a failure
/// throws; nothing is left behind silently. The leftovers of killed runs are
/// swept in `create` by the same rule.
///
/// The database is the run's (`WebTestServer.databaseURL`, as its owner);
/// `GNORIUM_PSQL` names the psql binary.
struct TestAdmin: Sendable {
  /// Verified registration state produced by the server's genuine email
  /// verification flow (`GET /auth/register` -> `POST /auth/register` ->
  /// `TestMailSink` -> `/auth/verify-email` -> verified `GET /auth/register`).
  struct VerifiedRegistration: Sendable {
    let email: String
    let cookies: [Cookie]
    /// Hidden fields present in the rendered second-stage registration form
    /// (for example, Wave 59 `attemptID`), forwarded verbatim on completion.
    let hiddenFields: [String: String]
  }

  /// Minimal HTML `<form>` structure extracted for server-rendered auth flows.
  struct ParsedForm: Equatable, Sendable {
    let action: String
    let method: String
    let classes: [String]
    let hiddenFields: [String: String]
    let inputNames: Set<String>
    let inputIDs: Set<String>
  }

  let username: String
  let cookie: Cookie
  /// The random password, in memory only, for a test that types it (Delete
  /// account asks for it). Never printed.
  let password: String
  private let baseURL: URL

  var email: String { "\(username)@gnorium.test" }

  /// Why an admin cannot be made here, if it cannot: the tests that need
  /// one skip with this.
  static func unavailableReason() -> String? {
    psqlPath == nil ? "psql was not found (set GNORIUM_PSQL); signed-in tests need it to make a test admin." : nil
  }

  /// References to `users.id` that mark an account as holding immutable
  /// history or public contributions. Shared by ordinary removal, direct-delete
  /// guarding, and the stale sweep so the paths can never diverge.
  static let contributionReferences: [(table: String, column: String)] = [
    ("event_logs", "user_id"),
    ("submissions", "user_id"),
    ("prompt_vignettes", "committed_by_user_id"),
    ("locutions", "author_id"),
    ("locutions", "instance_by"),
    ("vignette_palinodes", "submitted_by_user_id"),
    ("bibliographic_palinodes", "submitted_by_user_id"),
    ("lexicographic_palinodes", "submitted_by_user_id"),
  ]

  /// SQL predicate over `users` that is true when any contribution or history
  /// row references `users.id`.
  static var hasContributionsSQL: String {
    "("
      + contributionReferences.map {
        "EXISTS (SELECT 1 FROM \($0.table) WHERE \($0.table).\($0.column) = users.id)"
      }.joined(separator: " OR ")
      + ")"
  }

  /// SQL sweeping stale uncontributed throwaway accounts left by killed runs.
  static var staleSweepSQL: String {
    """
    WITH stale AS (
      SELECT id FROM users
      WHERE username LIKE 'web\\_tests\\_%' AND email LIKE 'web\\_tests\\_%@gnorium.test'
        AND created_at < now() - interval '1 hour' AND NOT \(hasContributionsSQL)
    ), cleared AS (
      DELETE FROM registration_challenges WHERE completed_user_id IN (SELECT id FROM stale)
    )
    DELETE FROM users WHERE id IN (SELECT id FROM stale);
    """
  }

  /// SQL checking whether `username` is already soft-deleted and whether it has
  /// any contribution/history references (using the same predicate as sweep).
  static func removalStateQuery(_ username: String) -> String {
    "SELECT (deleted_at IS NOT NULL)::text || ' ' || (\(hasContributionsSQL))::text FROM users WHERE username = '\(username)';"
  }

  /// Executes step 1 of registration and the genuine `/auth/verify-email`
  /// handshake using the isolated test mail sink, asserting that `/auth/register`
  /// actually renders the second-stage account creation form before returning.
  ///
  /// Handles both direct `GET /auth/verify-email?token=...` redemption and
  /// non-consuming confirmation forms (`GET` -> same-origin `POST`) cleanly.
  static func beginVerifiedRegistration(
    baseURL: URL,
    email: String? = nil,
    mailSink: TestMailSink? = nil
  ) async throws -> VerifiedRegistration {
    guard let sink = mailSink ?? WebTestServer.mailSink else {
      throw WebTestError(
        "Isolated test mail sink (\(TestMailSink.environmentKey)) is not configured for \(baseURL.absoluteString)."
      )
    }
    let address = email ?? "web_tests_\(randomHex(bytes: 5))@gnorium.test"
    let registerURL = baseURL.appendingPathComponent("auth/register")
    var jar = CookieJar(baseURL: baseURL)

    // 1. Load step-1 GET /auth/register to obtain the server-issued `form-token`.
    let (step1Page, step1Data) = try await get(registerURL, cookies: jar.cookies(for: registerURL))
    guard step1Page.statusCode == 200 else {
      throw WebTestError(
        "GET /auth/register failed with HTTP \(step1Page.statusCode): \(bodySnippet(step1Data))")
    }
    jar.store(from: step1Page, requestURL: registerURL)
    let step1HTML = String(decoding: step1Data, as: UTF8.self)
    guard let step1Form = registrationForm(in: step1HTML),
      let formToken = step1Form.hiddenFields["form-token"],
      !formToken.isEmpty
    else {
      throw WebTestError("GET /auth/register did not render a step-1 registration form with form-token.")
    }

    // Snapshot existing sink filenames before submitting so only new mail matches.
    let priorFilenames = Set(sink.snapshotMessages().map(\.filename))

    // 2. Submit step-1 POST /auth/register with same-origin headers and email.
    var step1Fields: [(String, String)] = step1Form.hiddenFields
      .sorted { $0.key < $1.key }
      .map { ($0.key, $0.value) }
    step1Fields.append(("email", address))
    let (step1Submit, step1SubmitData) = try await post(
      registerURL,
      step1Fields,
      cookies: jar.cookies(for: registerURL),
      accept: "application/json",
      referer: registerURL)
    guard step1Submit.statusCode == 200 || step1Submit.statusCode == 302 || step1Submit.statusCode == 303 else {
      throw WebTestError(
        "Step-1 POST /auth/register for \(address) failed with HTTP \(step1Submit.statusCode): \(bodySnippet(step1SubmitData))"
      )
    }
    jar.store(from: step1Submit, requestURL: registerURL)

    // 3. Read the genuine verification link from the isolated test mail sink.
    let verificationURL = try await sink.waitForVerificationURL(
      to: address, baseURL: baseURL, excluding: priorFilenames, timeout: .seconds(15))

    // 4. Follow GET /auth/verify-email?token=... (supporting both direct GET
    //    redemption and Wave 59 non-consuming GET confirmation form -> POST).
    let (verifyResponse, verifyData) = try await get(
      verificationURL, cookies: jar.cookies(for: verificationURL))
    jar.store(from: verifyResponse, requestURL: verificationURL)

    var nextRegisterURL = registerURL
    switch verifyResponse.statusCode {
    case 302, 303:
      if let redirected = resolveSameOriginLocation(
        from: verifyResponse, relativeTo: verificationURL, baseURL: baseURL)
      {
        nextRegisterURL = redirected
      }
    case 200:
      let verifyHTML = String(decoding: verifyData, as: UTF8.self)
      guard let confirmForm = verificationConfirmationForm(in: verifyHTML) else {
        throw WebTestError(
          "GET \(verificationURL.path) answered HTTP 200 without a confirmation POST form: \(bodySnippet(verifyData))"
        )
      }
      let confirmTarget: URL
      if confirmForm.action.isEmpty {
        confirmTarget = verificationURL
      } else if let resolved = URL(string: confirmForm.action, relativeTo: verificationURL)?.absoluteURL,
        origin(of: resolved) == origin(of: baseURL)
      {
        confirmTarget = resolved
      } else {
        throw WebTestError(
          "Verification confirmation form pointed to invalid or cross-origin action '\(confirmForm.action)'.")
      }
      let confirmFields = confirmForm.hiddenFields
        .sorted { $0.key < $1.key }
        .map { ($0.key, $0.value) }
      let (confirmResponse, confirmData) = try await post(
        confirmTarget,
        confirmFields,
        cookies: jar.cookies(for: confirmTarget),
        accept: "text/html",
        referer: verificationURL)
      jar.store(from: confirmResponse, requestURL: confirmTarget)
      guard confirmResponse.statusCode == 200 || confirmResponse.statusCode == 302 || confirmResponse.statusCode == 303 else {
        throw WebTestError(
          "POST \(confirmTarget.path) verification confirmation failed with HTTP \(confirmResponse.statusCode): \(bodySnippet(confirmData))"
        )
      }
      if let redirected = resolveSameOriginLocation(
        from: confirmResponse, relativeTo: confirmTarget, baseURL: baseURL)
      {
        nextRegisterURL = redirected
      }
    default:
      throw WebTestError(
        "GET \(verificationURL.path) failed with HTTP \(verifyResponse.statusCode): \(bodySnippet(verifyData))"
      )
    }

    // 5. Load /auth/register with the server-issued cookies and require the
    //    second-stage account creation form to actually be rendered.
    let (step2Page, step2Data) = try await get(
      nextRegisterURL, cookies: jar.cookies(for: nextRegisterURL))
    guard step2Page.statusCode == 200 else {
      throw WebTestError(
        "Verified GET \(nextRegisterURL.path) failed with HTTP \(step2Page.statusCode): \(bodySnippet(step2Data))"
      )
    }
    jar.store(from: step2Page, requestURL: nextRegisterURL)
    let step2HTML = String(decoding: step2Data, as: UTF8.self)
    guard let secondStage = secondStageRegistrationForm(in: step2HTML) else {
      throw WebTestError(
        "Verified registration state for \(address) did not render the second-stage /auth/register form."
      )
    }
    guard !jar.allCookies.isEmpty else {
      throw WebTestError("Verified registration state for \(address) yielded no session/verification cookies.")
    }
    return VerifiedRegistration(
      email: address,
      cookies: jar.allCookies,
      hiddenFields: secondStage.hiddenFields)
  }

  /// `admin: false` leaves the account a plain contributor (the same throwaway
  /// rules; only the role differs).
  static func create(
    baseURL: URL,
    admin: Bool = true,
    mailSink: TestMailSink? = nil
  ) async throws -> TestAdmin {
    // A run killed mid-test leaves its account behind; sweep those (and only
    // those: web_tests_ accounts on the reserved .test domain, an hour old,
    // with no contributions or history references; one that is referenced is
    // history and without its password can't be deleted through the site).
    try runSQL(staleSweepSQL)
    let suffix = randomHex(bytes: 5)
    // The username rule: 3–20 lowercase letters, digits and underscores.
    let username = "web_tests_\(suffix)"
    let email = "\(username)@gnorium.test"
    let password = randomPassword()

    let verified = try await beginVerifiedRegistration(baseURL: baseURL, email: email, mailSink: mailSink)
    let registerURL = baseURL.appendingPathComponent("auth/register")

    var fields: [(String, String)] = verified.hiddenFields
      .sorted { $0.key < $1.key }
      .map { ($0.key, $0.value) }
    fields.append(contentsOf: [
      ("full-name", "Web Tests"),
      ("username", username),
      ("password", password),
      ("confirmPassword", password),
      ("terms-and-policy", "true"),
    ])

    let (registered, registeredData) = try await post(
      registerURL,
      fields,
      cookies: verified.cookies,
      accept: "application/json",
      referer: registerURL)
    guard registered.statusCode == 201 else {
      throw WebTestError(
        "Registering the test admin failed with HTTP \(registered.statusCode): \(bodySnippet(registeredData))"
      )
    }

    let token = HTTPCookie.cookies(
      withResponseHeaderFields: stringHeaders(from: registered), for: registerURL
    ).first(where: { $0.name == "auth_token" })?.value

    return try await finalizeCommittedRegistration(
      username: username,
      email: email,
      password: password,
      baseURL: baseURL,
      admin: admin,
      authToken: token,
      responseBodySnippet: bodySnippet(registeredData),
      promoteAdmin: {
        try runSQL("UPDATE users SET role = 'admin' WHERE username = '\(username)' AND email = '\(email)';")
      },
      cleanup: {
        try await removeAccount(username: username, password: password, baseURL: baseURL)
      })
  }

  /// Establishes immediate cleanup ownership for an account whose HTTP 201
  /// registration has already committed on the server, removing it on any
  /// missing-cookie or role-promotion failure.
  static func finalizeCommittedRegistration(
    username: String,
    email: String,
    password: String,
    baseURL: URL,
    admin: Bool,
    authToken: String?,
    responseBodySnippet: @autoclosure () -> String,
    promoteAdmin: () throws -> Void,
    cleanup: () async throws -> Void
  ) async throws -> TestAdmin {
    do {
      guard let token = authToken, !token.isEmpty else {
        throw WebTestError(
          "Registering the test admin returned HTTP 201 without an auth_token cookie: \(responseBodySnippet())"
        )
      }
      if admin {
        try promoteAdmin()
      }
      return TestAdmin(
        username: username, cookie: Cookie(name: "auth_token", value: token, url: baseURL), password: password,
        baseURL: baseURL)
    } catch {
      do {
        try await cleanup()
      } catch let cleanupError {
        throw WebTestError(
          "\(error)\n…and removing the partially created test account \(username) failed too: \(cleanupError)"
        )
      }
      throw error
    }
  }

  private init(username: String, cookie: Cookie, password: String, baseURL: URL) {
    self.username = username
    self.cookie = cookie
    self.password = password
    self.baseURL = baseURL
  }

  /// Deletes this account and only this one (see the type's note): its row
  /// directly when no contribution/history table (`hasContributionsSQL`) names
  /// it, otherwise through Delete account (`AccountDeletion`).
  /// An account a test already deleted through the site is left as it is.
  /// Throws when the account isn't gone (never succeeds on a 0-row delete).
  func remove() async throws {
    try await Self.removeAccount(username: username, password: password, baseURL: baseURL)
  }

  /// Removes a committed throwaway account using only its username, password,
  /// and server base URL, preserving the contribution/history retention rules.
  static func removeAccount(username: String, password: String, baseURL: URL) async throws {
    let state = try query(removalStateQuery(username))
    switch state {
    case "":
      return  // no row: already gone
    case "false false":
      let deleted = try query(deleteStatement(username))
      guard deleted == "1" else {
        throw WebTestError(
          "Direct delete of throwaway account \(username) removed \(deleted.isEmpty ? "0" : deleted) rows.")
      }
    case "false true":
      // A fresh sign-in: the test may have signed its own session out or left
      // MFA enabled on this throwaway account. Clear every MFA column
      // (including `totp_enabled_at`) so re-sign-in never hits pending-MFA.
      try runSQL(clearMFAForRemovalSQL(username))
      let deleteURL = baseURL.appendingPathComponent("account/delete")
      let freshCookie = try await signIn(username: username, password: password, baseURL: baseURL)
      let (deleted, deletedData) = try await post(
        deleteURL,
        [("password", password), ("confirm", "on")],
        cookies: [freshCookie],
        accept: "text/html",
        referer: deleteURL)
      let now = try query(
        "SELECT (deleted_at IS NOT NULL AND email IS NULL)::text FROM users WHERE username = '\(username)';"
      )
      guard deleted.statusCode == 200, now == "true" else {
        throw WebTestError(
          "Deleting the test account \(username) through Delete account failed (HTTP \(deleted.statusCode)): \(bodySnippet(deletedData))"
        )
      }
    default:
      return  // "true …": a test deleted it through the site; the row stays, as for every deleted account
    }
  }

  /// For a test's error path: removes the account, then throws `error`; a
  /// removal that fails too is added to it, not hidden.
  func remove(after error: any Error) async throws -> Never {
    do {
      try await remove()
    } catch let removal {
      throw WebTestError("\(error)\n…and removing the test account failed too: \(removal)")
    }
    throw error
  }

  /// Clears all MFA state and admin role on a throwaway account before its
  /// cleanup re-sign-in so `AuthenticationService` (`totpEnabled || totpEnabledAt != nil`)
  /// and admin MFA enrollment middleware never block self-deletion cleanup.
  static func clearMFAForRemovalSQL(_ username: String) -> String {
    "UPDATE users SET role = NULL, totp_enabled = FALSE, totp_secret = NULL, totp_enabled_at = NULL, totp_last_step = NULL, recovery_codes_hash = NULL WHERE username = '\(username)' AND email = '\(username)@gnorium.test';"
  }

  /// Deletes this throwaway account's own uncontributed live row (after
  /// clearing its completed `registration_challenges` reference) and returns
  /// the number of deleted rows so a 0-row delete can never succeed silently.
  static func deleteStatement(_ username: String) -> String {
    """
    WITH target AS (
      SELECT id FROM users
      WHERE username = '\(username)' AND email = '\(username)@gnorium.test' AND NOT \(hasContributionsSQL)
    ), cleared AS (
      DELETE FROM registration_challenges WHERE completed_user_id IN (SELECT id FROM target)
    ), deleted AS (
      DELETE FROM users WHERE id IN (SELECT id FROM target) RETURNING 1
    ) SELECT count(*) FROM deleted;
    """
  }

  /// A new sign-in over HTTP, as its cookie: another session row of this
  /// account's (a throwaway row for a test to delete).
  @discardableResult
  func signIn() async throws -> Cookie {
    try await Self.signIn(username: username, password: password, baseURL: baseURL)
  }

  @discardableResult
  static func signIn(username: String, password: String, baseURL: URL) async throws -> Cookie {
    let signInURL = baseURL.appendingPathComponent("auth/sign-in")
    let (signedIn, signedInData) = try await post(
      signInURL,
      [("email-or-username", username), ("password", password)],
      accept: "application/json",
      referer: signInURL)
    guard signedIn.statusCode == 200,
      let token = HTTPCookie.cookies(
        withResponseHeaderFields: stringHeaders(from: signedIn), for: signInURL
      ).first(where: { $0.name == "auth_token" })?.value
    else {
      throw WebTestError(
        "Signing the test account in again failed with HTTP \(signedIn.statusCode): \(bodySnippet(signedInData))"
      )
    }
    return Cookie(name: "auth_token", value: token, url: baseURL)
  }

  /// This account's newest session row's id.
  func newestSessionID() throws -> String {
    try Self.query(
      "SELECT upper(sessions.id::text) FROM sessions JOIN users ON users.id = sessions.user_id WHERE users.username = '\(username)' ORDER BY sessions.created_at DESC LIMIT 1;"
    )
  }

  /// How many sign-in sessions this account has on the server.
  func sessionCount() throws -> Int {
    Int(
      try Self.query(
        "SELECT COUNT(*) FROM sessions JOIN users ON users.id = sessions.user_id WHERE users.username = '\(username)';"
      ).trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
  }

  /// One column of this account's row, as psql prints it ("" for null)—a
  /// uuid in upper case, its one text form (psql prints it lower).
  func column(_ name: String) throws -> String {
    try Self.query(
      "SELECT COALESCE(CASE WHEN pg_typeof(\(name)) = 'uuid'::regtype THEN upper(\(name)::text) ELSE \(name)::text END, '') FROM users WHERE username = '\(username)';"
    )
  }

  // MARK: - HTTP & HTML Form Helpers

  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
  }()

  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? { nil }
  }

  private struct CookieJar {
    private struct Entry {
      let cookie: Cookie
      let path: String
    }

    let baseURL: URL
    private var entries: [String: Entry] = [:]

    mutating func store(from response: HTTPURLResponse, requestURL: URL) {
      let cookies = HTTPCookie.cookies(
        withResponseHeaderFields: TestAdmin.stringHeaders(from: response), for: requestURL)
      let now = Date()
      for httpCookie in cookies {
        let expired = httpCookie.expiresDate.map { $0 <= now } ?? false
        if expired || httpCookie.value.isEmpty {
          entries.removeValue(forKey: httpCookie.name)
        } else {
          let cookie = Cookie(
            name: httpCookie.name,
            value: httpCookie.value,
            url: baseURL,
            httpOnly: httpCookie.isHTTPOnly,
            secure: httpCookie.isSecure)
          entries[httpCookie.name] = Entry(cookie: cookie, path: httpCookie.path)
        }
      }
    }

    func cookies(for requestURL: URL) -> [Cookie] {
      let requestPath = requestURL.path.isEmpty ? "/" : requestURL.path
      return entries.values
        .filter { entry in
          if entry.path.isEmpty || entry.path == "/" { return true }
          if requestPath == entry.path { return true }
          let prefix = entry.path.hasSuffix("/") ? entry.path : entry.path + "/"
          return requestPath.hasPrefix(prefix)
        }
        .map(\.cookie)
        .sorted { $0.name < $1.name }
    }

    var allCookies: [Cookie] {
      entries.values.map(\.cookie).sorted { $0.name < $1.name }
    }
  }

  /// Canonical `scheme://host[:port]` origin matching `AuthFormGuard.normalizedOrigin(of:)`.
  static func origin(of url: URL) -> String {
    TestMailSink.normalizedOrigin(of: url)
  }

  /// Builds a same-origin `POST` form request carrying explicit `Origin`,
  /// `Referer`, `Sec-Fetch-Site: same-origin`, `Accept`, and URL-encoded fields.
  static func makePOSTRequest(
    url: URL,
    form: [(String, String)],
    cookies: [Cookie] = [],
    accept: String = "application/json",
    referer: URL? = nil
  ) -> URLRequest {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.setValue(origin(of: url), forHTTPHeaderField: "Origin")
    request.setValue((referer ?? url).absoluteString, forHTTPHeaderField: "Referer")
    request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if !cookies.isEmpty {
      let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
      request.setValue(header, forHTTPHeaderField: "Cookie")
    }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    request.httpBody = Data(
      form.map { key, value in
        "\(key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
      }.joined(separator: "&").utf8)
    return request
  }

  private static func get(
    _ url: URL, cookies: [Cookie] = [], accept: String = "text/html"
  ) async throws -> (HTTPURLResponse, Data) {
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue(accept, forHTTPHeaderField: "Accept")
    if !cookies.isEmpty {
      let header = cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
      request.setValue(header, forHTTPHeaderField: "Cookie")
    }
    let (data, response) = try await session.data(for: request)
    return (response as! HTTPURLResponse, data)
  }

  private static func post(
    _ url: URL,
    _ form: [(String, String)],
    cookies: [Cookie] = [],
    accept: String = "application/json",
    referer: URL? = nil
  ) async throws -> (HTTPURLResponse, Data) {
    let request = makePOSTRequest(url: url, form: form, cookies: cookies, accept: accept, referer: referer)
    let (data, response) = try await session.data(for: request)
    return (response as! HTTPURLResponse, data)
  }

  private static func stringHeaders(from response: HTTPURLResponse) -> [String: String] {
    var out: [String: String] = [:]
    for (key, value) in response.allHeaderFields {
      if let k = key as? String, let v = value as? String {
        out[k] = v
      }
    }
    return out
  }

  private static func resolveSameOriginLocation(
    from response: HTTPURLResponse, relativeTo requestURL: URL, baseURL: URL
  ) -> URL? {
    let location = stringHeaders(from: response).first {
      $0.key.caseInsensitiveCompare("Location") == .orderedSame
    }?.value
    guard let location, !location.isEmpty,
      let resolved = URL(string: location, relativeTo: requestURL)?.absoluteURL,
      origin(of: resolved) == origin(of: baseURL)
    else {
      return nil
    }
    return resolved
  }

  private static func bodySnippet(_ data: Data) -> String {
    let text = String(decoding: data.prefix(300), as: UTF8.self)
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? "<empty body>" : text
  }

  static func registrationForm(in html: String) -> ParsedForm? {
    let forms = parseForms(in: html)
    return forms.first { $0.classes.contains("register-form") }
      ?? forms.first { $0.action == "/auth/register" || $0.action.hasSuffix("/auth/register") }
  }

  /// Returns the rendered second-stage `/auth/register` form only when every
  /// mandatory second-stage control is present in the HTML.
  static func secondStageRegistrationForm(in html: String) -> ParsedForm? {
    guard let form = registrationForm(in: html) else { return nil }
    let requiredControls = ["full-name", "username", "password", "confirmPassword", "terms-and-policy"]
    let allPresent = requiredControls.allSatisfy { control in
      form.inputNames.contains(control) || form.inputIDs.contains(control)
    }
    return allPresent ? form : nil
  }

  /// Finds the non-consuming email verification confirmation POST form
  /// (Wave 59 `F51`), excluding unrelated forms such as navbar sign-out.
  static func verificationConfirmationForm(in html: String) -> ParsedForm? {
    let postForms = parseForms(in: html).filter { $0.method == "post" }
    if let explicit = postForms.first(where: { $0.action.contains("verify-email") }) {
      return explicit
    }
    return postForms.first { !$0.action.contains("sign-out") }
  }

  /// Parses `<form>...</form>` blocks and their `<input>` controls cleanly,
  /// handling double-quoted, single-quoted, unquoted, and boolean attributes in
  /// any order.
  static func parseForms(in html: String) -> [ParsedForm] {
    var forms: [ParsedForm] = []
    var currentAction = ""
    var currentMethod = "get"
    var currentClasses: [String] = []
    var currentHidden: [String: String] = [:]
    var currentInputNames: Set<String> = []
    var currentInputIDs: Set<String> = []
    var inForm = false

    var cursor = html.startIndex
    while let open = html[cursor...].firstIndex(of: "<") {
      let afterOpen = html.index(after: open)
      guard afterOpen < html.endIndex else { break }

      // Skip HTML comments (`<!-- ... -->`).
      if html[afterOpen...].hasPrefix("!--") {
        if let endComment = html[afterOpen...].range(of: "-->") {
          cursor = endComment.upperBound
          continue
        }
        break
      }

      // Advance to the closing `>` of this tag while respecting quoted attributes.
      var scan = afterOpen
      var quote: Character? = nil
      while scan < html.endIndex {
        let ch = html[scan]
        if let activeQuote = quote {
          if ch == activeQuote { quote = nil }
        } else if ch == "\"" || ch == "'" {
          quote = ch
        } else if ch == ">" {
          break
        }
        scan = html.index(after: scan)
      }
      guard scan < html.endIndex else { break }
      let tagContent = String(html[afterOpen..<scan]).trimmingCharacters(in: .whitespacesAndNewlines)
      cursor = html.index(after: scan)
      guard !tagContent.isEmpty else { continue }

      let isClosing = tagContent.hasPrefix("/")
      let bodyStart = isClosing ? tagContent.index(after: tagContent.startIndex) : tagContent.startIndex
      let nameEnd = tagContent[bodyStart...].firstIndex { $0.isWhitespace || $0 == "/" } ?? tagContent.endIndex
      let tagName = tagContent[bodyStart..<nameEnd].lowercased()

      if isClosing {
        if tagName == "form", inForm {
          forms.append(
            ParsedForm(
              action: currentAction,
              method: currentMethod,
              classes: currentClasses,
              hiddenFields: currentHidden,
              inputNames: currentInputNames,
              inputIDs: currentInputIDs))
          inForm = false
        }
        continue
      }

      if tagName == "form" {
        if inForm {
          forms.append(
            ParsedForm(
              action: currentAction,
              method: currentMethod,
              classes: currentClasses,
              hiddenFields: currentHidden,
              inputNames: currentInputNames,
              inputIDs: currentInputIDs))
        }
        let attrs = parseHTMLAttributes(String(tagContent[nameEnd...]))
        currentAction = attrs["action"] ?? ""
        currentMethod = (attrs["method"] ?? "get").lowercased()
        currentClasses = (attrs["class"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        currentHidden = [:]
        currentInputNames = []
        currentInputIDs = []
        inForm = true
      } else if tagName == "input", inForm {
        let attrs = parseHTMLAttributes(String(tagContent[nameEnd...]))
        if let name = attrs["name"], !name.isEmpty {
          currentInputNames.insert(name)
          if (attrs["type"] ?? "text").lowercased() == "hidden" {
            currentHidden[name] = attrs["value"] ?? ""
          }
        }
        if let id = attrs["id"], !id.isEmpty {
          currentInputIDs.insert(id)
        }
      }
    }

    if inForm {
      forms.append(
        ParsedForm(
          action: currentAction,
          method: currentMethod,
          classes: currentClasses,
          hiddenFields: currentHidden,
          inputNames: currentInputNames,
          inputIDs: currentInputIDs))
    }
    return forms
  }

  private static func parseHTMLAttributes(_ raw: String) -> [String: String] {
    var attrs: [String: String] = [:]
    var idx = raw.startIndex
    while idx < raw.endIndex {
      while idx < raw.endIndex, raw[idx].isWhitespace || raw[idx] == "/" {
        idx = raw.index(after: idx)
      }
      guard idx < raw.endIndex else { break }
      let nameStart = idx
      while idx < raw.endIndex, !raw[idx].isWhitespace, raw[idx] != "=", raw[idx] != "/" {
        idx = raw.index(after: idx)
      }
      let name = raw[nameStart..<idx].lowercased()
      guard !name.isEmpty else {
        if idx < raw.endIndex { idx = raw.index(after: idx) }
        continue
      }
      while idx < raw.endIndex, raw[idx].isWhitespace {
        idx = raw.index(after: idx)
      }
      guard idx < raw.endIndex, raw[idx] == "=" else {
        attrs[name] = ""
        continue
      }
      idx = raw.index(after: idx)
      while idx < raw.endIndex, raw[idx].isWhitespace {
        idx = raw.index(after: idx)
      }
      guard idx < raw.endIndex else {
        attrs[name] = ""
        break
      }
      let value: String
      if raw[idx] == "\"" || raw[idx] == "'" {
        let quote = raw[idx]
        idx = raw.index(after: idx)
        let valueStart = idx
        while idx < raw.endIndex, raw[idx] != quote {
          idx = raw.index(after: idx)
        }
        value = String(raw[valueStart..<idx])
        if idx < raw.endIndex { idx = raw.index(after: idx) }
      } else {
        let valueStart = idx
        while idx < raw.endIndex, !raw[idx].isWhitespace, raw[idx] != "/" {
          idx = raw.index(after: idx)
        }
        value = String(raw[valueStart..<idx])
      }
      attrs[name] = decodeHTMLEntities(value)
    }
    return attrs
  }

  private static func decodeHTMLEntities(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&amp;", with: "&")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&#x27;", with: "'")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
  }

  // MARK: - Database

  static let psqlPath: String? = {
    let candidates = [
      ProcessInfo.processInfo.environment["GNORIUM_PSQL"],
      "/opt/homebrew/opt/postgresql@18/bin/psql",
      "/opt/homebrew/opt/postgresql@17/bin/psql",
      "/opt/homebrew/bin/psql",
      "/usr/local/bin/psql",
      "/Applications/Postgres.app/Contents/Versions/latest/bin/psql",
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
  }()

  /// The run's database, as its owner: never gnorium_dev (`WebTestServer`
  /// refuses to start otherwise).
  private static var databaseURL: String { WebTestServer.databaseURL }

  private static func runSQL(_ sql: String) throws {
    _ = try query(sql)
  }

  /// Validates SQL and target database before `psql` executes anything.
  /// External targets are strictly forbidden from deleting historical trace
  /// batches, and non-disposable or non-local databases are always refused.
  static func sqlRejectionReason(_ sql: String, databaseURL: String, isManagedEphemeral: Bool) -> String? {
    let dbName = WebTestServer.databaseName(of: databaseURL)
    if dbName.isEmpty || dbName.lowercased() == WebTestServer.devDatabase || !dbName.hasPrefix("gnorium_webtests_") {
      return "Refusing SQL against non-isolated database '\(dbName.isEmpty ? "<empty>" : dbName)'."
    }
    if let clusterError = WebTestServer.Harness.clusterValidationError(for: databaseURL) {
      return "Refusing SQL against unverified cluster: \(clusterError)"
    }
    if !isManagedEphemeral {
      let pattern = #"(?i)\bdelete\s+from\s+(?:"?public"?\.)?"?session_trace_batches"?\b"#
      if sql.range(of: pattern, options: .regularExpression) != nil {
        return "Refusing to execute DELETE FROM session_trace_batches against an external target."
      }
    }
    return nil
  }

  /// Runs `sql` against the run's database and returns what psql prints,
  /// unaligned and without headers. A test's own fixtures only: rows it
  /// makes under its throwaway account and removes after.
  static func query(_ sql: String) throws -> String {
    guard let psqlPath else { throw WebTestError(unavailableReason() ?? "psql is missing.") }
    let target = WebTestServer.target
    if let rejection = sqlRejectionReason(
      sql, databaseURL: target.databaseURL, isManagedEphemeral: target.isManagedEphemeral)
    {
      throw WebTestError(rejection)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: psqlPath)
    // A large seed (a long trace) goes by a file: an argument that long is
    // past the system's limit (E2BIG). So does any text beyond ASCII: a
    // process's arguments are passed as file system names
    // (`fileSystemRepresentation`), which decomposes them, so a precomposed
    // é written by `-c` was stored as e and a combining acute, a text no
    // row the server writes (in NFC, `IdentityText`) ever holds. Written
    // to a file, it is stored byte for byte as given. Others keep `-c`,
    // whose one statement string prints only its last result.
    var file: URL? = nil
    if sql.utf8.count > 64 * 1024 || sql.utf8.contains(where: { $0 > 0x7F }) {
      let written = FileManager.default.temporaryDirectory.appendingPathComponent("web-tests-\(UUID().uuidString).sql")
      try sql.write(to: written, atomically: true, encoding: .utf8)
      file = written
    }
    defer { if let file { try? FileManager.default.removeItem(at: file) } }
    process.arguments = [target.databaseURL, "-v", "ON_ERROR_STOP=1", "-q", "-At"] + (file.map { ["-f", $0.path] } ?? ["-c", sql])
    let output = Pipe()
    process.standardOutput = output
    let errors = Pipe()
    process.standardError = errors
    try process.run()
    let (stdoutData, stderrData) = Self.drainPipes(output: output, errors: errors)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let message = String(data: stderrData, encoding: .utf8) ?? ""
      throw WebTestError("psql failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    let printed = String(data: stdoutData, encoding: .utf8) ?? ""
    return printed.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Drains stdout and stderr concurrently before `waitUntilExit()` so large
  /// outputs (> 64 KB pipe buffer) never deadlock child processes.
  static func drainPipes(output: Pipe, errors: Pipe) -> (Data, Data) {
    final class Box: @unchecked Sendable { var data = Data() }
    let errBox = Box()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      errBox.data = errors.fileHandleForReading.readDataToEndOfFile()
      group.leave()
    }
    let outData = output.fileHandleForReading.readDataToEndOfFile()
    group.wait()
    return (outData, errBox.data)
  }

  // MARK: - Randomness

  private static func randomBytes(_ count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: count)
    precondition(SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess)
    return bytes
  }

  private static func randomHex(bytes: Int) -> String {
    randomBytes(bytes).map { String(format: "%02x", $0) }.joined()
  }

  private static func randomPassword() -> String {
    // Letters, digits and symbols, so any password rule is met.
    Data(randomBytes(24)).base64EncodedString() + "aZ9!"
  }
}

/// Runs `body` with `resource` and always executes `cleanup(resource)` on both
/// normal return and thrown errors. When both `body` and `cleanup` throw,
/// `combineErrors` merges them so neither failure is hidden.
func withAsyncCleanup<Resource, T>(
  _ resource: Resource,
  cleanup: (Resource) async throws -> Void,
  combineErrors: (any Error, any Error) -> any Error = { primary, removal in
    WebTestError("\(primary)\n…and cleanup failed too: \(removal)")
  },
  _ body: (Resource) async throws -> T
) async throws -> T {
  let result: T
  do {
    result = try await body(resource)
  } catch {
    do {
      try await cleanup(resource)
    } catch let cleanupError {
      throw combineErrors(error, cleanupError)
    }
    throw error
  }
  try await cleanup(resource)
  return result
}

/// Acquires a throwaway test account and enters its cleanup scope immediately
/// so any subsequent throwing setup step, nested account creation, or test body
/// failure always removes the account. Nest calls when a test needs multiple
/// accounts so every acquired account is removed even when an inner removal
/// fails.
@discardableResult
func withTestAdmin<T>(
  baseURL: URL,
  admin: Bool = true,
  mailSink: TestMailSink? = nil,
  _ body: (TestAdmin) async throws -> T
) async throws -> T {
  let account = try await TestAdmin.create(baseURL: baseURL, admin: admin, mailSink: mailSink)
  return try await withAsyncCleanup(
    account,
    cleanup: { try await $0.remove() },
    combineErrors: { primary, removal in
      WebTestError("\(primary)\n…and removing the test account \(account.username) failed too: \(removal)")
    },
    body)
}
