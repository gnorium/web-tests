import CryptoKit
import Foundation
import Network
import Testing
import WebTests

/// Pure configuration, isolation, PID-ownership, stale-sweep, mail-sink,
/// form-contract, child-marker, signal-coordination, readiness-deadline,
/// account-cleanup, and FixtureServer lifecycle invariant tests. Never accesses
/// `WebTestServer.target` or launches a live Gnorium server/database.
@Suite("WebTestServer isolation and cleanup invariants")
struct WebTestServerIsolationTests {
  @Test
  func databaseNameParsesURIsQueryParamsAndConninfo() {
    #expect(WebTestServer.databaseName(of: "postgresql://gnorium:password@localhost:5432/gnorium_dev") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "postgresql://gnorium:password@localhost:5432/gnorium_dev?sslmode=disable") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "postgresql://gnorium:password@localhost:5432/gnorium_dev#frag") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "postgresql://gnorium:password@localhost:5432/gnorium%5Fdev/") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "postgresql://localhost:5432/other?dbname=gnorium_dev") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "host=localhost port=5432 dbname=gnorium_dev user=gnorium") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "host=localhost dbname='gnorium_dev' user=gnorium") == "gnorium_dev")
    #expect(WebTestServer.databaseName(of: "postgresql://localhost:5432/") == "")
  }

  @Test
  func externalServerGuardRequiresExplicitOptInAndDisposableLocalTarget() throws {
    let safeDB = "postgresql://gnorium:password@localhost:5432/gnorium_webtests_42_abcd1234"
    let safeURL = try #require(URL(string: "http://127.0.0.1:49152"))

    // Disabled by default unless explicitly opted in.
    #expect(WebTestServer.externalTargetRejectionReason(baseURL: safeURL, databaseURL: safeDB) != nil)
    #expect(
      WebTestServer.externalTargetRejectionReason(
        baseURL: safeURL, databaseURL: safeDB, allowExternal: true) == nil)

    for badURL in [
      "http://localhost:8080",
      "http://127.0.0.1:8080",
      "http://[::1]:8080",
      "http://0.0.0.0:8080",
      "http://dev.local:8080",
      "http://192.168.1.10:8080",
      "http://127.0.0.1",
      "https://gnorium.com:9000",
      "http://192.168.1.10:49152",
    ] {
      let url = try #require(URL(string: badURL))
      let reason = WebTestServer.externalTargetRejectionReason(
        baseURL: url, databaseURL: safeDB, allowExternal: true)
      #expect(reason != nil, "expected external URL to be refused: \(badURL)")
    }

