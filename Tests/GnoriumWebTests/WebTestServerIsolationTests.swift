import Foundation
import Network
import Testing

/// Pure configuration, isolation, PID-ownership, stale-sweep, account-cleanup,
/// and FixtureServer lifecycle invariant tests. Never accesses
/// `WebTestServer.target` or launches a server/database.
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
    ]

    let effective = WebTestServer.Harness.serveEnvironment(
      base: base, overrides: overrides, database: database, port: port,
      runDirectory: runDir, runID: runID, quotes: nil)

    // Permitted non-isolation override survives.
    #expect(effective["COMPUTORIUM_DISPATCHER_ENABLED"] == "true")

    // Isolation-sensitive settings are pinned last.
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
    #expect(effective["AVATARS_BUCKET"] == nil)
    #expect(effective["AVATARS_DIRECTORY"] == runDir.appendingPathComponent("avatars").path)
    #expect(effective["SENT_IMAGES_BUCKET"] == nil)
    #expect(effective["SENT_IMAGES_DIRECTORY"] == runDir.appendingPathComponent("sent-images").path)
    #expect(effective["DEEPSEEK_API_KEY"] == nil)
    #expect(effective["RAZORPAY_SPONSORSHIP_ENABLED"] == "false")
    #expect(effective[WebTestServer.Harness.runIDEnvironmentKey] == runID)
    #expect(effective[WebTestServer.Harness.releaseIDEnvironmentKey] == "web-tests-\(runID)")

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
  func portLaunchRetryRecoversFromTransientEarlyExitAndStopsOnTimeoutOrExhaustion() {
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

    // 1. Send a valid HTTP request split across tiny 1–2 byte TCP chunks.
    let splitResponse = try await Self.sendChunkedHTTP(
      port: server.port,
      chunks: ["G", "E", "T ", "/sp", "lit", " HTTP/1.1\r\n", "Host: 127.0.0.1\r\n", "\r", "\n"])
    #expect(splitResponse.contains("HTTP/1.1 200 OK"), "response: \(splitResponse)")
    #expect(splitResponse.hasSuffix("ok-split"), "response: \(splitResponse)")

    // 2. Open a silent connection that sends nothing; stop() must cancel it.
    let silent = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: server.port)!, using: .tcp)
    let clientQueue = DispatchQueue(label: "web-tests.fixture-silent-client")
    try await Self.waitForReady(silent, queue: clientQueue)
    defer { silent.cancel() }

    for _ in 0..<40 where server.activeConnectionCount == 0 {
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(server.activeConnectionCount >= 1)

    server.stop()
    #expect(server.activeConnectionCount == 0)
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

  private static func waitForReady(_ connection: NWConnection, queue: DispatchQueue) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      let once = ResumeOnce()
      connection.stateUpdateHandler = { state in
        switch state {
        case .ready:
          if once.claim() { continuation.resume() }
        case .failed(let error):
          if once.claim() { continuation.resume(throwing: error) }
        case .cancelled:
          if once.claim() { continuation.resume(throwing: CancellationError()) }
        default:
          break
        }
      }
      connection.start(queue: queue)
    }
  }

  private static func sendChunkedHTTP(port: UInt16, chunks: [String]) async throws -> String {
    let connection = NWConnection(
      host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    let queue = DispatchQueue(label: "web-tests.fixture-split-client")
    defer { connection.cancel() }

    try await waitForReady(connection, queue: queue)

    for chunk in chunks {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        connection.send(
          content: Data(chunk.utf8),
          completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
          })
      }
      try await Task.sleep(for: .milliseconds(10))
    }

    var received = Data()
    while true {
      let (chunk, isComplete) = try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<(Data?, Bool), any Error>) in
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume(returning: (data, complete))
          }
        }
      }
      if let chunk { received.append(chunk) }
      if isComplete { break }
    }
    return String(decoding: received, as: UTF8.self)
  }
}
