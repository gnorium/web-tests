import Foundation
import Security
import WebTests

/// A throwaway admin account for one test (or, with `admin: false`, a plain
/// one), signed in by cookie.
///
/// Nobody's password is typed or stored. The account is registered over
/// HTTP with a random password generated here and held only in memory, so
/// the server hashes it its own way; it is made an admin with one UPDATE in
/// the run's database (`WebTestServer`: never gnorium_dev), and signed in
/// over HTTP.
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
/// throws; nothing is left behind silently. The leftovers of killed runs are swept in `create` by the same rule.
///
/// The database is the run's (`WebTestServer.databaseURL`, as its owner);
/// `GNORIUM_PSQL` names the psql binary.
struct TestAdmin: Sendable {
  let username: String
  let cookie: Cookie
  /// The random password, in memory only, for a test that types it (Delete
  /// account asks for it). Never printed.
  let password: String
  private let baseURL: URL

  /// Why an admin cannot be made here, if it cannot: the tests that need
  /// one skip with this.
  static func unavailableReason() -> String? {
    psqlPath == nil ? "psql was not found (set GNORIUM_PSQL); signed-in tests need it to make a test admin." : nil
  }

  /// `admin: false` leaves the account a plain contributor (the same
  /// throwaway rules; only the role differs).
  /// A mailbox's proof, as the emailed link would set it: a throwaway
  /// address's challenge written already verified, and the cookie that opens
  /// the register page's second step—the account's name, password and terms.
  static func registrationProof(baseURL: URL) throws -> Cookie {
    let email = "web_tests_\(randomHex(bytes: 5))@gnorium.test"
    let proof = randomHex(bytes: 32)
    try runSQL(
      "INSERT INTO registration_challenges (id, email, token_hash, completion_hash, verified_at, expires_at, created_at) VALUES (gen_random_uuid(), '\(email)', encode(sha256(convert_to('\(randomHex(bytes: 32))', 'UTF8')), 'hex'), encode(sha256(convert_to('\(proof)', 'UTF8')), 'hex'), now(), now() + interval '15 minutes', now());"
    )
    return Cookie(name: "registration_proof", value: proof, url: baseURL)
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
    "DELETE FROM users WHERE username LIKE 'web\\_tests\\_%' AND email LIKE 'web\\_tests\\_%@gnorium.test' AND created_at < now() - interval '1 hour' AND NOT \(hasContributionsSQL);"
  }

  /// SQL checking whether `username` is already soft-deleted and whether it has
  /// any contribution/history references (using the same predicate as sweep).
  static func removalStateQuery(_ username: String) -> String {
    "SELECT (deleted_at IS NOT NULL)::text || ' ' || (\(hasContributionsSQL))::text FROM users WHERE username = '\(username)';"
  }