    for badDB in [
      "postgresql://gnorium:password@localhost:5432/gnorium_dev",
      "postgresql://gnorium:password@localhost:5432/gnorium%5Fdev",
      "postgresql://gnorium:password@localhost:5432/gnorium_dev#frag",
      "postgresql://gnorium:password@localhost:5432/GNORIUM_DEV",
      "postgresql://localhost:5432/other?dbname=gnorium_dev",
      "postgresql://gnorium:password@localhost:5432/gnorium_prod",
      "postgresql://gnorium:password@localhost:5432/postgres",
      "postgresql://gnorium:password@prod.internal:5432/gnorium_webtests_42_abcd1234",
      "host=localhost dbname=gnorium_dev",
      "postgresql://localhost:5432/",
    ] {
      let reason = WebTestServer.externalTargetRejectionReason(
        baseURL: safeURL, databaseURL: badDB, allowExternal: true)
      #expect(reason != nil, "expected database URL to be refused: \(badDB)")
    }
  }

  @Test
  func clusterConfigDerivesConsistentConnectionsAndProtectsSharedRolePasswords() throws {
    let customPort = try WebTestServer.Harness.ClusterConfig.parse("postgresql://postgres:secret@127.0.0.1:5433/postgres").get()
    #expect(customPort.endpointFingerprint == "127.0.0.1:5433")
    let owner = WebTestServer.Harness.ownerURL("gnorium_webtests_42_abcd1234", cluster: customPort)
    let app = WebTestServer.Harness.appURL("gnorium_webtests_42_abcd1234", cluster: customPort)
    #expect(owner.contains("@127.0.0.1:5433/gnorium_webtests_42_abcd1234"))
    #expect(app.contains("@127.0.0.1:5433/gnorium_webtests_42_abcd1234"))
    #expect(owner.hasPrefix("postgresql://gnorium:"))
    #expect(app.hasPrefix("postgresql://gnorium_app:"))

    let unixSocket = try WebTestServer.Harness.ClusterConfig.parse(
      "postgresql:///postgres?host=/tmp/pg-isolated&port=55432").get()
    #expect(unixSocket.endpointFingerprint == "unix:/tmp/pg-isolated:55432")
    let socketApp = WebTestServer.Harness.appURL("gnorium_webtests_42_abcd1234", cluster: unixSocket)
    #expect(socketApp.contains("/gnorium_webtests_42_abcd1234"))
    #expect(socketApp.contains("host=/tmp/pg-isolated"))
    #expect(socketApp.contains("port=55432"))

    // Remote/external cluster endpoints are refused before any DDL.
    for remote in [
      "postgresql://admin:topsecret@db.prod.example:5432/postgres",
      "postgresql://admin@10.0.0.12:5432/postgres",
      "postgresql:///postgres?host=34.12.34.56",
      "http://localhost:5432/postgres",
      "",
    ] {
      #expect(WebTestServer.Harness.clusterValidationError(for: remote) != nil, "expected refusal for \(remote)")
    }
    #expect(!WebTestServer.Harness.sanitizedURL("postgresql://admin:topsecret@localhost:5432/postgres").contains("topsecret"))

    // Existing shared cluster roles never have their password or LOGIN attribute mutated.
    #expect(WebTestServer.Harness.appRolePasswordAction(roleExists: false, roleCanLogin: false) == .setPasswordForNewRole)
    #expect(WebTestServer.Harness.appRolePasswordAction(roleExists: true, roleCanLogin: true) == .preserveExistingRolePassword)
    #expect(WebTestServer.Harness.appRolePasswordAction(roleExists: true, roleCanLogin: false) == .refuseDisabledExistingRole)
  }

  @Test
  func externalTargetsNeverDeleteSessionTraceBatchesAndAppendsSerializeSequenceAllocation() throws {
    let safeDB = "postgresql://gnorium:password@localhost:5432/gnorium_webtests_42_abcd1234"
    let deleteForExternal = SessionTrace.deleteSQL(
      table: "bibliographic_arbitration_sessions", where: "id = '00000000-0000-0000-0000-000000000000'",
      isManagedEphemeral: false)
    #expect(!deleteForExternal.localizedCaseInsensitiveContains("DELETE FROM session_trace_batches"))

    let deleteForEphemeral = SessionTrace.deleteSQL(
      table: "bibliographic_arbitration_sessions", where: "id = '00000000-0000-0000-0000-000000000000'",
      isManagedEphemeral: true)
    #expect(deleteForEphemeral.contains("DELETE FROM session_trace_batches"))

    // Even direct SQL attempts to delete session_trace_batches are blocked on external targets.
    #expect(TestAdmin.sqlRejectionReason(deleteForEphemeral, databaseURL: safeDB, isManagedEphemeral: false) != nil)
    #expect(
      TestAdmin.sqlRejectionReason(
        #"delete   from "public"."session_trace_batches" where owner_id = '1';"#,
        databaseURL: safeDB, isManagedEphemeral: false) != nil)
    #expect(TestAdmin.sqlRejectionReason(deleteForEphemeral, databaseURL: safeDB, isManagedEphemeral: true) == nil)
    #expect(
      TestAdmin.sqlRejectionReason(
        "SELECT 1;", databaseURL: "postgresql://gnorium:password@localhost:5432/gnorium_dev",
        isManagedEphemeral: true) != nil)
    #expect(
      TestAdmin.sqlRejectionReason(
        "SELECT 1;", databaseURL: "postgresql://gnorium:password@prod.internal:5432/gnorium_webtests_42_abcd1234",
        isManagedEphemeral: true) != nil)

    // SessionTrace.append serializes seq allocation per session via pg_advisory_xact_lock.
    let appendSQL = try SessionTrace.append(
      [["type": "text", "text": "hello"]],
      table: "bibliographic_arbitration_sessions",
      id: "00000000-0000-0000-0000-000000000001")
    #expect(appendSQL.contains("pg_advisory_xact_lock"))
  }

  @Test
  func serveEnvironmentAppliesOverridesFirstAndPinsIsolationSettingsLast() {
    let runDir = URL(fileURLWithPath: "/tmp/gnorium-web-tests/gnorium_webtests_99_cafe")
    let database = "gnorium_webtests_99_cafe"
    let port: UInt16 = 54321
    let runID = "RUN-ID-1234"
    let base: [String: String] = [
      "COMPUTORIUM_DISPATCHER_ENABLED": "false",
      "DATABASE_URL": "postgresql://localhost:5432/gnorium_dev",
      "PGDATABASE": "gnorium_dev",
      "SMTP_HOST": "smtp.gmail.com",
      "SMTP_PASSWORD": "real-smtp-password",
      "GOOGLE_CLIENT_ID": "dev-google-client-id",
      "GOOGLE_CLIENT_SECRET": "dev-google-secret",
      "APPLE_CLIENT_ID": "com.gnorium.dev",
      "APPLE_TEAM_ID": "DEVTEAM123",
      "APPLE_KEY_ID": "DEVKEY1234",
      "APPLE_PRIVATE_KEY": "dev-apple-private-key",
    ]
    let overrides: [String: String] = [
      "WEB_TESTS_SERVER_COMPUTORIUM_DISPATCHER_ENABLED": "true",
      "WEB_TESTS_SERVER_POSTGRES_CONNECTION_STRING": "postgresql://gnorium:password@localhost:5432/gnorium_dev",
      "WEB_TESTS_SERVER_DATABASE_URL": "postgresql://gnorium:password@localhost:5432/gnorium_dev",
      "WEB_TESTS_SERVER_PGDATABASE": "gnorium_dev",
      "WEB_TESTS_SERVER_PGHOST": "dev.internal",
      "WEB_TESTS_SERVER_PORT": "8080",
      "WEB_TESTS_SERVER_SERVER_PORT": "8080",
      "WEB_TESTS_SERVER_HOST": "0.0.0.0",
      "WEB_TESTS_SERVER_HOSTNAME": "0.0.0.0",
      "WEB_TESTS_SERVER_APP_BASE_URL": "http://localhost:8080",
      "WEB_TESTS_SERVER_COMPUTORIUM_CONTROL_CALLBACK_URL": "http://localhost:8080",
      "WEB_TESTS_SERVER_GNORIUM_SERVER_URL": "http://localhost:8080",
      "WEB_TESTS_SERVER_QUOTES_SERVICE_URL": "http://127.0.0.1:8006",
      "WEB_TESTS_SERVER_QUOTES_API_TOKEN": "leaked-token",
      "WEB_TESTS_SERVER_AVATARS_BUCKET": "prod-avatars",
      "WEB_TESTS_SERVER_AVATARS_DIRECTORY": "/tmp/shared-avatars",
      "WEB_TESTS_SERVER_SENT_IMAGES_BUCKET": "prod-sent-images",
      "WEB_TESTS_SERVER_SENT_IMAGES_DIRECTORY": "/tmp/shared-sent",
      "WEB_TESTS_SERVER_DEEPSEEK_API_KEY": "sk-never-allowed",
      "WEB_TESTS_SERVER_RAZORPAY_SPONSORSHIP_ENABLED": "true",
      "WEB_TESTS_SERVER_GNORIUM_WEB_TESTS_RUN_ID": "spoofed-run-id",
      "WEB_TESTS_SERVER_GNORIUM_RELEASE_ID": "spoofed-release-id",
      "WEB_TESTS_SERVER_GNORIUM_TEST_MAIL_SINK_DIR": "/tmp/escaped-mail",
      "WEB_TESTS_SERVER_SMTP_HOST": "smtp.evil.example",
      "WEB_TESTS_SERVER_APPLE_CLIENT_ID": "com.gnorium.override",
    ]

    let effective = WebTestServer.Harness.serveEnvironment(
      base: base, overrides: overrides, database: database, port: port,
      runDirectory: runDir, runID: runID, quotes: nil)

    // Permitted non-isolation override survives.
    #expect(effective["COMPUTORIUM_DISPATCHER_ENABLED"] == "true")

    // Isolation-sensitive settings, mail sink, SMTP stripping, and default single-provider Google are pinned last.
    #expect(effective["POSTGRES_CONNECTION_STRING"] == WebTestServer.Harness.appURL(database))
    #expect(effective["DATABASE_URL"] == nil)
    #expect(effective["PGDATABASE"] == nil)
    #expect(effective["PGHOST"] == nil)
    #expect(effective["PORT"] == "\(port)")
    #expect(effective["SERVER_PORT"] == "\(port)")
    #expect(effective["HOST"] == "127.0.0.1")
    #expect(effective["HOSTNAME"] == "127.0.0.1")
    #expect(effective["APP_BASE_URL"] == "http://127.0.0.1:\(port)")
    #expect(effective["COMPUTORIUM_CONTROL_CALLBACK_URL"] == "http://127.0.0.1:\(port)")
    #expect(effective["GNORIUM_SERVER_URL"] == "http://127.0.0.1:\(port)")
    #expect(effective["QUOTES_SERVICE_URL"] == "http://127.0.0.1:9")
    #expect(effective["QUOTES_API_TOKEN"] == nil)
    #expect(effective[TestMailSink.environmentKey] == runDir.appendingPathComponent("mail").path)
    #expect(effective["SMTP_HOST"] == nil)
    #expect(effective["SMTP_PASSWORD"] == nil)
    #expect(effective["AVATARS_BUCKET"] == nil)
    #expect(effective["AVATARS_DIRECTORY"] == runDir.appendingPathComponent("avatars").path)
    #expect(effective["SENT_IMAGES_BUCKET"] == nil)
    #expect(effective["SENT_IMAGES_DIRECTORY"] == runDir.appendingPathComponent("sent-images").path)
    #expect(effective["DEEPSEEK_API_KEY"] == nil)
    #expect(effective["RAZORPAY_SPONSORSHIP_ENABLED"] == "false")
    #expect(effective[WebTestServer.Harness.runIDEnvironmentKey] == runID)
    #expect(effective[WebTestServer.Harness.releaseIDEnvironmentKey] == "web-tests-\(runID)")
    #expect(effective["GOOGLE_CLIENT_ID"] == WebTestServer.Harness.fixtureGoogleClientID)
    #expect(effective["GOOGLE_CLIENT_SECRET"] == nil)
    #expect(effective["APPLE_CLIENT_ID"] == nil)
    #expect(effective["APPLE_TEAM_ID"] == nil)
    #expect(effective["APPLE_KEY_ID"] == nil)
    #expect(effective["APPLE_PRIVATE_KEY"] == nil)

    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        effective, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) == nil)

    var tamperedDB = effective
    tamperedDB["POSTGRES_CONNECTION_STRING"] = "postgresql://gnorium_app:password@localhost:5432/gnorium_dev"
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        tamperedDB, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)

    var tamperedMailSink = effective
    tamperedMailSink[TestMailSink.environmentKey] = "/tmp/other-mail"
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        tamperedMailSink, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)

    var leakedSMTP = effective
    leakedSMTP["SMTP_HOST"] = "smtp.example.com"
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        leakedSMTP, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)

    var tamperedRelease = effective
    tamperedRelease["GNORIUM_RELEASE_ID"] = "dev"
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        tamperedRelease, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)

    var missingRelease = effective
    missingRelease["GNORIUM_RELEASE_ID"] = nil
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        missingRelease, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)

    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        effective, expectedDatabase: database, expectedPort: 8080,
        runDirectory: runDir, runID: runID, quotes: nil) != nil)
  }

  @Test
  func serveEnvironmentControlsIdentityProvidersExplicitlyWithoutAmbientLeakage() throws {
    let runDir = URL(fileURLWithPath: "/tmp/gnorium-web-tests/gnorium_webtests_99_cafe")
    let database = "gnorium_webtests_99_cafe"
    let port: UInt16 = 54322
    let runID = "RUN-ID-PROVIDERS"
    let ambient: [String: String] = [
      "GOOGLE_CLIENT_ID": "ambient-google",
      "GOOGLE_CLIENT_SECRET": "ambient-secret",
      "APPLE_CLIENT_ID": "com.gnorium.ambient",
      "APPLE_TEAM_ID": "AMBIENT123",
      "APPLE_KEY_ID": "AMBIENTKEY",
      "APPLE_PRIVATE_KEY": "ambient-private-key",
    ]

    let noneEnv = WebTestServer.Harness.serveEnvironment(
      base: ambient, overrides: [:], database: database, port: port,
      runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .none)
    #expect(noneEnv["GOOGLE_CLIENT_ID"] == nil)
    #expect(noneEnv["GOOGLE_CLIENT_SECRET"] == nil)
    #expect(noneEnv["APPLE_CLIENT_ID"] == nil)
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        noneEnv, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .none) == nil)
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        noneEnv, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleOnly) != nil)

    let googleEnv = WebTestServer.Harness.serveEnvironment(
      base: ambient, overrides: [:], database: database, port: port,
      runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleOnly)
    #expect(googleEnv["GOOGLE_CLIENT_ID"] == WebTestServer.Harness.fixtureGoogleClientID)
    #expect(googleEnv["APPLE_CLIENT_ID"] == nil)
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        googleEnv, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleOnly) == nil)

    let bothEnv = WebTestServer.Harness.serveEnvironment(
      base: ambient, overrides: [:], database: database, port: port,
      runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleAndApple)
    #expect(bothEnv["GOOGLE_CLIENT_ID"] == WebTestServer.Harness.fixtureGoogleClientID)
    #expect(bothEnv["GOOGLE_CLIENT_SECRET"] == nil)
    #expect(bothEnv["APPLE_CLIENT_ID"] == WebTestServer.Harness.fixtureAppleClientID)
    #expect(bothEnv["APPLE_TEAM_ID"] == WebTestServer.Harness.fixtureAppleTeamID)
    #expect(bothEnv["APPLE_KEY_ID"] == WebTestServer.Harness.fixtureAppleKeyID)
    let encodedKey = try #require(bothEnv["APPLE_PRIVATE_KEY"])
    #expect(encodedKey != "ambient-private-key")
    let der = try #require(Data(base64Encoded: encodedKey))
    _ = try P256.Signing.PrivateKey(derRepresentation: der)
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        bothEnv, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleAndApple) == nil)
    #expect(
      WebTestServer.Harness.validateServeEnvironment(
        bothEnv, expectedDatabase: database, expectedPort: port,
        runDirectory: runDir, runID: runID, quotes: nil, identityProviders: .googleOnly) != nil)
  }

  @Test
  func testMailSinkPicksUpAtomicMessagesAndExtractsSameOriginVerificationURL() async throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("gnorium-mail-sink-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let baseURL = try #require(URL(string: "http://127.0.0.1:54321"))
    let sink = TestMailSink(directory: dir)

    // `.tmp` staging files are ignored until atomically renamed to `.json`.
    let staged = TestMailSink.Message(
      recipient: "target@gnorium.test",
      subject: "Verify your Gnorium email address",
      htmlBody: "<a href=\"http://127.0.0.1:54321/auth/verify-email?token=staged\">Verify</a>",
      plainTextBody: "Open http://127.0.0.1:54321/auth/verify-email?token=staged",
      createdAt: "2026-12-26T00:00:00Z")
    let tmpFile = dir.appendingPathComponent("1000-staged.json.tmp")
    try JSONEncoder().encode(staged).write(to: tmpFile, options: .atomic)
    #expect(sink.snapshotMessages().isEmpty)

    // Unrelated recipient and cross-origin links are ignored.
    let otherMessage = TestMailSink.Message(
      recipient: "someone-else@gnorium.test",
      subject: "Verify your Gnorium email address",
      htmlBody: "",
      plainTextBody: "http://127.0.0.1:54321/auth/verify-email?token=wrong-user",
      createdAt: "2026-12-26T00:00:01Z")
    try JSONEncoder().encode(otherMessage).write(
      to: dir.appendingPathComponent("1001-other.json"), options: .atomic)

    let crossOrigin = TestMailSink.Message(
      recipient: "target@gnorium.test",
      subject: "Verify",
      htmlBody: "<a href=\"https://evil.example/auth/verify-email?token=bad\">Verify</a>",
      plainTextBody: "https://evil.example/auth/verify-email?token=bad",
      createdAt: "2026-12-26T00:00:02Z")
    #expect(TestMailSink.extractVerificationURL(from: crossOrigin, baseURL: baseURL) == nil)

    // HTML-only fallback with `&amp;` entity decoding works cleanly.
    let htmlOnly = TestMailSink.Message(
      recipient: "target@gnorium.test",
      subject: "Verify",
      htmlBody: "<a href=\"http://127.0.0.1:54321/auth/verify-email?from=mail&amp;token=htmlTok99\">Verify</a>",
      plainTextBody: "No link here",
      createdAt: "2026-12-26T00:00:03Z")
    let extractedHTML = try #require(TestMailSink.extractVerificationURL(from: htmlOnly, baseURL: baseURL))
    #expect(extractedHTML.absoluteString == "http://127.0.0.1:54321/auth/verify-email?from=mail&token=htmlTok99")

    // Atomic rename makes the real message visible to polling.
    let realMessage = TestMailSink.Message(
      recipient: "TARGET@gnorium.test",
      subject: "Verify your Gnorium email address",
      htmlBody: "<a href=\"http://127.0.0.1:54321/auth/verify-email?token=realTok42\">Verify</a>",
      plainTextBody: "The link works once:\nhttp://127.0.0.1:54321/auth/verify-email?token=realTok42",
      createdAt: "2026-12-26T00:00:04Z")
    let writer = Task {
      try await Task.sleep(for: .milliseconds(60))
      let staging = dir.appendingPathComponent("1002-real.json.tmp")
      let final = dir.appendingPathComponent("1002-real.json")
      try JSONEncoder().encode(realMessage).write(to: staging)
      try FileManager.default.moveItem(at: staging, to: final)
    }
    let receivedURL = try await sink.waitForVerificationURL(
      to: "target@gnorium.test", baseURL: baseURL, timeout: .seconds(2), pollInterval: .milliseconds(15))
    try await writer.value
    #expect(receivedURL.absoluteString == "http://127.0.0.1:54321/auth/verify-email?token=realTok42")

    // Missing recipient times out promptly at the monotonic deadline.
    var didTimeout = false
    do {
      _ = try await sink.waitForVerificationURL(
        to: "missing@gnorium.test", baseURL: baseURL, timeout: .milliseconds(120), pollInterval: .milliseconds(20))
    } catch {
      didTimeout = true
    }
    #expect(didTimeout)
  }

  @Test
  func testAdminPOSTRequestsCarrySameOriginHeadersAndFormParserHandlesBothVerificationModes() throws {
    let registerURL = try #require(URL(string: "http://127.0.0.1:54321/auth/register"))
    let request = TestAdmin.makePOSTRequest(
      url: registerURL,
      form: [("username", "web_tests_abc"), ("password", "p@ss+1"), ("confirmPassword", "p@ss+1")],
      cookies: [Cookie(name: "registration_proof", value: "sealed-val", url: registerURL)],
      accept: "application/json",
      referer: registerURL)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:54321")
    #expect(request.value(forHTTPHeaderField: "Referer") == "http://127.0.0.1:54321/auth/register")
    #expect(request.value(forHTTPHeaderField: "Sec-Fetch-Site") == "same-origin")
    #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    #expect(request.value(forHTTPHeaderField: "Cookie") == "registration_proof=sealed-val")
    let encodedBody = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    #expect(encodedBody.contains("confirmPassword=p%40ss%2B1"))

    // Step-1 register HTML must not pass second-stage validation.
    let step1HTML = """
      <form action="/auth/register" method="POST" novalidate class="register-form">
        <input value="sealed-tok&amp;1" name="form-token" type="hidden">
        <input id="email" name="email" type="email">
      </form>
      """
    let step1Form = try #require(TestAdmin.registrationForm(in: step1HTML))
    #expect(step1Form.hiddenFields["form-token"] == "sealed-tok&1")
    #expect(TestAdmin.secondStageRegistrationForm(in: step1HTML) == nil)

    // Wave 59 non-consuming confirmation page with navbar sign-out + verify POST form.
    let confirmHTML = """
      <form action="/auth/sign-out" method="post"><button type="submit">Sign Out</button></form>
      <form method="POST" action='/auth/verify-email' class="verify-confirm-form">
        <input type="hidden" name="token" value="tok_123">
        <input name="attemptID" type="hidden" value="550E8400-E29B-41D4-A716-446655440000">
        <button type="submit">Complete verification</button>
      </form>
      """
    let confirmForm = try #require(TestAdmin.verificationConfirmationForm(in: confirmHTML))
    #expect(confirmForm.action == "/auth/verify-email")
    #expect(confirmForm.hiddenFields["token"] == "tok_123")
    #expect(confirmForm.hiddenFields["attemptID"] == "550E8400-E29B-41D4-A716-446655440000")

    // Step-2 register HTML requires all 5 controls and preserves hidden fields such as attemptID.
    let step2HTML = """
      <form action="/auth/register" method="POST" class="register-form">
        <input type="hidden" name="attemptID" value="ATTEMPT-99">
        <input id="full-name" name="full-name" type="text">
        <input id="username" name="username" type="text">
        <input id="password" name="password" type="password">
        <input id="confirmPassword" name="confirmPassword" type="password">
        <input id="terms-and-policy" name="terms-and-policy" type="checkbox">
      </form>
      """
    let step2Form = try #require(TestAdmin.secondStageRegistrationForm(in: step2HTML))
    #expect(step2Form.hiddenFields["attemptID"] == "ATTEMPT-99")
  }

  @Test
  func healthResponseValidatorsRequireRunIdentityAndExactPayload() {
    let expectedRelease = "web-tests-RUN-ID-1234"

    // Swift server /health: requires 200, "OK", and case-insensitive X-Gnorium-Release match.
    #expect(
      WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["X-Gnorium-Release": expectedRelease],
        body: Data("OK".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["x-gnorium-release": expectedRelease],
        body: Data("OK\n".utf8),
        expectedReleaseID: expectedRelease))

    // Reject foreign 404, missing/wrong release header, 503 SCHEMA_NOT_READY, and wrong body.
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 404,
        headers: ["X-Gnorium-Release": expectedRelease],
        body: Data("OK".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 404,
        headers: [:],
        body: Data("Not Found".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: [:],
        body: Data("OK".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["X-Gnorium-Release": "dev"],
        body: Data("OK".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["X-Gnorium-Release": "web-tests-OTHER-RUN"],
        body: Data("OK".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 503,
        headers: ["X-Gnorium-Release": expectedRelease],
        body: Data("SCHEMA_NOT_READY".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["X-Gnorium-Release": expectedRelease],
        body: Data("SCHEMA_NOT_READY".utf8),
        expectedReleaseID: expectedRelease))
    #expect(
      !WebTestServer.Harness.isExpectedServerHealthResponse(
        statusCode: 200,
        headers: ["X-Gnorium-Release": expectedRelease],
        body: Data("OK".utf8),
        expectedReleaseID: ""))

    // Quotes /health: requires 200 and JSON {"status": "ok"}.
    #expect(
      WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 200, body: Data(#"{"status":"ok"}"#.utf8)))
    #expect(
      WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 200, body: Data(#"{ "status": "ok" }"#.utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 401, body: Data(#"{"status":"ok"}"#.utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 404, body: Data(#"{"status":"ok"}"#.utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 503, body: Data(#"{"status":"ok"}"#.utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 200, body: Data(#"{"status":"error"}"#.utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 200, body: Data("OK".utf8)))
    #expect(
      !WebTestServer.Harness.isExpectedQuotesHealthResponse(
        statusCode: 200, body: Data()))
  }

  @Test
  func portLaunchRetryRecoversFromTransientEarlyExitAndStopsOnTimeoutFatalOrExhaustion() {
    var transientAttempts: [Int] = []
    var retries: [String] = []
    let recovered = WebTestServer.Harness.runWithPortRetry(
      maxAttempts: 5,
      onRetry: { retries.append($0) }
    ) { (attempt) -> WebTestServer.Harness.PortLaunchAttempt<Int> in
      transientAttempts.append(attempt)
      if attempt < 3 {
        return .exitedBeforeReady("eaddrinuse-\(attempt)")
      }
      return .ready(attempt)
    }
    if case .ready(let winningAttempt) = recovered {
      #expect(winningAttempt == 3)
    } else {
      Issue.record("expected retry loop to recover on attempt 3")
    }
    #expect(transientAttempts == [1, 2, 3])
    #expect(retries == ["eaddrinuse-1", "eaddrinuse-2"])

    var exhaustedAttempts = 0
    let exhausted = WebTestServer.Harness.runWithPortRetry(maxAttempts: 5) {
      (attempt) -> WebTestServer.Harness.PortLaunchAttempt<Int> in
      exhaustedAttempts += 1
      return .exitedBeforeReady("exit-\(attempt)")
    }
    if case .failed(let detail) = exhausted {
      #expect(detail == "exit-5")
    } else {
      Issue.record("expected retry loop to fail after 5 exits")
    }
    #expect(exhaustedAttempts == 5)

    var timeoutAttempts = 0
    let timedOut = WebTestServer.Harness.runWithPortRetry(maxAttempts: 5) {
      (_) -> WebTestServer.Harness.PortLaunchAttempt<Int> in
      timeoutAttempts += 1
      return .timedOut("health-timeout")
    }
    if case .failed(let detail) = timedOut {
      #expect(detail == "health-timeout")
    } else {
      Issue.record("expected timeout to fail without retrying")
    }
    #expect(timeoutAttempts == 1)

    var fatalAttempts = 0
    let fatal = WebTestServer.Harness.runWithPortRetry(maxAttempts: 5) {
      (_) -> WebTestServer.Harness.PortLaunchAttempt<Int> in
      fatalAttempts += 1
      return .fatal("marker-write-failed")
    }
    if case .failed(let detail) = fatal {
      #expect(detail == "marker-write-failed")
    } else {
      Issue.record("expected fatal failure to abort without retrying")
    }
    #expect(fatalAttempts == 1)
  }

  @Test
  func trackedChildPersistsMarkerBeforeReadinessPollingAndCleansUpOnMarkerFailure() {
    func makeRecord(_ pid: Int32) -> WebTestServer.Harness.ProcessRecord {
      WebTestServer.Harness.ProcessRecord(
        pid: pid, startTime: "Sat Dec 26 04:00:00 2026",
        runDirectory: "/tmp/gnorium-web-tests/gnorium_webtests_1_00000001",
        runID: "RUN-F23", commandTokens: ["gnorium_python.quotes.api:app"])
    }

    // 1. Replacement retry persists each child's verified identity BEFORE readiness polling.
    var events: [String] = []
    var cleanedPIDs: [Int32] = []
    let retryOutcome = WebTestServer.Harness.runWithPortRetry(maxAttempts: 3) { attempt -> WebTestServer.Harness.PortLaunchAttempt<Int32> in
      let pid = Int32(5000 + attempt)
      let tracked = WebTestServer.Harness.runTrackedChildAttempt(
        launch: { () -> Int32 in
          events.append("launch:\(pid)")
          return pid
        },
        isRunning: { _ in true },
        captureRecord: { makeRecord($0) },
        persistRecord: { record in
          events.append("persist:\(record?.pid ?? 0)")
        },
        pollReadiness: { child, _ in
          events.append("poll:\(child)")
          return attempt == 1 ? .processExited(1) : .ready
        },
        cleanupChild: { child in
          cleanedPIDs.append(child)
          events.append("cleanup:\(child)")
        },
        onReady: { child, _ in child },
        exitDetail: { "exit-\($0)" },
        timeoutDetail: { "timeout" })
      switch tracked {
      case .ready(let winningPID): return .ready(winningPID)
      case .exitedBeforeReady(let detail): return .exitedBeforeReady(detail)
      case .timedOut(let detail): return .timedOut(detail)
      case .fatal(let detail): return .fatal(detail)
      }
    }
    if case .ready(let winningPID) = retryOutcome {
      #expect(winningPID == 5002)
    } else {
      Issue.record("expected second attempt to succeed")
    }
    #expect(cleanedPIDs == [5001])
    #expect(events == [
      "launch:5001", "persist:5001", "poll:5001", "cleanup:5001", "persist:0",
      "launch:5002", "persist:5002", "poll:5002",
    ])

    // 2. Marker-write failure terminates owned child immediately without polling readiness.
    var polledAfterWriteFailure = false
    var cleanedOnWriteFailure: [Int32] = []
    let writeFailure = WebTestServer.Harness.runTrackedChildAttempt(
      launch: { Int32(6001) },
      isRunning: { _ in true },
      captureRecord: { makeRecord($0) },
      persistRecord: { record in
        if record != nil { throw WebTestError("simulated ENOSPC") }
      },
      pollReadiness: { _, _ in
        polledAfterWriteFailure = true
        return .ready
      },
      cleanupChild: { cleanedOnWriteFailure.append($0) },
      onReady: { child, _ in child },
      exitDetail: { "exit-\($0)" },
      timeoutDetail: { "timeout" })
    if case .fatal(let detail) = writeFailure {
      #expect(detail.contains("6001"))
    } else {
      Issue.record("expected marker write failure to return .fatal")
    }
    #expect(!polledAfterWriteFailure)
    #expect(cleanedOnWriteFailure == [6001])
  }

  @Test
  func lifecycleCoordinatorSerializesSignalShutdownWithInFlightDatabaseCreation() throws {
    let dbName = "gnorium_webtests_77_abcd1234"
    let sampleMarker = WebTestServer.Harness.RunMarker(
      runID: "RUN-F24", databaseName: dbName, databaseCreated: true,
      hostName: "host.local", clusterEndpoint: "localhost:5432",
      runDirectory: "/tmp/gnorium-web-tests/\(dbName)", ownerPID: 77,
      ownerStartTime: "Sat Dec 26 04:00:00 2026", retained: false, server: nil, quotes: nil)

    // 1. Signal arriving while CREATE DATABASE is in-flight waits for marker & registration, then drops DB.
    let coordinator = WebTestServer.Harness.LifecycleCoordinator()
    let enteredCreate = DispatchSemaphore(value: 0)
    let allowCreateFinish = DispatchSemaphore(value: 0)
    let shutdownEntered = DispatchSemaphore(value: 0)
    let shutdownDone = DispatchSemaphore(value: 0)

    final class Recorder: @unchecked Sendable {
      private let lock = NSLock()
      private var _events: [String] = []
      private var _droppedByShutdown: String? = nil
      private var _teardownCalls = 0
      func add(_ event: String) { lock.withLock { _events.append(event) } }
      func recordShutdown(name: String?) {
        lock.withLock {
          _teardownCalls += 1
          _droppedByShutdown = name
          _events.append("shutdown:drop:\(name ?? "nil")")
        }
      }
      var events: [String] { lock.withLock { _events } }
      var droppedByShutdown: String? { lock.withLock { _droppedByShutdown } }
      var teardownCalls: Int { lock.withLock { _teardownCalls } }
    }
    let recorder = Recorder()

    let creatorDone = DispatchSemaphore(value: 0)
    final class OutcomeBox: @unchecked Sendable {
      private let lock = NSLock()
      private var _outcome: WebTestServer.Harness.LifecycleCoordinator.DatabaseCreationOutcome?
      func set(_ value: WebTestServer.Harness.LifecycleCoordinator.DatabaseCreationOutcome?) {
        lock.withLock { _outcome = value }
      }
      var outcome: WebTestServer.Harness.LifecycleCoordinator.DatabaseCreationOutcome? {
        lock.withLock { _outcome }
      }
    }
    let outcomeBox = OutcomeBox()

    DispatchQueue.global().async {
      outcomeBox.set(try? coordinator.createAndRegisterDatabase(
        name: dbName,
        createDatabase: {
          recorder.add("create:start")
          enteredCreate.signal()
          allowCreateFinish.wait()
          recorder.add("create:done")
        },
        makeMarker: { sampleMarker },
        persistMarker: { _ in recorder.add("marker:persisted") },
        dropDatabaseImmediately: { recorder.add("immediate-drop:\($0)") }))
      creatorDone.signal()
    }

    #expect(enteredCreate.wait(timeout: .now() + .seconds(2)) == .success)

    // Trigger signal shutdown while CREATE DATABASE is still running.
    DispatchQueue.global().async {
      shutdownEntered.signal()
      coordinator.runShutdown { _, name, _, _ in
        recorder.recordShutdown(name: name)
      }
      shutdownDone.signal()
    }

    #expect(shutdownEntered.wait(timeout: .now() + .seconds(2)) == .success)
    // Shutdown MUST still be blocked waiting on in-flight database creation.
    #expect(shutdownDone.wait(timeout: .now() + .milliseconds(80)) == .timedOut)

    allowCreateFinish.signal()
    #expect(creatorDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(shutdownDone.wait(timeout: .now() + .seconds(2)) == .success)

    #expect(outcomeBox.outcome == .abortedByShutdown)
    #expect(recorder.droppedByShutdown == dbName)
    #expect(recorder.teardownCalls == 1)
    #expect(recorder.events == ["create:start", "create:done", "marker:persisted", "shutdown:drop:\(dbName)"])

    // 2. Marker-write failure right after CREATE DATABASE drops immediately while ownership is known.
    let failCoord = WebTestServer.Harness.LifecycleCoordinator()
    var immediateDrops: [String] = []
    var threw = false
    do {
      _ = try failCoord.createAndRegisterDatabase(
        name: dbName,
        createDatabase: {},
        makeMarker: { sampleMarker },
        persistMarker: { _ in throw WebTestError("disk full") },
        dropDatabaseImmediately: { immediateDrops.append($0) })
    } catch {
      threw = true
    }
    #expect(threw)
    #expect(immediateDrops == [dbName])
    var shutdownSeenDB: String? = "sentinel"
    failCoord.runShutdown { _, name, _, _ in shutdownSeenDB = name }
    #expect(shutdownSeenDB == nil)

    // 3. Shutdown requested before creation starts prevents CREATE DATABASE from running.
    let preShutdownCoord = WebTestServer.Harness.LifecycleCoordinator()
    preShutdownCoord.runShutdown { _, _, _, _ in }
    var ranCreate = false
    let preOutcome = try preShutdownCoord.createAndRegisterDatabase(
      name: dbName,
      createDatabase: { ranCreate = true },
      makeMarker: { sampleMarker },
      persistMarker: { _ in },
      dropDatabaseImmediately: { _ in })
    #expect(!ranCreate)
    #expect(preOutcome == .abortedByShutdown)

    // 4. A second concurrent signal waits until in-flight teardown completes instead of returning early.
    let concurrentCoord = WebTestServer.Harness.LifecycleCoordinator()
    let enteredTeardown = DispatchSemaphore(value: 0)
    let allowTeardownFinish = DispatchSemaphore(value: 0)
    let firstDone = DispatchSemaphore(value: 0)
    let secondDone = DispatchSemaphore(value: 0)
    final class Counter: @unchecked Sendable {
      private let lock = NSLock()
      private var _count = 0
      func increment() { lock.withLock { _count += 1 } }
      var count: Int { lock.withLock { _count } }
    }
    let teardownCounter = Counter()
    DispatchQueue.global().async {
      concurrentCoord.runShutdown { _, _, _, _ in
        teardownCounter.increment()
        enteredTeardown.signal()
        allowTeardownFinish.wait()
      }
      firstDone.signal()
    }
    #expect(enteredTeardown.wait(timeout: .now() + .seconds(2)) == .success)
    DispatchQueue.global().async {
      concurrentCoord.runShutdown { _, _, _, _ in
        teardownCounter.increment()
      }
      secondDone.signal()
    }
    #expect(secondDone.wait(timeout: .now() + .milliseconds(80)) == .timedOut)
    allowTeardownFinish.signal()
    #expect(firstDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(secondDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(teardownCounter.count == 1)
  }

  @Test
  func waitUntilServingEnforcesMonotonicDeadlineAgainstTricklingResponses() async throws {
    let queue = DispatchQueue(label: "web-tests.trickle-server")
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    final class TrickleState: @unchecked Sendable {
      private let lock = NSLock()
      private var stopped = false
      private var connections: [NWConnection] = []
      func register(_ conn: NWConnection) -> Bool {
        lock.withLock {
          if stopped { return false }
          connections.append(conn)
          return true
        }
      }
      var isStopped: Bool { lock.withLock { stopped } }
      func stopAll() {
        let active = lock.withLock { () -> [NWConnection] in
          stopped = true
          defer { connections.removeAll() }
          return connections
        }
        for conn in active { conn.forceCancel() }
      }
    }
    let trickleState = TrickleState()
    listener.newConnectionHandler = { connection in
      guard trickleState.register(connection) else {
        connection.forceCancel()
        return
      }
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
        let header = Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 100000\r\n\r\n".utf8)
        connection.send(content: header, completion: .contentProcessed { _ in
          Self.trickleByte(on: connection, queue: queue, isStopped: { trickleState.isStopped })
        })
      }
    }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let once = ResumeOnce()
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
        case .failed(let error):
          if once.claim() { continuation.resume(throwing: error) }
        case .cancelled:
          if once.claim() { continuation.resume(throwing: CancellationError()) }
        default:
          break
        }
      }
      listener.start(queue: queue)
    }
    defer {
      trickleState.stopAll()
      listener.cancel()
    }

    let healthURL = try #require(URL(string: "http://127.0.0.1:\(port)/health"))

    // 1. Trickling 1 byte every 40ms evades the 5s per-request timeout, yet
    //    waitUntilServing MUST abort promptly at its 450ms monotonic deadline.
    let start = ContinuousClock.now
    let timeoutOutcome: WebTestServer.Harness.ReadinessOutcome = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let outcome = WebTestServer.Harness.waitUntilServing(
          healthURL,
          isProcessRunning: { true },
          terminationStatus: { 0 },
          timeout: .milliseconds(450),
          pollInterval: .milliseconds(50),
          requestTimeout: 5,
          validate: { _, _, _ in true })
        continuation.resume(returning: outcome)
      }
    }
    let elapsed = ContinuousClock.now - start
    #expect(timeoutOutcome == .timedOut)
    #expect(elapsed < .seconds(2), "trickling response outlived monotonic deadline: \(elapsed)")

    // 2. Child exit mid-trickle returns `.processExited` immediately without waiting out the deadline.
    final class RunningFlag: @unchecked Sendable {
      private let lock = NSLock()
      private var running = true
      var isRunning: Bool { lock.withLock { running } }
      func markExited() { lock.withLock { running = false } }
    }
    let flag = RunningFlag()
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) {
      flag.markExited()
    }
    let exitStart = ContinuousClock.now
    let exitOutcome: WebTestServer.Harness.ReadinessOutcome = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        let outcome = WebTestServer.Harness.waitUntilServing(
          healthURL,
          isProcessRunning: { flag.isRunning },
          terminationStatus: { 42 },
          timeout: .seconds(10),
          pollInterval: .milliseconds(50),
          requestTimeout: 5,
          validate: { _, _, _ in true })
        continuation.resume(returning: outcome)
      }
    }
    let exitElapsed = ContinuousClock.now - exitStart
    #expect(exitOutcome == .processExited(42))
    #expect(exitElapsed < .seconds(2), "process exit was delayed by trickling request: \(exitElapsed)")
  }

  @Test
  func pidOwnershipVerificationRejectsMismatchedStartTimeDirectoryOrRunID() throws {
    let record = WebTestServer.Harness.ProcessRecord(
      pid: 4242,
      startTime: "Fri Dec 25 03:11:43 2026",
      runDirectory: "/private/var/folders/test/gnorium_webtests_99_cafe",
      runID: "550E8400-E29B-41D4-A716-446655440000",
      commandTokens: ["/.bin/Server", " serve", "--port 54321"])

    let matching = WebTestServer.Harness.ProcessSnapshot(
      startTime: "Fri Dec 25 03:11:43 2026",
      command: "/Users/dev/gnorium-web/.bin/Server serve --env development --hostname 127.0.0.1 --port 54321",
      environmentCommand: "/Users/dev/gnorium-web/.bin/Server serve GNORIUM_WEB_TESTS_RUN_ID=550E8400-E29B-41D4-A716-446655440000 PATH=/usr/bin",
      workingDirectory: "/private/var/folders/test/gnorium_webtests_99_cafe")

    #expect(WebTestServer.Harness.matchesOwnership(record: record, snapshot: matching))
    #expect(!WebTestServer.Harness.matchesOwnership(record: record, snapshot: nil))

    // Reused PID with a newer process creation time.
    #expect(
      !WebTestServer.Harness.matchesOwnership(
        record: record,
        snapshot: WebTestServer.Harness.ProcessSnapshot(
          startTime: "Fri Dec 25 03:12:01 2026",
          command: matching.command,
          environmentCommand: matching.environmentCommand,
          workingDirectory: matching.workingDirectory)))

    // Different working directory (e.g. dev server or another test run).
    #expect(
      !WebTestServer.Harness.matchesOwnership(
        record: record,
        snapshot: WebTestServer.Harness.ProcessSnapshot(
          startTime: matching.startTime,
          command: matching.command,
          environmentCommand: matching.environmentCommand,
          workingDirectory: "/Users/dev/gnorium-web")))

    // Missing or mismatched unique run ID.
    #expect(
      !WebTestServer.Harness.matchesOwnership(
        record: record,
        snapshot: WebTestServer.Harness.ProcessSnapshot(
          startTime: matching.startTime,
          command: matching.command,
          environmentCommand: "/Users/dev/gnorium-web/.bin/Server serve GNORIUM_WEB_TESTS_RUN_ID=550E8400-E29B-41D4-A716-446655440000X",
          workingDirectory: matching.workingDirectory)))
    #expect(
      !WebTestServer.Harness.matchesOwnership(
        record: record,
        snapshot: WebTestServer.Harness.ProcessSnapshot(
          startTime: matching.startTime,
          command: matching.command,
          environmentCommand: nil,
          workingDirectory: matching.workingDirectory)))

    // Marker JSON round-trip.
    let marker = WebTestServer.Harness.RunMarker(
      runID: record.runID, databaseName: "gnorium_webtests_99_cafe0001", databaseCreated: true,
      hostName: "workstation.local", clusterEndpoint: "localhost:5432",
      runDirectory: record.runDirectory, ownerPID: 99,
      ownerStartTime: "Fri Dec 25 03:11:40 2026", retained: false, server: record, quotes: nil)
    let encoded = try JSONEncoder().encode(marker)
    let decoded = try JSONDecoder().decode(WebTestServer.Harness.RunMarker.self, from: encoded)
    #expect(decoded == marker)
  }

  @Test
  func sweepStaleDropsOnlyVerifiedDeadOwnedDatabasesAndPreservesMarkersOnFailure() {
    let host = "dev-mac.local"
    let cluster = "localhost:5432"
    func runDir(_ db: String) -> String { "/tmp/gnorium-web-tests/\(db)" }
    func makeMarker(
      db: String, pid: Int32, created: Bool = true, hostName: String = host,
      clusterEndpoint: String = cluster, retained: Bool = false, ownerStart: String? = "Fri Dec 25 03:11:40 2026",
      server: WebTestServer.Harness.ProcessRecord? = nil
    ) -> WebTestServer.Harness.RunMarker {
      WebTestServer.Harness.RunMarker(
        runID: "RUN-\(db)", databaseName: db, databaseCreated: created,
        hostName: hostName, clusterEndpoint: clusterEndpoint,
        runDirectory: runDir(db), ownerPID: pid, ownerStartTime: ownerStart,
        retained: retained, server: server, quotes: nil)
    }

    // Strict generated DB name validation.
    #expect(WebTestServer.Harness.isValidGeneratedDatabaseName("gnorium_webtests_101_0a1b2c3d")?.ownerPID == 101)
    #expect(WebTestServer.Harness.isValidGeneratedDatabaseName("gnorium_webtests_custom") == nil)
    #expect(WebTestServer.Harness.isValidGeneratedDatabaseName("gnorium_webtests_101_short") == nil)
    #expect(WebTestServer.Harness.isValidGeneratedDatabaseName("gnorium_webtests_101_0A1B2C3D") == nil)
    #expect(WebTestServer.Harness.isValidGeneratedDatabaseName("gnorium_dev") == nil)

    let validDead = "gnorium_webtests_101_0a1b2c3d"
    let reusedPID = "gnorium_webtests_102_1a2b3c4d"
    let missingMarker = "gnorium_webtests_103_2a3b4c5d"
    let failedCreation = "gnorium_webtests_104_3a4b5c6d"
    let foreignHost = "gnorium_webtests_105_4a5b6c7d"
    let otherCluster = "gnorium_webtests_106_5a6b7c8d"
    let retainedByJSON = "gnorium_webtests_107_6a7b8c9d"
    let retainedByFile = "gnorium_webtests_108_7a8b9cad"
    let aliveOwner = "gnorium_webtests_109_8a9bacbd"
    let failedDrop = "gnorium_webtests_110_9abacbdc"
    let customName = "gnorium_webtests_manual_snapshot"

    let serverRecord = WebTestServer.Harness.ProcessRecord(
      pid: 9901, startTime: "Fri Dec 25 03:11:43 2026", runDirectory: runDir(validDead),
      runID: "RUN-\(validDead)", commandTokens: ["/.bin/Server", " serve"])

    let markers: [String: WebTestServer.Harness.RunMarker] = [
      validDead: makeMarker(db: validDead, pid: 101, server: serverRecord),
      reusedPID: makeMarker(db: reusedPID, pid: 102, ownerStart: "Fri Dec 25 01:00:00 2026"),
      failedCreation: makeMarker(db: failedCreation, pid: 104, created: false),
      foreignHost: makeMarker(db: foreignHost, pid: 105, hostName: "other-host.local"),
      otherCluster: makeMarker(db: otherCluster, pid: 106, clusterEndpoint: "127.0.0.1:5433"),
      retainedByJSON: makeMarker(db: retainedByJSON, pid: 107, retained: true),
      retainedByFile: makeMarker(db: retainedByFile, pid: 108),
      aliveOwner: makeMarker(db: aliveOwner, pid: 109, ownerStart: "Fri Dec 25 04:00:00 2026"),
      failedDrop: makeMarker(db: failedDrop, pid: 110),
    ]

    let alivePIDs: Set<Int32> = [102, 109]
    let liveStartTimes: [Int32: String] = [
      102: "Fri Dec 25 05:30:00 2026",  // Reused PID (different start time)
      109: "Fri Dec 25 04:00:00 2026",  // Same start time: genuinely alive
    ]

    var terminated: [Int32] = []
    var attemptedDrops: [String] = []
    var removedMarkers: [String] = []

    let result = WebTestServer.Harness.runSweepStale(
      databaseNames: [
        validDead, reusedPID, missingMarker, failedCreation, foreignHost,
        otherCluster, retainedByJSON, retainedByFile, aliveOwner, failedDrop, customName,
      ],
      canonicalRunDirectory: runDir,
      readMarker: { markers[$0] },
      hasKeepMarkerFile: { $0 == retainedByFile },
      currentHostName: host,
      currentClusterEndpoint: cluster,
      isOwnerAlive: { alivePIDs.contains($0) },
      currentOwnerStartTime: { liveStartTimes[$0] },
      terminateProcess: { terminated.append($0.pid) },
      dropDatabase: { name in
        attemptedDrops.append(name)
        return name != failedDrop
      },
      removeMarkers: { removedMarkers.append($0) })

    #expect(attemptedDrops == [validDead, reusedPID, failedDrop])
    #expect(result.dropped == [validDead, reusedPID])
    #expect(terminated == [9901])
    // Failed drop MUST preserve its ownership marker.
    #expect(removedMarkers == [validDead, reusedPID])
    #expect(result.kept.contains(failedDrop))
    for protected in [
      missingMarker, failedCreation, foreignHost, otherCluster,
      retainedByJSON, retainedByFile, aliveOwner, customName,
    ] {
      #expect(!attemptedDrops.contains(protected), "must never drop \(protected)")
      #expect(result.kept.contains(protected))
    }
  }

  @Test
  func testAdminUsesOneSharedContributionPredicateAcrossRemovalAndSweep() {
    let predicate = TestAdmin.hasContributionsSQL
    for expected in [
      "event_logs.user_id",
      "submissions.user_id",
      "prompt_vignettes.committed_by_user_id",
      "locutions.author_id",
      "locutions.instance_by",
      "vignette_palinodes.submitted_by_user_id",
      "bibliographic_palinodes.submitted_by_user_id",
      "lexicographic_palinodes.submitted_by_user_id",
    ] {
      #expect(predicate.contains(expected), "shared predicate missing \(expected): \(predicate)")
    }

    let sweep = TestAdmin.staleSweepSQL
    let stateQuery = TestAdmin.removalStateQuery("web_tests_sample")
    let directDelete = TestAdmin.deleteStatement("web_tests_sample")
    let clearMFA = TestAdmin.clearMFAForRemovalSQL("web_tests_sample")

    #expect(sweep.contains("AND NOT \(predicate)"))
    #expect(stateQuery.contains(predicate))
    #expect(directDelete.contains("AND NOT \(predicate)"))
    #expect(directDelete.contains("RETURNING 1"))
    #expect(clearMFA.contains("totp_enabled = FALSE"))
    #expect(clearMFA.contains("totp_secret = NULL"))
    #expect(clearMFA.contains("totp_enabled_at = NULL"))
    #expect(clearMFA.contains("totp_last_step = NULL"))
    #expect(clearMFA.contains("recovery_codes_hash = NULL"))
  }

  @Test
  func fixtureServerAccumulatesSplitHeadersAndCancelsSilentConnectionsOnStop() async throws {
    let server = try await FixtureServer(
      files: ["/split": .init(contentType: "text/plain", body: Data("ok-split".utf8))],
      idleTimeout: 30)
    defer { server.stop() }

    // 1. Send a valid HTTP request split across tiny 1–2 byte TCP chunks under one deadline.
    let splitResponse = try await Self.sendChunkedHTTP(
      port: server.port,
      chunks: ["G", "E", "T ", "/sp", "lit", " HTTP/1.1\r\n", "Host: 127.0.0.1\r\n", "\r", "\n"],
      deadline: ContinuousClock.now + .seconds(5))
    #expect(splitResponse.contains("HTTP/1.1 200 OK"), "response: \(splitResponse)")
    #expect(splitResponse.hasSuffix("ok-split"), "response: \(splitResponse)")

    // 2. Open a silent connection that sends nothing; stop() must cancel it AND
    //    the peer must observe real wire-level EOF or a terminal connection error.
    let silent = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
    let clientQueue = DispatchQueue(label: "web-tests.fixture-silent-client")
    defer { silent.cancel() }
    try await Self.waitForReady(silent, queue: clientQueue, deadline: ContinuousClock.now + .seconds(5))

    let activeDeadline = ContinuousClock.now + .seconds(2)
    while server.activeConnectionCount == 0 && ContinuousClock.now < activeDeadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(server.activeConnectionCount >= 1)

    server.stop()
    #expect(server.activeConnectionCount == 0)

    let closeOutcome = try await Self.waitForPeerCloseOrTerminalError(
      on: silent, queue: clientQueue, deadline: ContinuousClock.now + .seconds(3))
    #expect(closeOutcome.observedPeerTermination)
  }

  @Test
  func fixtureServerAbortsBackpressuredResponseAtDeadlineAndVerifiesPeerTermination() async throws {
    // 24 MB exceeds loopback TCP send+receive socket buffers, forcing backpressure
    // until the client drains or FixtureServer's response deadline cancels the socket.
    let payloadSize = 24 * 1024 * 1024
    let server = try await FixtureServer(
      files: ["/large": .init(contentType: "application/octet-stream", body: Data(repeating: 0x41, count: payloadSize))],
      idleTimeout: 5,
      responseTimeout: 0.35)
    defer { server.stop() }

    let client = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
    let queue = DispatchQueue(label: "web-tests.fixture-backpressure-client")
    defer { client.cancel() }

    let requestDeadline = ContinuousClock.now + .seconds(5)
    try await Self.waitForReady(client, queue: queue, deadline: requestDeadline)
    try await Self.send(
      Data("GET /large HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8),
      on: client, queue: queue, deadline: requestDeadline)

    // Deliberately do NOT read while FixtureServer's 350ms response deadline fires.
    let expireDeadline = ContinuousClock.now + .seconds(4)
    while server.activeConnectionCount > 0 && ContinuousClock.now < expireDeadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(server.activeConnectionCount == 0, "backpressured connection outlived response deadline")

    // Independently verify the peer observed wire-level termination (terminal error
    // or truncated EOF well short of the full 24 MB body).
    let outcome = try await Self.waitForPeerCloseOrTerminalError(
      on: client, queue: queue, deadline: ContinuousClock.now + .seconds(5))
    #expect(outcome.observedPeerTermination)
    #expect(outcome.bytesReceived < payloadSize, "expected aborted transfer, received \(outcome.bytesReceived) bytes")
  }

  @Test
  func nwConnectionHelpersEnforceMonotonicDeadlineAndTaskCancellation() async throws {
    // Start an accepting loopback peer that never writes and never closes.
    let serverQueue = DispatchQueue(label: "web-tests.silent-peer")
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    final class PeerConnections: @unchecked Sendable {
      private let lock = NSLock()
      private var list: [NWConnection] = []
      func add(_ c: NWConnection) { lock.withLock { list.append(c) } }
      func closeAll() {
        let copy = lock.withLock { () -> [NWConnection] in defer { list.removeAll() }; return list }
        for c in copy { c.forceCancel() }
      }
    }
    let peerConnections = PeerConnections()
    listener.newConnectionHandler = { conn in
      peerConnections.add(conn)
      conn.start(queue: serverQueue)
    }
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let once = ResumeOnce()
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
        case .failed(let error):
          if once.claim() { continuation.resume(throwing: error) }
        case .cancelled:
          if once.claim() { continuation.resume(throwing: CancellationError()) }
        default:
          break
        }
      }
      listener.start(queue: serverQueue)
    }
    defer {
      peerConnections.closeAll()
      listener.cancel()
    }

    // 1. Monotonic deadline terminates receive loop promptly against an unresponsive peer.
    let clientQueue = DispatchQueue(label: "web-tests.deadline-helper-client")
    let timedClient = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    defer { timedClient.cancel() }
    let deadlineStart = ContinuousClock.now
    let shortDeadline = deadlineStart + .milliseconds(300)
    try await Self.waitForReady(timedClient, queue: clientQueue, deadline: shortDeadline)
    var timedOut = false
    do {
      _ = try await Self.receiveUntilEOF(on: timedClient, queue: clientQueue, deadline: shortDeadline)
    } catch {
      timedOut = true
    }
    #expect(timedOut)
    #expect(ContinuousClock.now - deadlineStart < .seconds(2))

    // 2. Task cancellation cancels the underlying NWConnection immediately.
    let cancelledClient = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    defer { cancelledClient.cancel() }
    try await Self.waitForReady(cancelledClient, queue: clientQueue, deadline: ContinuousClock.now + .seconds(3))
    let cancelStart = ContinuousClock.now
    let receiveTask = Task {
      try await Self.receiveUntilEOF(
        on: cancelledClient, queue: clientQueue, deadline: ContinuousClock.now + .seconds(30))
    }
    try await Task.sleep(for: .milliseconds(80))
    receiveTask.cancel()
    var caughtCancellation = false
    do {
      _ = try await receiveTask.value
    } catch is CancellationError {
      caughtCancellation = true
    } catch {
      // Underlying NWConnection.cancel() can also surface POSIX ECANCELED.
      caughtCancellation = true
    }
    #expect(caughtCancellation)
    #expect(ContinuousClock.now - cancelStart < .seconds(2))
  }

  // MARK: - Deadline-Bounded & Cancellable NWConnection Helpers (F26, F27)

  private static func trickleByte(
    on connection: NWConnection,
    queue: DispatchQueue,
    isStopped: @escaping @Sendable () -> Bool
  ) {
    guard !isStopped() else {
      connection.forceCancel()
      return
    }
    connection.send(
      content: Data("x".utf8),
      completion: .contentProcessed { error in
        guard error == nil, !isStopped() else {
          connection.forceCancel()
          return
        }
        queue.asyncAfter(deadline: .now() + .milliseconds(40)) {
          Self.trickleByte(on: connection, queue: queue, isStopped: isStopped)
        }
      })
  }

  private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    func claim() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard !resumed else { return false }
      resumed = true
      return true
    }
  }

  /// Single-resume, cancellation-safe continuation + deadline gate eliminating
  /// any window between `onCancel` and `withCheckedThrowingContinuation` install.
  private final class OperationGate<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var pendingResult: Result<Value, any Error>?
    private var finished = false
    private var timer: DispatchWorkItem?

    func install(_ continuation: CheckedContinuation<Value, any Error>) {
      let immediate: Result<Value, any Error>? = lock.withLock {
        if let pending = pendingResult {
          pendingResult = nil
          return pending
        }
        self.continuation = continuation
        return nil
      }
      if let immediate {
        continuation.resume(with: immediate)
      }
    }

    @discardableResult
    func setTimer(_ work: DispatchWorkItem?) -> Bool {
      let (installed, oldTimer): (Bool, DispatchWorkItem?) = lock.withLock {
        if finished { return (false, nil) }
        let prev = timer
        timer = work
        return (true, prev)
      }
      oldTimer?.cancel()
      if !installed { work?.cancel() }
      return installed
    }

    func finish(_ result: Result<Value, any Error>) {
      let (cont, oldTimer): (CheckedContinuation<Value, any Error>?, DispatchWorkItem?) = lock.withLock {
        guard !finished else { return (nil, nil) }
        finished = true
        let prevTimer = timer
        timer = nil
        if let c = continuation {
          continuation = nil
          return (c, prevTimer)
        }
        pendingResult = result
        return (nil, prevTimer)
      }
      oldTimer?.cancel()
      cont?.resume(with: result)
    }
  }

  private struct PeerTerminationOutcome: Sendable {
    let observedPeerTermination: Bool
    let bytesReceived: Int
  }

  private static func dispatchRemaining(until deadline: ContinuousClock.Instant) -> DispatchTimeInterval? {
    let remaining = deadline - ContinuousClock.now
    guard remaining > .zero else { return nil }
    let (seconds, attoseconds) = remaining.components
    let millis = seconds.multipliedReportingOverflow(by: 1000)
    if millis.overflow { return .seconds(3600) }
    let extraMillis = attoseconds / 1_000_000_000_000_000
    let total = millis.partialValue.addingReportingOverflow(extraMillis)
    if total.overflow { return .seconds(3600) }
    return .milliseconds(Int(min(Int64(3_600_000), max(1, total.partialValue))))
  }

  private static func waitForReady(
    _ connection: NWConnection, queue: DispatchQueue, deadline: ContinuousClock.Instant
  ) async throws {
    try Task.checkCancellation()
    guard let remaining = dispatchRemaining(until: deadline) else {
      connection.forceCancel()
      throw WebTestError("NWConnection readiness deadline expired before connect.")
    }
    let gate = OperationGate<Void>()
    final class WaitingBox: @unchecked Sendable {
      private let lock = NSLock()
      private var text: String?
      func set(_ value: String) { lock.withLock { text = value } }
      var current: String? { lock.withLock { text } }
    }
    let waitingBox = WaitingBox()

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        gate.install(continuation)
        let timer = DispatchWorkItem {
          connection.stateUpdateHandler = nil
          connection.forceCancel()
          let waiting = waitingBox.current.map { " (stuck waiting: \($0))" } ?? ""
          gate.finish(.failure(WebTestError("NWConnection timed out before becoming ready\(waiting).")))
        }
        guard gate.setTimer(timer) else { return }
        queue.asyncAfter(deadline: .now() + remaining, execute: timer)
        connection.stateUpdateHandler = { state in
          switch state {
          case .ready:
            connection.stateUpdateHandler = nil
            gate.finish(.success(()))
          case .waiting(let error):
            waitingBox.set("\(error)")
          case .failed(let error):
            connection.stateUpdateHandler = nil
            gate.finish(.failure(error))
          case .cancelled:
            connection.stateUpdateHandler = nil
            gate.finish(.failure(CancellationError()))
          default:
            break
          }
        }
        connection.start(queue: queue)
      }
    } onCancel: {
      connection.stateUpdateHandler = nil
      connection.forceCancel()
      gate.finish(.failure(CancellationError()))
    }
  }

  private static func send(
    _ data: Data, on connection: NWConnection, queue: DispatchQueue, deadline: ContinuousClock.Instant
  ) async throws {
    try Task.checkCancellation()
    guard let remaining = dispatchRemaining(until: deadline) else {
      connection.forceCancel()
      throw WebTestError("NWConnection send deadline expired.")
    }
    let gate = OperationGate<Void>()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        gate.install(continuation)
        let timer = DispatchWorkItem {
          connection.forceCancel()
          gate.finish(.failure(WebTestError("NWConnection send timed out.")))
        }
        guard gate.setTimer(timer) else { return }
        queue.asyncAfter(deadline: .now() + remaining, execute: timer)
        connection.send(
          content: data,
          completion: .contentProcessed { error in
            if let error {
              gate.finish(.failure(error))
            } else {
              gate.finish(.success(()))
            }
          })
      }
    } onCancel: {
      connection.forceCancel()
      gate.finish(.failure(CancellationError()))
    }
  }

  private static func receiveChunk(
    on connection: NWConnection,
    maximumLength: Int = 65536,
    queue: DispatchQueue,
    deadline: ContinuousClock.Instant
  ) async throws -> (Data?, Bool) {
    try Task.checkCancellation()
    guard let remaining = dispatchRemaining(until: deadline) else {
      connection.forceCancel()
      throw WebTestError("NWConnection receive deadline expired.")
    }
    let gate = OperationGate<(Data?, Bool)>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data?, Bool), any Error>) in
        gate.install(continuation)
        let timer = DispatchWorkItem {
          connection.forceCancel()
          gate.finish(.failure(WebTestError("NWConnection receive timed out waiting for peer.")))
        }
        guard gate.setTimer(timer) else { return }
        queue.asyncAfter(deadline: .now() + remaining, execute: timer)
        connection.receive(minimumIncompleteLength: 1, maximumLength: maximumLength) { data, _, isComplete, error in
          if let error {
            gate.finish(.failure(error))
          } else {
            gate.finish(.success((data, isComplete)))
          }
        }
      }
    } onCancel: {
      connection.forceCancel()
      gate.finish(.failure(CancellationError()))
    }
  }

  private static func receiveUntilEOF(
    on connection: NWConnection, queue: DispatchQueue, deadline: ContinuousClock.Instant
  ) async throws -> Data {
    var received = Data()
    while true {
      let (chunk, isComplete) = try await receiveChunk(
        on: connection, queue: queue, deadline: deadline)
      if let chunk { received.append(chunk) }
      if isComplete { return received }
    }
  }

  /// Independently drains any buffered bytes until the peer delivers EOF or a
  /// terminal transport error (e.g. `ECONNRESET`), throwing if `deadline` expires.
  private static func waitForPeerCloseOrTerminalError(
    on connection: NWConnection, queue: DispatchQueue, deadline: ContinuousClock.Instant
  ) async throws -> PeerTerminationOutcome {
    var totalBytes = 0
    while true {
      do {
        let (chunk, isComplete) = try await receiveChunk(
          on: connection, queue: queue, deadline: deadline)
        if let chunk { totalBytes += chunk.count }
        if isComplete {
          return PeerTerminationOutcome(observedPeerTermination: true, bytesReceived: totalBytes)
        }
      } catch let error as WebTestError {
        // Our own local receive deadline expired — peer did NOT close.
        throw error
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // Terminal transport error (e.g., ECONNRESET / broken pipe) proves peer closure.
        return PeerTerminationOutcome(observedPeerTermination: true, bytesReceived: totalBytes)
      }
    }
  }

  private static func sendChunkedHTTP(
    port: UInt16, chunks: [String], deadline: ContinuousClock.Instant
  ) async throws -> String {
    let connection = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    let queue = DispatchQueue(label: "web-tests.fixture-split-client")
    defer { connection.cancel() }

    try await waitForReady(connection, queue: queue, deadline: deadline)

    for chunk in chunks {
      try await send(Data(chunk.utf8), on: connection, queue: queue, deadline: deadline)
      try await Task.sleep(for: .milliseconds(10))
    }

    let received = try await receiveUntilEOF(on: connection, queue: queue, deadline: deadline)
    return String(decoding: received, as: UTF8.self)
  }

  @Test
  func replacingDatabasePreservesAuthorityStripsDbnameAndValidatesEffectiveName() throws {
    let targetDB = "gnorium_webtests_42_abcd1234"

    let pathless = try WebTestServer.Harness.replacingDatabase(of: "postgresql://localhost:5432", with: targetDB)
    #expect(pathless == "postgresql://localhost:5432/\(targetDB)")
    #expect(WebTestServer.databaseName(of: pathless) == targetDB)

    let withQueryOverride = try WebTestServer.Harness.replacingDatabase(
      of: "postgresql://postgres:secret@127.0.0.1:5433/postgres?dbname=postgres&sslmode=disable",
      with: targetDB)
    #expect(withQueryOverride == "postgresql://postgres:secret@127.0.0.1:5433/\(targetDB)?sslmode=disable")
    #expect(!withQueryOverride.contains("dbname="))
    #expect(WebTestServer.databaseName(of: withQueryOverride) == targetDB)

    let unixSocket = try WebTestServer.Harness.replacingDatabase(
      of: "postgresql:///postgres?host=/tmp/pg-isolated&port=55432&dbname=postgres",
      with: targetDB)
    #expect(unixSocket.contains("/\(targetDB)"))
    #expect(unixSocket.contains("host=/tmp/pg-isolated"))
    #expect(!unixSocket.contains("dbname="))
    #expect(WebTestServer.databaseName(of: unixSocket) == targetDB)

    let ipv6 = try WebTestServer.Harness.replacingDatabase(of: "postgresql://[::1]:5432", with: targetDB)
    #expect(ipv6 == "postgresql://[::1]:5432/\(targetDB)")
    #expect(WebTestServer.databaseName(of: ipv6) == targetDB)

    for badURL in ["", "http://localhost:5432/postgres", "not a url"] {
      do {
        _ = try WebTestServer.Harness.replacingDatabase(of: badURL, with: targetDB)
        Issue.record("Expected invalid URL '\(badURL)' to throw")
      } catch is WebTestError {}
    }
    for badDB in ["", "a/b", "db?x=1", "db#frag"] {
      do {
        _ = try WebTestServer.Harness.replacingDatabase(of: "postgresql://localhost:5432/postgres", with: badDB)
        Issue.record("Expected invalid database name '\(badDB)' to throw")
      } catch is WebTestError {}
    }
  }

  @Test
  func lifecycleCoordinatorSerializesInFlightChildLaunchesWithShutdown() throws {
    // 1. Shutdown arriving mid-launch waits for child registration and includes that child in teardown.
    let coordinator = WebTestServer.Harness.LifecycleCoordinator()
    let enteredLaunch = DispatchSemaphore(value: 0)
    let allowLaunchFinish = DispatchSemaphore(value: 0)
    let shutdownEntered = DispatchSemaphore(value: 0)
    let shutdownDone = DispatchSemaphore(value: 0)
    let launcherDone = DispatchSemaphore(value: 0)

    final class StateBox: @unchecked Sendable {
      private let lock = NSLock()
      private var aborted = false
      private var launchedID: ObjectIdentifier? = nil
      private var tornDownIDs: [ObjectIdentifier] = []
      func markAborted(_ value: Bool) { lock.withLock { aborted = value } }
      func setLaunchedID(_ id: ObjectIdentifier) { lock.withLock { launchedID = id } }
      func setProcessIDs(_ ids: [ObjectIdentifier]) { lock.withLock { tornDownIDs = ids } }
      var wasAborted: Bool { lock.withLock { aborted } }
      var childID: ObjectIdentifier? { lock.withLock { launchedID } }
      var processIDs: [ObjectIdentifier] { lock.withLock { tornDownIDs } }
    }
    let box = StateBox()

    DispatchQueue.global().async {
      if let outcome = try? coordinator.launchAndRegisterChild(role: .server, launch: {
        let child = Process()
        box.setLaunchedID(ObjectIdentifier(child))
        enteredLaunch.signal()
        allowLaunchFinish.wait()
        return child
      }), case .abortedByShutdown = outcome {
        box.markAborted(true)
      }
      launcherDone.signal()
    }

    #expect(enteredLaunch.wait(timeout: .now() + .seconds(2)) == .success)

    DispatchQueue.global().async {
      shutdownEntered.signal()
      coordinator.runShutdown { processes, _, _, _ in
        box.setProcessIDs(processes.map(ObjectIdentifier.init))
      }
      shutdownDone.signal()
    }

    #expect(shutdownEntered.wait(timeout: .now() + .seconds(2)) == .success)
    // Shutdown MUST block while child launch reservation is in flight.
    #expect(shutdownDone.wait(timeout: .now() + .milliseconds(80)) == .timedOut)

    allowLaunchFinish.signal()
    #expect(launcherDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(shutdownDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(box.wasAborted)
    let launchedID = try #require(box.childID)
    #expect(box.processIDs.contains(launchedID))

    // 2. Launches requested after shutdown are refused without invoking the launch closure.
    var invokedAfterShutdown = false
    let postOutcome = try coordinator.launchAndRegisterChild(role: .auxiliary, launch: {
      invokedAfterShutdown = true
      return Process()
    })
    #expect(!invokedAfterShutdown)
    if case .abortedByShutdown = postOutcome {} else {
      Issue.record("Expected launch after shutdown to return .abortedByShutdown")
    }

    // 3. Throwing launch releases reservation so waiting shutdown completes with empty processes.
    let failCoord = WebTestServer.Harness.LifecycleCoordinator()
    let failEntered = DispatchSemaphore(value: 0)
    let failAllowThrow = DispatchSemaphore(value: 0)
    let failShutdownDone = DispatchSemaphore(value: 0)
    let failLauncherDone = DispatchSemaphore(value: 0)
    let failBox = StateBox()

    DispatchQueue.global().async {
      _ = try? failCoord.launchAndRegisterChild(role: .quotes, launch: {
        failEntered.signal()
        failAllowThrow.wait()
        throw WebTestError("spawn failed")
      })
      failLauncherDone.signal()
    }
    #expect(failEntered.wait(timeout: .now() + .seconds(2)) == .success)
    DispatchQueue.global().async {
      failCoord.runShutdown { processes, _, _, _ in failBox.setProcessIDs(processes.map(ObjectIdentifier.init)) }
      failShutdownDone.signal()
    }
    #expect(failShutdownDone.wait(timeout: .now() + .milliseconds(80)) == .timedOut)
    failAllowThrow.signal()
    #expect(failLauncherDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(failShutdownDone.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(failBox.processIDs.isEmpty)
  }

  @Test
  func freePortThrowsOnExhaustionAndRoutesThroughPortRetry() throws {
    var attempts = 0
    do {
      _ = try WebTestServer.Harness.freePort(attempts: 5, allocate: {
        attempts += 1
        return attempts.isMultiple(of: 2) ? 8080 : nil
      })
      Issue.record("Expected freePort to throw after 5 invalid/failed attempts")
    } catch is WebTestError {}
    #expect(attempts == 5)

    let outcome = WebTestServer.Harness.runWithPortRetry(maxAttempts: 5) { _ -> WebTestServer.Harness.PortLaunchAttempt<UInt16> in
      do {
        return .ready(try WebTestServer.Harness.freePort(attempts: 2, allocate: { nil }))
      } catch {
        return .fatal("\(error)")
      }
    }
    if case .failed(let detail) = outcome {
      #expect(detail.contains("ephemeral loopback port"))
    } else {
      Issue.record("Expected port exhaustion to route through PortLaunchOutcome.failed")
    }
  }

  @Test
  func testAdminFinalizationScopedCleanupAndScratchCleanupPreserveAllFailures() async throws {
    let baseURL = try #require(URL(string: "http://127.0.0.1:54321"))

    // 1. Missing auth_token cookie after HTTP 201 triggers account cleanup.
    var cleanedMissingCookie = false
    do {
      _ = try await TestAdmin.finalizeCommittedRegistration(
        username: "web_tests_cookie",
        email: "web_tests_cookie@gnorium.test",
        password: "secret",
        baseURL: baseURL,
        admin: true,
        authToken: nil,
        responseBodySnippet: "{}",
        promoteAdmin: { Issue.record("promoteAdmin should not run without cookie") },
        cleanup: { cleanedMissingCookie = true })
      Issue.record("Expected missing auth_token cookie to throw")
    } catch let error as WebTestError {
      #expect(error.message.contains("auth_token"))
    }
    #expect(cleanedMissingCookie)

    // 2. Role SQL failure after HTTP 201 triggers account cleanup and merges cleanup errors.
    var cleanedRoleFailure = false
    do {
      _ = try await TestAdmin.finalizeCommittedRegistration(
        username: "web_tests_role",
        email: "web_tests_role@gnorium.test",
        password: "secret",
        baseURL: baseURL,
        admin: true,
        authToken: "tok-1",
        responseBodySnippet: "{}",
        promoteAdmin: { throw WebTestError("role UPDATE failed") },
        cleanup: {
          cleanedRoleFailure = true
          throw WebTestError("cleanup failed too")
        })
      Issue.record("Expected role UPDATE failure to throw")
    } catch let error as WebTestError {
      #expect(error.message.contains("role UPDATE failed"))
      #expect(error.message.contains("cleanup failed too"))
    }
    #expect(cleanedRoleFailure)

    // 3. Nested withAsyncCleanup runs outer cleanup when inner setup or inner cleanup throws.
    var events: [String] = []
    do {
      try await withAsyncCleanup("outer", cleanup: { events.append("clean:\($0)") }) { _ in
        events.append("setup:inner")
        throw WebTestError("second account creation failed")
      }
      Issue.record("Expected nested setup error to throw")
    } catch let error as WebTestError {
      #expect(error.message.contains("second account creation failed"))
    }
    #expect(events == ["setup:inner", "clean:outer"])

    events.removeAll()
    do {
      try await withAsyncCleanup("outer", cleanup: { events.append("clean:\($0)") }) { _ in
        try await withAsyncCleanup(
          "inner",
          cleanup: {
            events.append("clean:\($0)")
            throw WebTestError("inner removal failed")
          }
        ) { _ in
          events.append("body")
        }
      }
      Issue.record("Expected inner removal failure to throw")
    } catch let error as WebTestError {
      #expect(error.message.contains("inner removal failed"))
    }
    #expect(events == ["body", "clean:inner", "clean:outer"])

    // 4. ScratchCleanup continues independent steps after an earlier failure and combines errors.
    var ranSteps: [String] = []
    do {
      try ScratchCleanup.run { cleanup in
        cleanup.step("step-1") {
          ranSteps.append("step-1")
          throw WebTestError("FK violation on step 1")
        }
        cleanup.step("step-2") {
          ranSteps.append("step-2")
        }
        cleanup.step("step-3") {
          ranSteps.append("step-3")
          throw WebTestError("DB timeout on step 3")
        }
      }
      Issue.record("Expected ScratchCleanup.run to throw combined failures")
    } catch let error as WebTestError {
      #expect(error.message.contains("FK violation on step 1"))
      #expect(error.message.contains("DB timeout on step 3"))
    }
    #expect(ranSteps == ["step-1", "step-2", "step-3"])
  }
}