  static func create(baseURL: URL, admin: Bool = true) async throws -> TestAdmin {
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

    // Registration needs a proof that the mailbox is owned: the row the
    // emailed link would have verified, written here already verified, and
    // its completion token sent as the cookie the link would have set
    // (`RegistrationProof`). The token is held in memory only.
    let proof = randomHex(bytes: 32)
    try runSQL(
      "INSERT INTO registration_challenges (id, email, token_hash, completion_hash, verified_at, expires_at, created_at) VALUES (gen_random_uuid(), '\(email)', encode(sha256(convert_to('\(randomHex(bytes: 32))', 'UTF8')), 'hex'), encode(sha256(convert_to('\(proof)', 'UTF8')), 'hex'), now(), now() + interval '15 minutes', now());"
    )
    let (registered, _) = try await post(
      baseURL.appendingPathComponent("auth/register"),
      ["full-name": "Web Tests", "email": email, "username": username, "password": password, "terms-and-policy": "true"],
      cookie: Cookie(name: "registration_proof", value: proof, url: baseURL))
    guard registered.statusCode == 201,
      let token = HTTPCookie.cookies(
        withResponseHeaderFields: registered.allHeaderFields as? [String: String] ?? [:], for: baseURL
      ).first(where: { $0.name == "auth_token" })?.value
    else {
      throw WebTestError("Registering the test admin failed with HTTP \(registered.statusCode).")
    }

    if admin {
      try runSQL("UPDATE users SET role = 'admin' WHERE username = '\(username)' AND email = '\(email)';")
    }

    return TestAdmin(
      username: username, cookie: Cookie(name: "auth_token", value: token, url: baseURL), password: password,
      baseURL: baseURL)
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
    let state = try Self.query(Self.removalStateQuery(username))
    switch state {
    case "":
      return  // no row: already gone
    case "false false":
      let deleted = try Self.query(Self.deleteStatement(username))
      guard deleted == "1" else {
        throw WebTestError(
          "Direct delete of throwaway account \(username) removed \(deleted.isEmpty ? "0" : deleted) rows.")
      }
    case "false true":
      // A fresh sign-in: the test may have signed its own session out or left
      // MFA enabled on this throwaway account. Clear every MFA column
      // (including `totp_enabled_at`) so re-sign-in never hits pending-MFA.
      try Self.runSQL(Self.clearMFAForRemovalSQL(username))
      let (deleted, _) = try await Self.post(
        baseURL.appendingPathComponent("account/delete"), ["password": password, "confirm": "on"],
        cookie: try await signIn())
      let now = try Self.query("SELECT (deleted_at IS NOT NULL AND email IS NULL)::text FROM users WHERE username = '\(username)';")
      guard deleted.statusCode == 200, now == "true" else {
        throw WebTestError("Deleting the test account \(username) through Delete account failed (HTTP \(deleted.statusCode)).")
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

  /// Clears all MFA state on a throwaway account before its cleanup re-sign-in
  /// so `AuthenticationService` (`totpEnabled || totpEnabledAt != nil`) never
  /// diverts cleanup into a pending-MFA challenge.
  static func clearMFAForRemovalSQL(_ username: String) -> String {
    "UPDATE users SET totp_enabled = FALSE, totp_secret = NULL, totp_enabled_at = NULL, totp_last_step = NULL, recovery_codes_hash = NULL WHERE username = '\(username)' AND email = '\(username)@gnorium.test';"
  }

  /// Deletes this throwaway account's own uncontributed live row and returns
  /// the number of deleted rows so a 0-row delete can never succeed silently.
  static func deleteStatement(_ username: String) -> String {
    "WITH deleted AS (DELETE FROM users WHERE username = '\(username)' AND email = '\(username)@gnorium.test' AND NOT \(hasContributionsSQL) RETURNING 1) SELECT count(*) FROM deleted;"
  }

  /// A new sign-in over HTTP, as its cookie: another session row of this
  /// account's (a throwaway row for a test to delete).
  @discardableResult
  func signIn() async throws -> Cookie {
    let (signedIn, _) = try await Self.post(
      baseURL.appendingPathComponent("auth/sign-in"), ["email-or-username": username, "password": password])
    guard signedIn.statusCode == 200,
      let token = HTTPCookie.cookies(
        withResponseHeaderFields: signedIn.allHeaderFields as? [String: String] ?? [:], for: baseURL
      ).first(where: { $0.name == "auth_token" })?.value
    else {
      throw WebTestError("Signing the test account in again failed with HTTP \(signedIn.statusCode).")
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

  // MARK: - HTTP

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

  private static func post(_ url: URL, _ form: [String: String], cookie: Cookie? = nil) async throws -> (HTTPURLResponse, Data) {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    if let cookie { request.setValue("\(cookie.name)=\(cookie.value)", forHTTPHeaderField: "Cookie") }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    request.httpBody = Data(
      form.map { key, value in
        "\(key.addingPercentEncoding(withAllowedCharacters: allowed)!)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
      }.joined(separator: "&").utf8)
    let (data, response) = try await session.data(for: request)
    return (response as! HTTPURLResponse, data)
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
