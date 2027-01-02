import CryptoKit
import Darwin
import Foundation
import WebTests

/// The Gnorium server the web tests run against: one made for this run, never
/// the dev server (user, 2026-11-08: "dont clutter web test shit in dev bro
/// maintain dev hygiene"). The tests register accounts, submit, commit and
/// permit, so whatever server they reach is written to; it must never be the
/// dev server on :8080 or its database, gnorium_dev.
///
/// On first use (the `gnorium` configuration, `TestAdmin`) the run gets:
///
/// - **its own database**, `gnorium_webtests_<pid>_<hex>` on the local
///   PostgreSQL, made by the cluster's superuser (`GNORIUM_WEB_TESTS_ADMIN_URL`,
///   default the OS user over localhost) with the `vector` extension that only a
///   superuser may create, owned by `gnorium`, migrated by the server's own
///   `migrate --yes` as `gnorium` and granted to `gnorium_app`
///   (`grant-app-role`), exactly as `make dev-local-migrate` builds dev's;
/// - **its own server**: gnorium-web's built `.bin/Server` (`make server`),
///   serving that database as `gnorium_app` on a free port of 127.0.0.1, with
///   gnorium-web's `.env.dev`, `.env.dev.secrets` and `.env.worker-controls`
///   as `make serve` loads them, but nothing that reaches what the dev server
///   shares: no Computorium dispatch or worker-control sync to the Python
///   services, no re-derivation sweep, no Elsewhere checks, no Wayback saves,
///   no provider keys (no paid model call can start), and its avatars in this
///   run's own folder;
/// - **its own quotes index** when gnorium-python's virtual environment is
///   present. Only this run's index may receive fixtures or Permit writes.
///
/// They go when the test process ends (exit, Ctrl-C, SIGTERM): the servers
/// stopped, the database dropped. A run killed harder leaves them; the next
/// run sweeps every `gnorium_webtests_` database whose process is gone, and
/// the server it recorded.
///
/// - `WEB_TESTS_SERVER_<NAME>=value` sets `<NAME>` for the run's server (e.g.
///   `WEB_TESTS_SERVER_COMPUTORIUM_DISPATCHER_ENABLED=true`).
/// - `GNORIUM_WEB_TESTS_KEEP=1` keeps the database (its name is printed).
/// - `GNORIUM_BASE_URL` with `GNORIUM_DATABASE_URL` runs against a server
///   someone else started instead (its database's owner URL, for the tests'
///   own SQL). Either alone is refused, as is any that names gnorium_dev or
///   the dev server's port 8080: the run stops before a test starts.
enum WebTestServer {
  /// Where the tests point, and the database they seed and read as its owner.
  struct Target: Sendable {
    let baseURL: URL
    let databaseURL: String
    let publicDirectory: URL
    let mailSinkDirectory: URL?
    let quotes: Quotes?
    /// `true` only when `Harness.start()` created and owns this ephemeral DB.
    let isManagedEphemeral: Bool
  }

  struct Quotes: Sendable {
    fileprivate let url: URL
    fileprivate let token: String

    func index(_ version: [String: Any]) async throws {
      var request = URLRequest(url: url.appendingPathComponent("index"))
      request.httpMethod = "POST"
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: version)
      request.timeoutInterval = 10
      let (body, response) = try await URLSession.shared.data(for: request)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw WebTestError("Could not index the test version: \(String(decoding: body.prefix(500), as: UTF8.self))")
      }
    }
  }

  static var baseURL: URL { target.baseURL }
  static var databaseURL: String { target.databaseURL }
  /// Whether the active target is a harness-created ephemeral database (never an external target).
  static var isManagedEphemeralTarget: Bool { target.isManagedEphemeral }
  /// The run's isolated `Public/` directory served by the run's server (never
  /// live `gnorium-web/Public` when the harness starts its own server).
  static var publicDirectory: URL { target.publicDirectory }
  /// The run's isolated non-production test mail sink directory
  /// (`GNORIUM_TEST_MAIL_SINK_DIR`, Contract C2).
  static var mailSinkDirectory: URL? { target.mailSinkDirectory }
  /// Reader for the run's isolated non-production test mail sink.
  static var mailSink: TestMailSink? { target.mailSinkDirectory.map(TestMailSink.init(directory:)) }

  /// Runs `body` against a short-lived isolated server process sharing this
  /// run's ephemeral database and run directory, configured with an explicit
  /// identity-provider fixture (for example `.googleAndApple`, `F31`).
  static func withAdditionalServer<T>(
    identityProviders: Harness.IdentityProvidersFixture,
    _ body: (URL) async throws -> T
  ) async throws -> T {
    try await Harness.withAdditionalServer(identityProviders: identityProviders, body)
  }

  /// Resolved once, on first use: every test of the run shares it.
  static let target: Target = resolve()

  /// The database the dev server serves; never this run's.
  static let devDatabase = "gnorium_dev"

  private static func resolve() -> Target {
    let environment = ProcessInfo.processInfo.environment
    let base = environment["GNORIUM_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 }
    let database = environment["GNORIUM_DATABASE_URL"].flatMap { $0.isEmpty ? nil : $0 }
    switch (base, database) {
    case (let base?, let database?):
      guard let url = URL(string: base) else { refuse("GNORIUM_BASE_URL is not a URL: \(base)") }
      let allowExternal = environment["GNORIUM_WEB_TESTS_ALLOW_EXTERNAL_TARGET"] == "1"
      refuseDev(baseURL: url, databaseURL: database, allowExternal: allowExternal)
      verifyExternalTarget(baseURL: url, databaseURL: database)
      let mailSink = environment[TestMailSink.environmentKey]
        .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
      return Target(
        baseURL: url, databaseURL: database,
        publicDirectory: Harness.webDirectory.appendingPathComponent("Public"),
        mailSinkDirectory: mailSink, quotes: nil,
        isManagedEphemeral: false)
    case (_?, nil):
      refuse(
        "GNORIUM_BASE_URL is set without GNORIUM_DATABASE_URL: the tests seed and read the database their server "
          + "serves, and must be told which, to be sure it is not gnorium_dev. Unset both to let the run make its own.")
    case (nil, _?):
      refuse("GNORIUM_DATABASE_URL is set without GNORIUM_BASE_URL. Unset both to let the run make its own.")
    case (nil, nil):
      return Harness.start()
    }
  }

  /// Stops the run before any test reaches the dev server or an unverified external target.
  static func refuseDev(baseURL: URL, databaseURL: String, allowExternal: Bool = false) {
    if let reason = externalTargetRejectionReason(
      baseURL: baseURL, databaseURL: databaseURL, allowExternal: allowExternal)
    {
      refuse(reason)
    }
  }

  /// Why an external target (`GNORIUM_BASE_URL` / `GNORIUM_DATABASE_URL`) is
  /// refused, or nil when it is explicitly verified and safe to target.
  static func externalTargetRejectionReason(
    baseURL: URL, databaseURL: String, allowExternal: Bool = false
  ) -> String? {
    if !allowExternal {
      return "External targets (GNORIUM_BASE_URL + GNORIUM_DATABASE_URL) are disabled unless "
        + "GNORIUM_WEB_TESTS_ALLOW_EXTERNAL_TARGET=1 is explicitly set for a disposable test target."
    }
    let database = databaseName(of: databaseURL)
    if database.isEmpty {
      return "GNORIUM_DATABASE_URL does not name a database. Web tests require an explicit disposable database."
    }
    if database.lowercased() == devDatabase {
      return "GNORIUM_DATABASE_URL names gnorium_dev, the dev database. Web tests never write it."
    }
    if !database.hasPrefix("gnorium_webtests_") {
      return "GNORIUM_DATABASE_URL names '\(database)', which does not carry the disposable gnorium_webtests_ prefix."
    }
    if let clusterError = Harness.clusterValidationError(for: databaseURL) {
      return "GNORIUM_DATABASE_URL rejected: \(clusterError)"
    }
    guard let scheme = baseURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      return "GNORIUM_BASE_URL must use http or https."
    }
    guard let host = baseURL.host, Harness.isLoopbackHost(host) else {
      return "GNORIUM_BASE_URL must target a loopback host (localhost, 127.0.0.1, or ::1)."
    }
    guard let port = baseURL.port, port != 0 else {
      return "GNORIUM_BASE_URL must specify an explicit non-default port."
    }
    if port == 8080 {
      return "GNORIUM_BASE_URL uses the dev server port (8080), which serves gnorium_dev. Web tests never write it."
    }
    return nil
  }

  /// Verifies the live external database matches the expected disposable name
  /// before any test runs against it.
  private static func verifyExternalTarget(baseURL: URL, databaseURL: String) {
    let expected = databaseName(of: databaseURL)
    do {
      let actual = try Harness.psql(databaseURL, "SELECT current_database();")
      guard actual == expected, actual.hasPrefix("gnorium_webtests_"), actual.lowercased() != devDatabase else {
        refuse("external database reported '\(actual)', expected disposable database '\(expected)'.")
      }
    } catch {
      refuse("could not verify external target database \(Harness.sanitizedURL(databaseURL)): \(error)")
    }
  }

  /// A connection URL or libpq conninfo string's database name ("" for none).
  static func databaseName(of url: String) -> String {
    let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    if let components = URLComponents(string: trimmed), components.scheme != nil {
      if let dbname = components.queryItems?.first(where: { $0.name == "dbname" })?.value, !dbname.isEmpty {
        return dbname
      }
      let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      if !path.isEmpty {
        return path.split(separator: "/").last.map(String.init) ?? ""
      }
      return ""
    }
    // libpq keyword/value conninfo (e.g. `host=localhost dbname=gnorium_dev`).
    if let conninfoDB = conninfoDatabaseName(in: trimmed) {
      return conninfoDB
    }
    let withoutFragment = trimmed.split(separator: "#", maxSplits: 1).first.map(String.init) ?? trimmed
    let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutFragment
    let stripped = withoutQuery.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let slash = stripped.lastIndex(of: "/") else { return "" }
    let raw = String(stripped[stripped.index(after: slash)...])
    return raw.removingPercentEncoding ?? raw
  }

  private static func conninfoDatabaseName(in conninfo: String) -> String? {
    let prefix = "dbname="
    var index = conninfo.startIndex
    while index < conninfo.endIndex {
      while index < conninfo.endIndex, conninfo[index].isWhitespace {
        index = conninfo.index(after: index)
      }
      let remaining = conninfo[index...]
      if remaining.hasPrefix(prefix) {
        var valueStart = conninfo.index(index, offsetBy: prefix.count)
        guard valueStart < conninfo.endIndex else { return "" }
        if conninfo[valueStart] == "'" {
          valueStart = conninfo.index(after: valueStart)
          var out = ""
          var cursor = valueStart
          while cursor < conninfo.endIndex {
            let ch = conninfo[cursor]
            if ch == "\\", conninfo.index(after: cursor) < conninfo.endIndex {
              cursor = conninfo.index(after: cursor)
              out.append(conninfo[cursor])
            } else if ch == "'" {
              return out
            } else {
              out.append(ch)
            }
            cursor = conninfo.index(after: cursor)
          }
          return out
        }
        let end = conninfo[valueStart...].firstIndex(where: \.isWhitespace) ?? conninfo.endIndex
        return String(conninfo[valueStart..<end])
      }
      // Advance past the current key=value token (handling single quotes).
      var inQuotes = false
      while index < conninfo.endIndex {
        let ch = conninfo[index]
        if ch == "\\" && inQuotes {
          index = conninfo.index(after: index)
          if index < conninfo.endIndex { index = conninfo.index(after: index) }
          continue
        }
        if ch == "'" { inQuotes.toggle() }
        if !inQuotes && ch.isWhitespace { break }
        index = conninfo.index(after: index)
      }
    }
    return nil
  }

  static func refuse(_ message: String) -> Never {
    FileHandle.standardError.write(Data("web-tests: \(message)\n".utf8))
    fatalError("web-tests refused to start: \(message)")
  }

  /// This run's own database and server.
  enum Harness {
    /// The package's root (web-tests), and Gnorium's packages beside it.
    static let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var webDirectory: URL {
      ProcessInfo.processInfo.environment["GNORIUM_WEB_DIR"].map { URL(fileURLWithPath: $0) }
        ?? root.deletingLastPathComponent().appendingPathComponent("gnorium-web")
    }
    /// The run's files: its server's log, its avatars, the record a later
    /// run sweeps by.
    static let stateDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("gnorium-web-tests")

    /// Verified local PostgreSQL cluster endpoint from which admin, owner, and
    /// application connections are ALL derived so DDL, migrations, and serving
    /// can never split across clusters or target an external host.
    struct ClusterConfig: Equatable, Sendable {
      let scheme: String
      let host: String
      let port: Int?
      let socketDirectory: String?
      let queryItems: [URLQueryItem]
      let endpointFingerprint: String

      static func parse(_ urlString: String) -> Result<ClusterConfig, WebTestError> {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
          return .failure(WebTestError("Database cluster URL is empty."))
        }
        guard let components = URLComponents(string: trimmed),
          let rawScheme = components.scheme?.lowercased(),
          rawScheme == "postgresql" || rawScheme == "postgres"
        else {
          return .failure(WebTestError("Database cluster URL must use the postgresql:// or postgres:// URI scheme."))
        }
        let hostParam = components.queryItems?.first(where: { $0.name == "host" })?.value
        let uriHost = components.host ?? ""
        var socketDirectory: String? = nil
        if let hostParam, !hostParam.isEmpty {
          if hostParam.hasPrefix("/") {
            socketDirectory = hostParam
          } else if !isLoopbackHost(hostParam) {
            return .failure(WebTestError("Refusing non-local PostgreSQL host parameter '\(hostParam)'."))
          }
          if !uriHost.isEmpty && !isLoopbackHost(uriHost) {
            return .failure(WebTestError("Refusing non-local PostgreSQL host '\(uriHost)'."))
          }
        } else {
          guard !uriHost.isEmpty, isLoopbackHost(uriHost) else {
            return .failure(WebTestError("Refusing non-local PostgreSQL cluster host '\(uriHost.isEmpty ? "<empty>" : uriHost)'."))
          }
        }
        let effectivePort = components.port
          ?? components.queryItems?.first(where: { $0.name == "port" })?.value.flatMap(Int.init)
          ?? 5432
        let keptQuery = (components.queryItems ?? []).filter { $0.name != "dbname" }
        let fingerprint: String
        if let socketDirectory {
          fingerprint = "unix:\(socketDirectory):\(effectivePort)"
        } else {
          let resolvedHost = (hostParam?.isEmpty == false ? hostParam! : uriHost).lowercased()
          fingerprint = "\(resolvedHost):\(effectivePort)"
        }
        return .success(
          ClusterConfig(
            scheme: rawScheme,
            host: uriHost,
            port: components.port,
            socketDirectory: socketDirectory,
            queryItems: keptQuery,
            endpointFingerprint: fingerprint))
      }

      func connectionURL(user: String, password: String?, database: String) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.user = user
        components.password = password
        if !host.isEmpty { components.host = host }
        components.port = port
        components.path = "/\(database)"
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        return components.string ?? "\(scheme)://\(user)@localhost:5432/\(database)"
      }
    }

    enum AppRolePasswordAction: Equatable, Sendable {
      /// `gnorium_app` does not exist yet on this cluster: grant-app-role may
      /// create it with the configured password.
      case setPasswordForNewRole
      /// `gnorium_app` already exists and can log in: grant DB privileges
      /// WITHOUT passing `APP_ROLE_PASSWORD` so shared cluster credentials are
      /// never overwritten.
      case preserveExistingRolePassword
      /// `gnorium_app` already exists with `NOLOGIN`: refuse rather than
      /// mutating a pre-existing shared role's login attribute.
      case refuseDisabledExistingRole
    }

    static func appRolePasswordAction(roleExists: Bool, roleCanLogin: Bool) -> AppRolePasswordAction {
      if !roleExists { return .setPasswordForNewRole }
      if !roleCanLogin { return .refuseDisabledExistingRole }
      return .preserveExistingRolePassword
    }

    static func isLoopbackHost(_ host: String) -> Bool {
      let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
      return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
    }

    static func clusterValidationError(for urlString: String) -> String? {
      switch ClusterConfig.parse(urlString) {
      case .success: return nil
      case .failure(let error): return error.message
      }
    }

    static func sanitizedURL(_ urlString: String) -> String {
      guard var components = URLComponents(string: urlString) else { return "<invalid-url>" }
      if components.password != nil { components.password = "[redacted]" }
      return components.string ?? "<invalid-url>"
    }

    static let adminURL =
      ProcessInfo.processInfo.environment["GNORIUM_WEB_TESTS_ADMIN_URL"].flatMap { $0.isEmpty ? nil : $0 }
      ?? "postgresql://localhost:5432/postgres"
    private static let ownerRolePassword =
      ProcessInfo.processInfo.environment["GNORIUM_WEB_TESTS_OWNER_PASSWORD"].flatMap { $0.isEmpty ? nil : $0 }
      ?? "password"
    private static let appRolePassword =
      ProcessInfo.processInfo.environment["GNORIUM_WEB_TESTS_APP_PASSWORD"].flatMap { $0.isEmpty ? nil : $0 }
      ?? "password"

    static var defaultClusterConfig: ClusterConfig {
      switch ClusterConfig.parse(adminURL) {
      case .success(let config): return config
      case .failure:
        return ClusterConfig(
          scheme: "postgresql", host: "localhost", port: 5432, socketDirectory: nil, queryItems: [],
          endpointFingerprint: "localhost:5432")
      }
    }

    /// The roles dev uses (gnorium-web Makefile, `.env.dev`), derived from the
    /// same verified cluster configuration as `adminURL`.
    static func ownerURL(_ database: String, cluster: ClusterConfig? = nil) -> String {
      (cluster ?? defaultClusterConfig).connectionURL(user: "gnorium", password: ownerRolePassword, database: database)
    }

    static func appURL(_ database: String, cluster: ClusterConfig? = nil) -> String {
      (cluster ?? defaultClusterConfig).connectionURL(user: "gnorium_app", password: appRolePassword, database: database)
    }

    /// Explicitly configured OAuth identity providers for a test server
    /// instance, replacing any ambient `.env.dev` / `.env.dev.secrets` OAuth
    /// variables so runs never depend on local developer credentials (`F31`).
    enum IdentityProvidersFixture: Equatable, Sendable {
      case none
      case googleOnly
      case googleAndApple
    }

    /// Coordinates in-flight database creation + durable marker persistence
    /// with signal/`atexit` shutdown so a signal can never strand a newly
    /// created database unmarked or exit mid-teardown (`F24`).
    final class LifecycleCoordinator: @unchecked Sendable {
      enum DatabaseCreationOutcome: Equatable, Sendable {
        case registered
        case abortedByShutdown
      }

      enum ChildRole: Equatable, Sendable {
        case server
        case quotes
        case auxiliary
      }

      enum ChildLaunchOutcome {
        case registered(Process)
        case abortedByShutdown
      }

      private let condition = NSCondition()
      private var shutdownRequested = false
      private var teardownInProgress = false
      private var shutdownCompleted = false
      private var creatingDatabaseName: String? = nil
      private var inFlightChildLaunches = 0
      private var registeredDatabaseName: String? = nil
      private var activeMarker: RunMarker? = nil
      private var serverProcess: Process? = nil
      private var quotesProcess: Process? = nil
      private var auxiliaryServers: [ObjectIdentifier: Process] = [:]
      private var servedReady = false

      func createAndRegisterDatabase(
        name: String,
        createDatabase: () throws -> Void,
        makeMarker: () -> RunMarker,
        persistMarker: (RunMarker) throws -> Void,
        dropDatabaseImmediately: (String) -> Void
      ) throws -> DatabaseCreationOutcome {
        condition.lock()
        if shutdownRequested {
          condition.unlock()
          return .abortedByShutdown
        }
        creatingDatabaseName = name
        condition.unlock()

        do {
          try createDatabase()
        } catch {
          condition.lock()
          creatingDatabaseName = nil
          condition.broadcast()
          condition.unlock()
          throw error
        }

        let marker = makeMarker()
        do {
          try persistMarker(marker)
        } catch {
          dropDatabaseImmediately(name)
          condition.lock()
          creatingDatabaseName = nil
          condition.broadcast()
          condition.unlock()
          throw error
        }

        condition.lock()
        registeredDatabaseName = name
        activeMarker = marker
        creatingDatabaseName = nil
        let aborted = shutdownRequested
        condition.broadcast()
        condition.unlock()
        return aborted ? .abortedByShutdown : .registered
      }

      func updateMarker(_ marker: RunMarker) {
        condition.lock()
        activeMarker = marker
        condition.unlock()
      }

      /// Reserves an in-flight child launch under the lifecycle condition lock
      /// so shutdown refuses new launches once requested and waits for every
      /// already-started launch to register or fail before snapshotting
      /// processes for teardown.
      func launchAndRegisterChild(
        role: ChildRole,
        launch: () throws -> Process
      ) throws -> ChildLaunchOutcome {
        condition.lock()
        if shutdownRequested {
          condition.unlock()
          return .abortedByShutdown
        }
        inFlightChildLaunches += 1
        condition.unlock()

        let process: Process
        do {
          process = try launch()
        } catch {
          condition.lock()
          inFlightChildLaunches -= 1
          condition.broadcast()
          condition.unlock()
          throw error
        }

        condition.lock()
        switch role {
        case .server:
          serverProcess = process
        case .quotes:
          quotesProcess = process
        case .auxiliary:
          auxiliaryServers[ObjectIdentifier(process)] = process
        }
        inFlightChildLaunches -= 1
        let aborted = shutdownRequested
        condition.broadcast()
        condition.unlock()
        return aborted ? .abortedByShutdown : .registered(process)
      }

      func clearServerIfIdentical(_ process: Process) {
        condition.lock()
        if serverProcess === process { serverProcess = nil }
        condition.unlock()
      }

      func clearQuotesIfIdentical(_ process: Process) {
        condition.lock()
        if quotesProcess === process { quotesProcess = nil }
        condition.unlock()
      }

      func unregisterAuxiliaryServer(_ process: Process) {
        condition.lock()
        auxiliaryServers.removeValue(forKey: ObjectIdentifier(process))
        condition.unlock()
      }

      func markServed() {
        condition.lock()
        servedReady = true
        condition.unlock()
      }

      func runShutdown(
        performTeardown: (_ processes: [Process], _ databaseName: String?, _ marker: RunMarker?, _ served: Bool) -> Void
      ) {
        condition.lock()
        shutdownRequested = true
        while creatingDatabaseName != nil || inFlightChildLaunches > 0 {
          condition.wait()
        }
        while teardownInProgress {
          condition.wait()
        }
        if shutdownCompleted {
          condition.unlock()
          return
        }
        teardownInProgress = true
        var processes: [Process] = []
        if let serverProcess { processes.append(serverProcess) }
        if let quotesProcess { processes.append(quotesProcess) }
        processes.append(contentsOf: auxiliaryServers.values)
        let dbName = registeredDatabaseName
        let marker = activeMarker
        let served = servedReady
        condition.unlock()

        performTeardown(processes, dbName, marker, served)

        condition.lock()
        teardownInProgress = false
        shutdownCompleted = true
        condition.broadcast()
        condition.unlock()
      }
    }

    /// What the stop at exit needs.
    private static let lifecycle = LifecycleCoordinator()
    nonisolated(unsafe) private static var signalSources: [any DispatchSourceSignal] = []
    private static let signalLock = NSLock()

    /// Ownership metadata for one spawned child process in a run marker file.
    struct ProcessRecord: Codable, Equatable, Sendable {
      let pid: Int32
      let startTime: String
      let runDirectory: String
      let runID: String
      let commandTokens: [String]
    }

    /// Stale-run ownership record persisted in `<runDirectory>/run.json`.
    struct RunMarker: Codable, Equatable, Sendable {
      let runID: String
      let databaseName: String
      let databaseCreated: Bool
      let hostName: String
      let clusterEndpoint: String
      let runDirectory: String
      let ownerPID: Int32
      let ownerStartTime: String?
      let retained: Bool
      let server: ProcessRecord?
      let quotes: ProcessRecord?
    }

    enum SweepSkipReason: Equatable, Sendable {
      case invalidDatabaseName
      case missingMarker
      case unverifiedCreation
      case mismatchedDatabaseName
      case mismatchedRunDirectory
      case mismatchedOwnerPID
      case mismatchedHost
      case mismatchedCluster
      case retained
      case ownerStillAlive
    }

    enum SweepDecision: Equatable, Sendable {
      case drop(RunMarker)
      case skip(SweepSkipReason)
    }

    /// Live OS process details inspected right before signalling.
    struct ProcessSnapshot: Equatable, Sendable {
      let startTime: String
      let command: String
      let environmentCommand: String?
      let workingDirectory: String?
    }

    static let runIDEnvironmentKey = "GNORIUM_WEB_TESTS_RUN_ID"
    static let releaseIDEnvironmentKey = "GNORIUM_RELEASE_ID"
    private static let markerFilename = "run.json"
    private static let keepMarkerFilename = "keep.marker"
    private static let legacyPIDFilename = "server.pid"

    static func expectedReleaseID(for runID: String) -> String {
      "web-tests-\(runID)"
    }

    static var currentHostName: String {
      ProcessInfo.processInfo.hostName
    }

    static func start() -> Target {
      let cluster: ClusterConfig
      switch ClusterConfig.parse(adminURL) {
      case .success(let parsed):
        cluster = parsed
      case .failure(let error):
        refuse("refusing GNORIUM_WEB_TESTS_ADMIN_URL (\(sanitizedURL(adminURL))): \(error.message)")
      }
      try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
      sweepStale(clusterEndpoint: cluster.endpointFingerprint)
      let name = "gnorium_webtests_\(getpid())_\(randomHex(4))"
      refuseDevName(name)
      let runID = UUID().uuidString
      let runDirectory = stateDirectory.appendingPathComponent(name)
      do {
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
      } catch {
        refuse("could not create isolated run directory \(runDirectory.path): \(error)")
      }
      let mailSinkDirectory = runDirectory.appendingPathComponent("mail")
      do {
        try FileManager.default.createDirectory(at: mailSinkDirectory, withIntermediateDirectories: true)
      } catch {
        refuse("could not create isolated test mail sink directory \(mailSinkDirectory.path): \(error)")
      }
      let canonicalRunDirectory = canonicalPath(runDirectory)
      let ownerPID = getpid()
      let ownerStartTime = processStartTime(pid: ownerPID)
      let hostName = currentHostName
      let keepRequested = ProcessInfo.processInfo.environment["GNORIUM_WEB_TESTS_KEEP"] == "1"
      let publicDir = prepareIsolatedPublicDirectory(in: runDirectory)
      let log = runDirectory.appendingPathComponent("server.log")
      let binary = webDirectory.appendingPathComponent(".bin/Server")
      guard FileManager.default.isExecutableFile(atPath: binary.path) else {
        refuse("no server binary at \(binary.path): build it in gnorium-web with `make server`.")
      }

      // Coordinate signal/atexit shutdown with in-flight database creation:
      // register proven ownership and persist `run.json` BEFORE allowing
      // shutdown to finish; drop immediately if marker persistence fails (`F24`).
      installStop()
      let initialMarker = RunMarker(
        runID: runID, databaseName: name, databaseCreated: true, hostName: hostName,
        clusterEndpoint: cluster.endpointFingerprint, runDirectory: canonicalRunDirectory,
        ownerPID: ownerPID, ownerStartTime: ownerStartTime, retained: keepRequested,
        server: nil, quotes: nil)
      let creationOutcome: LifecycleCoordinator.DatabaseCreationOutcome
      do {
        creationOutcome = try lifecycle.createAndRegisterDatabase(
          name: name,
          createDatabase: {
            try psql(adminURL, "CREATE DATABASE \"\(name)\" OWNER gnorium;")
          },
          makeMarker: { initialMarker },
          persistMarker: { marker in
            try record(name: name, marker: marker)
            if keepRequested { try writeKeepMarker(name: name) }
          },
          dropDatabaseImmediately: { createdName in
            _ = drop(createdName)
          })
      } catch {
        stop()
        refuse(
          "could not make or record the run's database \(name) as \(sanitizedURL(adminURL)) "
            + "(set GNORIUM_WEB_TESTS_ADMIN_URL to a local superuser's URL): \(error)")
      }
      if creationOutcome == .abortedByShutdown {
        stop()
        refuse("startup interrupted by shutdown signal while creating database \(name).")
      }

      do {
        let targetAdminURL = try replacingDatabase(of: adminURL, with: name)
        try psql(targetAdminURL, "CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;")
      } catch {
        stop()
        refuse("could not enable pgvector on \(name): \(error)")
      }

      let ownerConnection = ownerURL(name, cluster: cluster)
      let appConnection = appURL(name, cluster: cluster)
      var migrationEnvironment = serverEnvironment(runDirectory: runDirectory)
      migrationEnvironment["POSTGRES_CONNECTION_STRING"] = ownerConnection
      migrationEnvironment[runIDEnvironmentKey] = runID
      if databaseName(of: migrationEnvironment["POSTGRES_CONNECTION_STRING"] ?? "") != name {
        stop()
        refuse("migration environment did not target the isolated run database \(name).")
      }
      if let failure = run(binary, ["migrate", "--yes"], environment: migrationEnvironment, log: log) {
        stop()
        refuse("migrating the run's database failed (\(failure)); its log: \(log.path)")
      }

      // Never mutate a pre-existing cluster role's password or LOGIN attribute:
      // only pass APP_ROLE_PASSWORD when `gnorium_app` does not yet exist.
      let appRoleState: String
      do {
        appRoleState = try psql(adminURL, "SELECT rolcanlogin::text FROM pg_roles WHERE rolname = 'gnorium_app';")
      } catch {
        stop()
        refuse("could not inspect cluster role gnorium_app before granting privileges: \(error)")
      }
      let normalizedRoleState = appRoleState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let roleAction = appRolePasswordAction(
        roleExists: !normalizedRoleState.isEmpty,
        roleCanLogin: normalizedRoleState == "t" || normalizedRoleState == "true")
      switch roleAction {
      case .refuseDisabledExistingRole:
        stop()
        refuse(
          "cluster role gnorium_app already exists with NOLOGIN; refusing to mutate shared cluster role attributes.")
      case .setPasswordForNewRole:
        migrationEnvironment["APP_ROLE_PASSWORD"] = appRolePassword
      case .preserveExistingRolePassword:
        migrationEnvironment["APP_ROLE_PASSWORD"] = nil
      }
      if let failure = run(binary, ["grant-app-role"], environment: migrationEnvironment, log: log) {
        stop()
        refuse("granting the app's role on the run's database failed (\(failure)); its log: \(log.path)")
      }
      migrationEnvironment["APP_ROLE_PASSWORD"] = nil

      if roleAction == .preserveExistingRolePassword {
        do {
          _ = try psql(appConnection, "SELECT 1;")
        } catch {
          stop()
          refuse(
            "existing cluster role gnorium_app could not connect to \(name) with the configured password "
              + "(set GNORIUM_WEB_TESTS_APP_PASSWORD instead of mutating shared cluster credentials): \(error)")
        }
      }

      func makeMarker(serverRecord: ProcessRecord?, quotesRecord: ProcessRecord?) -> RunMarker {
        RunMarker(
          runID: runID, databaseName: name, databaseCreated: true, hostName: hostName,
          clusterEndpoint: cluster.endpointFingerprint, runDirectory: canonicalRunDirectory,
          ownerPID: ownerPID, ownerStartTime: ownerStartTime, retained: keepRequested,
          server: serverRecord, quotes: quotesRecord)
      }

      let startedQuotes = startQuotes(
        in: runDirectory,
        canonicalRunDirectory: canonicalRunDirectory,
        runID: runID,
        persistQuotesRecord: { quotesRecord in
          let marker = makeMarker(serverRecord: nil, quotesRecord: quotesRecord)
          try record(name: name, marker: marker)
          lifecycle.updateMarker(marker)
        })
      let quotes = startedQuotes?.quotes
      let quotesRecord = startedQuotes?.record
      let quotesMarker = makeMarker(serverRecord: nil, quotesRecord: quotesRecord)
      do {
        try record(name: name, marker: quotesMarker)
        lifecycle.updateMarker(quotesMarker)
      } catch {
        stop()
        refuse("could not persist run marker after starting quotes service: \(error)")
      }

      // Its server, on a port of its own. Retry up to 5 attempts if the child
      // exits before readiness (e.g. TOCTOU EADDRINUSE between freePort() and bind()).
      let expectedRelease = expectedReleaseID(for: runID)
      let launchOutcome = runWithPortRetry(
        maxAttempts: 5,
        onRetry: { detail in
          FileHandle.standardError.write(
            Data("web-tests: server \(detail); retrying with a fresh port\n".utf8))
        }
      ) { (attempt) -> PortLaunchAttempt<URL> in
        let port: UInt16
        do {
          port = try freePort()
        } catch {
          return .fatal("\(error)")
        }
        let base = "http://127.0.0.1:\(port)"
        let baseURL = URL(string: base)!
        let environment = serveEnvironment(
          base: serverEnvironment(runDirectory: runDirectory),
          overrides: ProcessInfo.processInfo.environment,
          database: name,
          port: port,
          runDirectory: runDirectory,
          runID: runID,
          quotes: quotes,
          cluster: cluster,
          identityProviders: .googleOnly)
        if let validationError = validateServeEnvironment(
          environment, expectedDatabase: name, expectedPort: port, runDirectory: runDirectory,
          runID: runID, quotes: quotes, cluster: cluster, identityProviders: .googleOnly)
        {
          return .fatal("refusing to start web-tests server with invalid isolated environment: \(validationError)")
        }
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: log)
        let tracked = runTrackedChildAttempt(
          launch: { () throws -> Process in
            switch try lifecycle.launchAndRegisterChild(role: .server, launch: {
              let process = Process()
              process.executableURL = binary
              process.arguments = ["serve", "--env", "development", "--hostname", "127.0.0.1", "--port", "\(port)"]
              process.currentDirectoryURL = runDirectory
              process.environment = environment
              if let logHandle {
                logHandle.seekToEndOfFile()
                process.standardOutput = logHandle
                process.standardError = logHandle
              }
              try process.run()
              return process
            }) {
            case .registered(let process):
              return process
            case .abortedByShutdown:
              throw WebTestError("startup interrupted by shutdown signal while launching server.")
            }
          },
          isRunning: { $0.isRunning },
          captureRecord: { process in
            makeProcessRecord(
              pid: process.processIdentifier,
              runDirectory: canonicalRunDirectory,
              runID: runID,
              commandTokens: ["/.bin/Server", " serve", "--port \(port)"])
          },
          persistRecord: { serverRecord in
            let marker = makeMarker(serverRecord: serverRecord, quotesRecord: quotesRecord)
            try record(name: name, marker: marker)
            lifecycle.updateMarker(marker)
          },
          pollReadiness: { process, _ in
            waitUntilServing(
              baseURL.appendingPathComponent("health"),
              process: process,
              validate: { statusCode, headers, body in
                isExpectedServerHealthResponse(
                  statusCode: statusCode, headers: headers, body: body, expectedReleaseID: expectedRelease)
              })
          },
          cleanupChild: { process in
            cleanupFailedChild(process)
            try? logHandle?.close()
            lifecycle.clearServerIfIdentical(process)
          },
          onReady: { _, _ in baseURL },
          exitDetail: { status in
            "exited with status \(status) on \(base) (attempt \(attempt)/5)"
          },
          timeoutDetail: {
            "timed out waiting for verified /health on \(base)"
          })
        switch tracked {
        case .ready(let readyURL):
          return .ready(readyURL)
        case .exitedBeforeReady(let detail):
          return .exitedBeforeReady(detail)
        case .timedOut(let detail):
          return .timedOut(detail)
        case .fatal(let detail):
          try? logHandle?.close()
          return .fatal(detail)
        }
      }
      let finalBaseURL: URL
      switch launchOutcome {
      case .ready(let baseURL):
        finalBaseURL = baseURL
      case .failed(let detail):
        stop()
        refuse("the run's server did not come up (\(detail)); its log: \(log.path)")
      }
      lifecycle.markServed()
      FileHandle.standardError.write(
        Data("web-tests: serving \(name) at \(finalBaseURL.absoluteString) (log \(log.path))\n".utf8))
      return Target(
        baseURL: finalBaseURL, databaseURL: ownerConnection, publicDirectory: publicDir,
        mailSinkDirectory: mailSinkDirectory, quotes: quotes,
        isManagedEphemeral: true)
    }

    /// Launches a temporary isolated `.bin/Server` against the active ephemeral
    /// run database with an explicit identity-provider configuration (`F31`)
    /// and terminates it cleanly when `body` finishes or throws.
    static func withAdditionalServer<T>(
      identityProviders: IdentityProvidersFixture,
      _ body: (URL) async throws -> T
    ) async throws -> T {
      let currentTarget = WebTestServer.target
      guard currentTarget.isManagedEphemeral else {
        throw WebTestError("Additional fixture servers require a harness-managed ephemeral target.")
      }
      let dbName = WebTestServer.databaseName(of: currentTarget.databaseURL)
      guard isValidGeneratedDatabaseName(dbName) != nil else {
        throw WebTestError("Cannot start additional server for non-ephemeral database '\(dbName)'.")
      }
      let runDirectory = currentTarget.publicDirectory.deletingLastPathComponent()
      let binary = webDirectory.appendingPathComponent(".bin/Server")
      guard FileManager.default.isExecutableFile(atPath: binary.path) else {
        throw WebTestError("No server binary at \(binary.path).")
      }
      let cluster: ClusterConfig
      switch ClusterConfig.parse(adminURL) {
      case .success(let parsed): cluster = parsed
      case .failure(let error): throw error
      }
      let auxRunID = UUID().uuidString
      let expectedRelease = expectedReleaseID(for: auxRunID)
      let log = runDirectory.appendingPathComponent("server-aux-\(auxRunID.prefix(8)).log")

      let launchOutcome = runWithPortRetry(maxAttempts: 5) { (attempt) -> PortLaunchAttempt<(URL, Process, FileHandle?)> in
        let port: UInt16
        do {
          port = try freePort()
        } catch {
          return .fatal("\(error)")
        }
        let base = "http://127.0.0.1:\(port)"
        let baseURL = URL(string: base)!
        let environment = serveEnvironment(
          base: serverEnvironment(runDirectory: runDirectory),
          overrides: ProcessInfo.processInfo.environment,
          database: dbName,
          port: port,
          runDirectory: runDirectory,
          runID: auxRunID,
          quotes: currentTarget.quotes,
          cluster: cluster,
          identityProviders: identityProviders)
        if let validationError = validateServeEnvironment(
          environment, expectedDatabase: dbName, expectedPort: port, runDirectory: runDirectory,
          runID: auxRunID, quotes: currentTarget.quotes, cluster: cluster,
          identityProviders: identityProviders)
        {
          return .fatal("invalid isolated auxiliary server environment: \(validationError)")
        }
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: log)
        let process: Process
        do {
          switch try lifecycle.launchAndRegisterChild(role: .auxiliary, launch: {
            let process = Process()
            process.executableURL = binary
            process.arguments = ["serve", "--env", "development", "--hostname", "127.0.0.1", "--port", "\(port)"]
            process.currentDirectoryURL = runDirectory
            process.environment = environment
            if let logHandle {
              logHandle.seekToEndOfFile()
              process.standardOutput = logHandle
              process.standardError = logHandle
            }
            try process.run()
            return process
          }) {
          case .registered(let started):
            process = started
          case .abortedByShutdown:
            try? logHandle?.close()
            return .fatal("auxiliary server launch interrupted by shutdown signal")
          }
        } catch {
          try? logHandle?.close()
          return .fatal("could not launch auxiliary server: \(error)")
        }
        let readiness = waitUntilServing(
          baseURL.appendingPathComponent("health"),
          process: process,
          timeout: .seconds(60),
          validate: { statusCode, headers, body in
            isExpectedServerHealthResponse(
              statusCode: statusCode, headers: headers, body: body, expectedReleaseID: expectedRelease)
          })
        switch readiness {
        case .ready:
          return .ready((baseURL, process, logHandle))
        case .processExited(let status):
          cleanupFailedChild(process)
          try? logHandle?.close()
          lifecycle.unregisterAuxiliaryServer(process)
          return .exitedBeforeReady("exited with status \(status) on \(base) (attempt \(attempt)/5)")
        case .timedOut:
          cleanupFailedChild(process)
          try? logHandle?.close()
          lifecycle.unregisterAuxiliaryServer(process)
          return .timedOut("timed out waiting for auxiliary /health on \(base)")
        }
      }

      let (auxURL, auxProcess, auxLogHandle): (URL, Process, FileHandle?)
      switch launchOutcome {
      case .ready(let started):
        (auxURL, auxProcess, auxLogHandle) = started
      case .failed(let detail):
        throw WebTestError("Auxiliary fixture server failed (\(detail)); log: \(log.path)")
      }
      defer {
        cleanupFailedChild(auxProcess)
        try? auxLogHandle?.close()
        lifecycle.unregisterAuxiliaryServer(auxProcess)
      }
      return try await body(auxURL)
    }

    /// Creates an isolated `runDirectory/Public` containing real directories and
    /// hard links to `gnorium-web/Public`'s files (no symlinks escaping the
    /// public root, matching production and `VersionedAssetURLRegistry`), so
    /// temporary test HTML fixtures never write into live `gnorium-web/Public`.
    private static func prepareIsolatedPublicDirectory(in runDirectory: URL) -> URL {
      let source = webDirectory.appendingPathComponent("Public")
      let target = runDirectory.appendingPathComponent("Public")
      linkTree(from: source, to: target)
      return target
    }

    private static func linkTree(from source: URL, to target: URL) {
      let fm = FileManager.default
      try? fm.createDirectory(at: target, withIntermediateDirectories: true)
      let items = (try? fm.contentsOfDirectory(
        at: source, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
      for item in items {
        let dest = target.appendingPathComponent(item.lastPathComponent)
        let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if isDir {
          linkTree(from: item, to: dest)
        } else {
          do {
            try fm.linkItem(at: item, to: dest)
          } catch {
            try? fm.copyItem(at: item, to: dest)
          }
        }
      }
    }

    private static func refuseDevName(_ name: String) {
      if name == devDatabase { refuse("the run's database would be gnorium_dev.") }
    }

    /// The real quotes API, with no inherited dev paths, credentials or dotenv.
    /// Persists the verified child identity into the durable run marker
    /// immediately after launch, BEFORE readiness polling begins (`F23`).
    private static func startQuotes(
      in directory: URL,
      canonicalRunDirectory: String,
      runID: String,
      persistQuotesRecord: (ProcessRecord?) throws -> Void
    ) -> (quotes: Quotes, record: ProcessRecord)? {
      let package = root.deletingLastPathComponent().appendingPathComponent("gnorium-python")
      let python = package.appendingPathComponent(".venv/bin/python")
      guard FileManager.default.isExecutableFile(atPath: python.path) else { return nil }
      let log = directory.appendingPathComponent("quotes.log")
      let launchOutcome = runWithPortRetry(
        maxAttempts: 5,
        onRetry: { detail in
          FileHandle.standardError.write(
            Data("web-tests: quotes service \(detail); retrying with a fresh port\n".utf8))
        }
      ) { (attempt) -> PortLaunchAttempt<(quotes: Quotes, record: ProcessRecord)> in
        let port: UInt16
        do {
          port = try freePort()
        } catch {
          return .fatal("\(error)")
        }
        let quotes = Quotes(url: URL(string: "http://127.0.0.1:\(port)")!, token: randomHex(32))
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: log)
        let tracked = runTrackedChildAttempt(
          launch: { () throws -> Process in
            switch try lifecycle.launchAndRegisterChild(role: .quotes, launch: {
              let process = Process()
              process.executableURL = python
              process.arguments = [
                "-I", "-m", "uvicorn", "gnorium_python.quotes.api:app", "--host", "127.0.0.1", "--port", "\(port)",
                "--log-level", "warning",
              ]
              process.currentDirectoryURL = directory
              process.environment = [
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "QUOTES_API_TOKEN": quotes.token,
                "QUOTES_DB_PATH": directory.appendingPathComponent("quotes.sqlite3").path,
                "QUOTES_READER_TOKENIZER": package.appendingPathComponent(
                  "src/gnorium_python/chat_templates/deepseek-v4.1/tokenizer.json").path,
                runIDEnvironmentKey: runID,
              ]
              if let logHandle {
                logHandle.seekToEndOfFile()
                process.standardOutput = logHandle
                process.standardError = logHandle
              }
              try process.run()
              return process
            }) {
            case .registered(let process):
              return process
            case .abortedByShutdown:
              throw WebTestError("startup interrupted by shutdown signal while launching quotes service.")
            }
          },
          isRunning: { $0.isRunning },
          captureRecord: { process in
            makeProcessRecord(
              pid: process.processIdentifier,
              runDirectory: canonicalRunDirectory,
              runID: runID,
              commandTokens: ["gnorium_python.quotes.api:app", "--port \(port)"])
          },
          persistRecord: persistQuotesRecord,
          pollReadiness: { process, _ in
            waitUntilServing(
              quotes.url.appendingPathComponent("health"),
              process: process,
              token: quotes.token,
              validate: { statusCode, _, body in
                isExpectedQuotesHealthResponse(statusCode: statusCode, body: body)
              })
          },
          cleanupChild: { process in
            cleanupFailedChild(process)
            try? logHandle?.close()
            lifecycle.clearQuotesIfIdentical(process)
          },
          onReady: { _, record in (quotes, record) },
          exitDetail: { status in
            "exited with status \(status) on \(quotes.url.absoluteString) (attempt \(attempt)/5)"
          },
          timeoutDetail: {
            "timed out waiting for verified /health on \(quotes.url.absoluteString)"
          })
        switch tracked {
        case .ready(let started):
          return .ready(started)
        case .exitedBeforeReady(let detail):
          return .exitedBeforeReady(detail)
        case .timedOut(let detail):
          return .timedOut(detail)
        case .fatal(let detail):
          try? logHandle?.close()
          return .fatal(detail)
        }
      }
      switch launchOutcome {
      case .ready(let started):
        return started
      case .failed(let detail):
        stop()
        refuse("the run's private quotes service did not come up (\(detail)); its log: \(log.path)")
      }
    }

    // MARK: - The server's environment

    private static let ambientDatabaseOverrideKeys: [String] = [
      "DATABASE_URL",
      "PGDATABASE",
      "PGHOST",
      "PGPORT",
      "PGUSER",
      "PGPASSWORD",
      "PGPASSFILE",
      "PGSERVICE",
    ]

    private static let identityProviderEnvironmentKeys: [String] = [
      "GOOGLE_CLIENT_ID",
      "GOOGLE_CLIENT_SECRET",
      "APPLE_CLIENT_ID",
      "APPLE_TEAM_ID",
      "APPLE_KEY_ID",
      "APPLE_PRIVATE_KEY",
    ]

    private static let smtpEnvironmentKeys: [String] = [
      "SMTP_HOST",
      "SMTP_PORT",
      "SMTP_USERNAME",
      "SMTP_PASSWORD",
      "SMTP_FALLBACK_HOST",
      "SMTP_FALLBACK_PORT",
      "SMTP_FALLBACK_USERNAME",
      "SMTP_FALLBACK_PASSWORD",
    ]

    static let fixtureGoogleClientID = "web-tests-google-client-id"
    static let fixtureAppleClientID = "com.gnorium.webtests"
    static let fixtureAppleTeamID = "WEBTESTS01"
    static let fixtureAppleKeyID = "WEBTESTS01"

    /// Generates an ephemeral PKCS #8 P-256 base64 key in memory for
    /// `.googleAndApple` test fixtures (never real Apple credentials).
    static func makeEphemeralApplePrivateKey() -> String {
      P256.Signing.PrivateKey().derRepresentation.base64EncodedString()
    }

    private static func stripSensitiveKeys(from environment: inout [String: String]) {
      for key in Array(environment.keys)
      where key.hasSuffix("_API_KEY") || key.hasSuffix("_SECRET_KEY") || key.hasSuffix("_ACCESS_KEY")
        || key.hasPrefix("RAZORPAY_") || key.hasPrefix("OPENROUTER_") || key.hasPrefix("GOOGLE_APPLICATION")
      {
        environment[key] = nil
      }
      for key in smtpEnvironmentKeys { environment[key] = nil }
    }

    /// `make serve`'s: gnorium-web's dotenv files over this process's
    /// environment, less what reaches beyond the run.
    static func serverEnvironment(runDirectory: URL) -> [String: String] {
      var environment = ProcessInfo.processInfo.environment
      for file in [".env.dev", ".env.dev.secrets", ".env.worker-controls"] {
        for (key, value) in dotenv(webDirectory.appendingPathComponent(file)) { environment[key] = value }
      }
      // No paid model call, upload, SMTP send, ambient OAuth credential, or payment can leak into a test.
      stripSensitiveKeys(from: &environment)
      for key in ambientDatabaseOverrideKeys { environment[key] = nil }
      for key in identityProviderEnvironmentKeys { environment[key] = nil }
      // Nothing that the dev server shares: the Python services' controls
      // and sessions, the quotes service's index, the Internet's archives.
      // Wayback and the quote rescan run independently of dispatcher and
      // citation settings. Keep those workers off even with a local index.
      environment["BACKGROUND_WORKERS_ENABLED"] = "false"
      for service in [
        "BIBLIOGRAPHIC_EXPLICATION", "LEXICOGRAPHIC_EXPLICATION", "BIBLIOGRAPHIC_TRANSLATION",
        "LEXICOGRAPHIC_TRANSLATION", "ARBITRATION",
      ] {
        environment["\(service)_SERVICE_URL"] = "http://127.0.0.1:9"
      }
      environment["COMPUTORIUM_DISPATCHER_ENABLED"] = "false"
      environment["CONTROL_SYNC_ENABLED"] = "false"
      environment["REDERIVATION_ENABLED"] = "false"
      environment["CITATION_INDEX_ENABLED"] = "false"
      environment["ELSEWHERE_CHECKER_ENABLED"] = "false"
      environment["QUOTES_SERVICE_URL"] = "http://127.0.0.1:9"
      environment["QUOTES_API_TOKEN"] = nil
      environment["RAZORPAY_SPONSORSHIP_ENABLED"] = "false"
      environment["MANIFEST_FETCH_ALLOW_LOOPBACK"] = "true"
      environment["GNORIUM_DISABLE_LOOPBACK_RATE_LIMIT"] = "true"
      environment[TestMailSink.environmentKey] = runDirectory.appendingPathComponent("mail").path
      environment["AVATARS_BUCKET"] = nil
      environment["AVATARS_DIRECTORY"] = runDirectory.appendingPathComponent("avatars").path
      environment["SENT_IMAGES_BUCKET"] = nil
      environment["SENT_IMAGES_DIRECTORY"] = runDirectory.appendingPathComponent("sent-images").path
      return environment
    }

    /// Builds the serving environment by applying `WEB_TESTS_SERVER_` overrides
    /// FIRST, then stripping sensitive keys, SMTP credentials, and ambient
    /// identity provider variables, and pinning every isolation-sensitive
    /// setting and explicit `identityProviders` fixture LAST (`F02`, `F31`).
    static func serveEnvironment(
      base: [String: String],
      overrides: [String: String],
      database: String,
      port: UInt16,
      runDirectory: URL,
      runID: String,
      quotes: Quotes?,
      cluster: ClusterConfig? = nil,
      identityProviders: IdentityProvidersFixture = .googleOnly,
      applePrivateKey: @autoclosure () -> String = makeEphemeralApplePrivateKey()
    ) -> [String: String] {
      var environment = base
      for (key, value) in overrides where key.hasPrefix("WEB_TESTS_SERVER_") {
        let stripped = String(key.dropFirst("WEB_TESTS_SERVER_".count))
        guard !stripped.isEmpty else { continue }
        environment[stripped] = value
      }
      stripSensitiveKeys(from: &environment)
      for key in ambientDatabaseOverrideKeys { environment[key] = nil }
      for key in identityProviderEnvironmentKeys { environment[key] = nil }

      let baseURL = "http://127.0.0.1:\(port)"
      environment["POSTGRES_CONNECTION_STRING"] = appURL(database, cluster: cluster)
      environment["PORT"] = "\(port)"
      environment["SERVER_PORT"] = "\(port)"
      environment["HOST"] = "127.0.0.1"
      environment["HOSTNAME"] = "127.0.0.1"
      environment["APP_BASE_URL"] = baseURL
      environment["COMPUTORIUM_CONTROL_CALLBACK_URL"] = baseURL
      environment["GNORIUM_SERVER_URL"] = baseURL
      environment["QUOTES_SERVICE_URL"] = quotes?.url.absoluteString ?? "http://127.0.0.1:9"
      environment["QUOTES_API_TOKEN"] = quotes?.token
      environment[TestMailSink.environmentKey] = runDirectory.appendingPathComponent("mail").path
      environment["AVATARS_BUCKET"] = nil
      environment["AVATARS_DIRECTORY"] = runDirectory.appendingPathComponent("avatars").path
      environment["SENT_IMAGES_BUCKET"] = nil
      environment["SENT_IMAGES_DIRECTORY"] = runDirectory.appendingPathComponent("sent-images").path
      environment["RAZORPAY_SPONSORSHIP_ENABLED"] = "false"
      environment[runIDEnvironmentKey] = runID
      environment[releaseIDEnvironmentKey] = expectedReleaseID(for: runID)

      switch identityProviders {
      case .none:
        break
      case .googleOnly:
        environment["GOOGLE_CLIENT_ID"] = fixtureGoogleClientID
      case .googleAndApple:
        environment["GOOGLE_CLIENT_ID"] = fixtureGoogleClientID
        environment["APPLE_CLIENT_ID"] = fixtureAppleClientID
        environment["APPLE_TEAM_ID"] = fixtureAppleTeamID
        environment["APPLE_KEY_ID"] = fixtureAppleKeyID
        environment["APPLE_PRIVATE_KEY"] = applePrivateKey()
      }
      return environment
    }

    /// Validates the final effective serve environment immediately before launch.
    static func validateServeEnvironment(
      _ environment: [String: String],
      expectedDatabase: String,
      expectedPort: UInt16,
      runDirectory: URL,
      runID: String,
      quotes: Quotes?,
      cluster: ClusterConfig? = nil,
      identityProviders: IdentityProvidersFixture = .googleOnly
    ) -> String? {
      guard expectedPort != 0, expectedPort != 8080 else {
        return "server port must not be 0 or dev port 8080 (got \(expectedPort))"
      }
      guard expectedDatabase.hasPrefix("gnorium_webtests_"), expectedDatabase.lowercased() != devDatabase else {
        return "database name \(expectedDatabase) is not an isolated web-tests database"
      }
      let expectedConnection = appURL(expectedDatabase, cluster: cluster)
      guard environment["POSTGRES_CONNECTION_STRING"] == expectedConnection,
        databaseName(of: environment["POSTGRES_CONNECTION_STRING"] ?? "") == expectedDatabase
      else {
        return "POSTGRES_CONNECTION_STRING does not match isolated database \(expectedDatabase)"
      }
      for key in ambientDatabaseOverrideKeys where environment[key] != nil {
        return "ambient database override \(key) must not be set"
      }
      for key in smtpEnvironmentKeys where environment[key] != nil {
        return "external SMTP setting \(key) must not be set in web-tests"
      }
      let expectedBase = "http://127.0.0.1:\(expectedPort)"
      guard environment["PORT"] == "\(expectedPort)", environment["SERVER_PORT"] == "\(expectedPort)" else {
        return "PORT/SERVER_PORT do not match \(expectedPort)"
      }
      guard environment["HOST"] == "127.0.0.1", environment["HOSTNAME"] == "127.0.0.1" else {
        return "HOST/HOSTNAME must be pinned to 127.0.0.1"
      }
      guard environment["APP_BASE_URL"] == expectedBase,
        environment["COMPUTORIUM_CONTROL_CALLBACK_URL"] == expectedBase,
        environment["GNORIUM_SERVER_URL"] == expectedBase
      else {
        return "base URL settings do not match \(expectedBase)"
      }
      let expectedQuotesURL = quotes?.url.absoluteString ?? "http://127.0.0.1:9"
      guard environment["QUOTES_SERVICE_URL"] == expectedQuotesURL,
        environment["QUOTES_API_TOKEN"] == quotes?.token
      else {
        return "quotes service settings do not match the run's isolated quotes index"
      }
      let expectedMailDir = runDirectory.appendingPathComponent("mail").path
      guard environment[TestMailSink.environmentKey] == expectedMailDir else {
        return "\(TestMailSink.environmentKey) is not pinned to \(expectedMailDir)"
      }
      guard environment["AVATARS_BUCKET"] == nil,
        environment["SENT_IMAGES_BUCKET"] == nil,
        environment["AVATARS_DIRECTORY"] == runDirectory.appendingPathComponent("avatars").path,
        environment["SENT_IMAGES_DIRECTORY"] == runDirectory.appendingPathComponent("sent-images").path
      else {
        return "storage directories are not isolated to \(runDirectory.path)"
      }
      guard environment[runIDEnvironmentKey] == runID, !runID.isEmpty else {
        return "run ownership identifier is missing"
      }
      let releaseID = expectedReleaseID(for: runID)
      guard environment[releaseIDEnvironmentKey] == releaseID else {
        return "GNORIUM_RELEASE_ID does not match \(releaseID)"
      }
      guard environment["GOOGLE_CLIENT_SECRET"] == nil else {
        return "ambient GOOGLE_CLIENT_SECRET must not leak into web-tests"
      }
      switch identityProviders {
      case .none:
        for key in identityProviderEnvironmentKeys where environment[key] != nil {
          return "identity provider setting \(key) must not be set for .none fixture"
        }
      case .googleOnly:
        guard environment["GOOGLE_CLIENT_ID"] == fixtureGoogleClientID else {
          return "GOOGLE_CLIENT_ID must be pinned to \(fixtureGoogleClientID)"
        }
        for key in ["APPLE_CLIENT_ID", "APPLE_TEAM_ID", "APPLE_KEY_ID", "APPLE_PRIVATE_KEY"]
        where environment[key] != nil {
          return "ambient Apple setting \(key) must not leak into .googleOnly fixture"
        }
      case .googleAndApple:
        guard environment["GOOGLE_CLIENT_ID"] == fixtureGoogleClientID else {
          return "GOOGLE_CLIENT_ID must be pinned to \(fixtureGoogleClientID)"
        }
        for key in ["APPLE_CLIENT_ID", "APPLE_TEAM_ID", "APPLE_KEY_ID", "APPLE_PRIVATE_KEY"] {
          guard let value = environment[key], !value.isEmpty else {
            return "missing \(key) for .googleAndApple fixture"
          }
        }
      }
      return nil
    }

    /// KEY=VALUE lines, quotes stripped, comments and blanks skipped.
    static func dotenv(_ file: URL) -> [(String, String)] {
      guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
      var out: [(String, String)] = []
      for raw in text.split(whereSeparator: \.isNewline) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        if line.hasPrefix("export ") { line = String(line.dropFirst(7)) }
        guard let equals = line.firstIndex(of: "=") else { continue }
        let key = String(line[..<equals]).trimmingCharacters(in: .whitespaces)
        var value = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
          value = String(value.dropFirst().dropLast())
        }
        out.append((key, value))
      }
      return out
    }

    // MARK: - Processes

    /// Runs `binary` to the end; the reason it failed, or nil.
    private static func run(_ binary: URL, _ arguments: [String], environment: [String: String], log: URL) -> String? {
      let process = Process()
      process.executableURL = binary
      process.arguments = arguments
      process.currentDirectoryURL = webDirectory
      process.environment = environment
      FileManager.default.createFile(atPath: log.path, contents: nil)
      if let handle = try? FileHandle(forWritingTo: log) {
        handle.seekToEndOfFile()
        process.standardOutput = handle
        process.standardError = handle
      }
      do {
        try process.run()
      } catch {
        return "\(error)"
      }
      process.waitUntilExit()
      return process.terminationStatus == 0 ? nil : "\(arguments.joined(separator: " ")) exited \(process.terminationStatus)"
    }

    @discardableResult
    static func psql(_ url: String, _ sql: String) throws -> String {
      guard let path = TestAdmin.psqlPath else { throw WebTestError("psql was not found (set GNORIUM_PSQL).") }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = [url, "-v", "ON_ERROR_STOP=1", "-q", "-At", "-c", sql]
      let output = Pipe()
      let errors = Pipe()
      process.standardOutput = output
      process.standardError = errors
      try process.run()
      let (stdoutData, stderrData) = TestAdmin.drainPipes(output: output, errors: errors)
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        let message = String(data: stderrData, encoding: .utf8) ?? ""
        throw WebTestError("psql failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
      }
      return String(data: stdoutData, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Rewrites a PostgreSQL administrative URI to target `database`,
    /// preserving authority and credentials, setting path `"/\(database)"`,
    /// stripping all `dbname` query parameters, and validating the effective
    /// database name.
    static func replacingDatabase(of url: String, with database: String) throws -> String {
      let trimmedDatabase = database.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedDatabase.isEmpty,
        !trimmedDatabase.contains("/"),
        !trimmedDatabase.contains("?"),
        !trimmedDatabase.contains("#")
      else {
        throw WebTestError("Invalid replacement database name '\(database)'.")
      }
      let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
      guard var components = URLComponents(string: trimmedURL),
        let scheme = components.scheme?.lowercased(),
        scheme == "postgresql" || scheme == "postgres"
      else {
        throw WebTestError("Could not parse PostgreSQL URL '\(sanitizedURL(url))' for database replacement.")
      }
      components.path = "/\(trimmedDatabase)"
      if let items = components.queryItems {
        let filtered = items.filter { $0.name.lowercased() != "dbname" }
        components.queryItems = filtered.isEmpty ? nil : filtered
      }
      components.fragment = nil
      guard let replaced = components.string,
        WebTestServer.databaseName(of: replaced) == trimmedDatabase
      else {
        throw WebTestError("Replaced PostgreSQL URL did not resolve to effective database '\(trimmedDatabase)'.")
      }
      return replaced
    }

    enum ReadinessOutcome: Equatable, Sendable {
      case ready
      case processExited(Int32)
      case timedOut
    }

    enum PortLaunchAttempt<Value> {
      case ready(Value)
      case exitedBeforeReady(String)
      case timedOut(String)
      case fatal(String)
    }

    enum TrackedChildAttemptOutcome<Value> {
      case ready(Value)
      case exitedBeforeReady(String)
      case timedOut(String)
      case fatal(String)
    }

    enum PortLaunchOutcome<Value> {
      case ready(Value)
      case failed(String)
    }

    /// Executes one tracked child launch attempt in strict order:
    /// launch -> capture verified child identity -> persist durable run marker
    /// BEFORE polling readiness -> poll readiness -> clean up on any failure (`F23`).
    static func runTrackedChildAttempt<Child, Value>(
      launch: () throws -> Child,
      isRunning: (Child) -> Bool,
      captureRecord: (Child) -> ProcessRecord?,
      persistRecord: (ProcessRecord?) throws -> Void,
      pollReadiness: (Child, ProcessRecord) -> ReadinessOutcome,
      cleanupChild: (Child) -> Void,
      onReady: (Child, ProcessRecord) -> Value,
      exitDetail: (Int32) -> String,
      timeoutDetail: () -> String
    ) -> TrackedChildAttemptOutcome<Value> {
      let child: Child
      do {
        child = try launch()
      } catch {
        return .fatal("could not start child process: \(error)")
      }
      guard let record = captureRecord(child) else {
        let stillRunning = isRunning(child)
        cleanupChild(child)
        try? persistRecord(nil)
        if !stillRunning {
          return .exitedBeforeReady(exitDetail(-1))
        }
        return .fatal("could not verify launched child process identity before persisting run marker")
      }
      do {
        try persistRecord(record)
      } catch {
        cleanupChild(child)
        try? persistRecord(nil)
        return .fatal("could not persist run marker for child pid \(record.pid): \(error)")
      }
      switch pollReadiness(child, record) {
      case .ready:
        return .ready(onReady(child, record))
      case .processExited(let status):
        cleanupChild(child)
        try? persistRecord(nil)
        return .exitedBeforeReady(exitDetail(status))
      case .timedOut:
        cleanupChild(child)
        try? persistRecord(nil)
        return .timedOut(timeoutDetail())
      }
    }

    static func runWithPortRetry<Value>(
      maxAttempts: Int = 5,
      onRetry: (String) -> Void = { _ in },
      attempt: (Int) throws -> PortLaunchAttempt<Value>
    ) rethrows -> PortLaunchOutcome<Value> {
      precondition(maxAttempts >= 1)
      var lastDetail = ""
      for index in 1...maxAttempts {
        switch try attempt(index) {
        case .ready(let value):
          return .ready(value)
        case .exitedBeforeReady(let detail):
          lastDetail = detail
          if index < maxAttempts {
            onRetry(detail)
            continue
          }
          return .failed(detail)
        case .timedOut(let detail):
          return .failed(detail)
        case .fatal(let detail):
          return .failed(detail)
        }
      }
      return .failed(lastDetail)
    }

    /// Validates Gnorium's `/health` response against this run's pinned
    /// `GNORIUM_RELEASE_ID`, rejecting foreign servers and `503 SCHEMA_NOT_READY`.
    static func isExpectedServerHealthResponse(
      statusCode: Int,
      headers: [AnyHashable: Any],
      body: Data,
      expectedReleaseID: String
    ) -> Bool {
      guard statusCode == 200, !expectedReleaseID.isEmpty else { return false }
      guard let text = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
        text == "OK"
      else { return false }
      for (rawKey, rawValue) in headers {
        guard let key = rawKey as? String, key.caseInsensitiveCompare("X-Gnorium-Release") == .orderedSame else {
          continue
        }
        guard let value = rawValue as? String else { return false }
        return value.trimmingCharacters(in: .whitespacesAndNewlines) == expectedReleaseID
      }
      return false
    }

    /// Validates the private quotes service's `/health` JSON payload (`{"status": "ok"}`).
    static func isExpectedQuotesHealthResponse(statusCode: Int, body: Data) -> Bool {
      guard statusCode == 200 else { return false }
      struct QuotesHealth: Decodable {
        let status: String
      }
      guard let decoded = try? JSONDecoder().decode(QuotesHealth.self, from: body) else {
        return false
      }
      return decoded.status == "ok"
    }

    private static func cleanupFailedChild(_ process: Process) {
      if process.isRunning {
        process.terminate()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline {
          Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
          kill(process.processIdentifier, SIGKILL)
        }
      }
      process.waitUntilExit()
    }

    /// Polls `url` until `validate` confirms this run's service is serving,
    /// enforcing a single monotonic deadline across even trickling responses
    /// and cancelling both the retained task and session on expiry (`F25`).
    private static func waitUntilServing(
      _ url: URL,
      process: Process,
      token: String? = nil,
      timeout: Duration = .seconds(300),
      pollInterval: Duration = .milliseconds(250),
      requestTimeout: TimeInterval = 5,
      validate: @escaping @Sendable (Int, [AnyHashable: Any], Data) -> Bool
    ) -> ReadinessOutcome {
      waitUntilServing(
        url,
        isProcessRunning: { process.isRunning },
        terminationStatus: {
          process.waitUntilExit()
          return process.terminationStatus
        },
        token: token,
        timeout: timeout,
        pollInterval: pollInterval,
        requestTimeout: requestTimeout,
        validate: validate)
    }

    static func waitUntilServing(
      _ url: URL,
      isProcessRunning: () -> Bool,
      terminationStatus: () -> Int32,
      token: String? = nil,
      timeout: Duration = .seconds(300),
      pollInterval: Duration = .milliseconds(250),
      requestTimeout: TimeInterval = 5,
      validate: @escaping @Sendable (Int, [AnyHashable: Any], Data) -> Bool
    ) -> ReadinessOutcome {
      let deadline = ContinuousClock.now + timeout
      let totalSeconds = max(0.05, durationSeconds(timeout))
      let configuration = URLSessionConfiguration.ephemeral
      configuration.timeoutIntervalForRequest = min(requestTimeout, totalSeconds)
      configuration.timeoutIntervalForResource = totalSeconds
      configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      configuration.urlCache = nil
      configuration.httpCookieStorage = nil
      let session = URLSession(configuration: configuration)
      defer { session.invalidateAndCancel() }

      while true {
        guard isProcessRunning() else {
          return .processExited(terminationStatus())
        }
        let remainingBeforeRequest = deadline - ContinuousClock.now
        if remainingBeforeRequest <= .zero {
          return .timedOut
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = max(0.05, min(requestTimeout, durationSeconds(remainingBeforeRequest)))
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let done = DispatchSemaphore(value: 0)
        let answered = Answered()
        let task = session.dataTask(with: request) { data, response, _ in
          if let http = response as? HTTPURLResponse,
            validate(http.statusCode, http.allHeaderFields, data ?? Data())
          {
            answered.set()
          }
          done.signal()
        }
        task.resume()

        while true {
          if !isProcessRunning() {
            task.cancel()
            session.invalidateAndCancel()
            return .processExited(terminationStatus())
          }
          let remaining = deadline - ContinuousClock.now
          if remaining <= .zero {
            task.cancel()
            session.invalidateAndCancel()
            return .timedOut
          }
          let slice = min(remaining, .milliseconds(100))
          if done.wait(timeout: .now() + dispatchInterval(for: slice)) == .success {
            break
          }
        }

        guard isProcessRunning() else {
          return .processExited(terminationStatus())
        }
        if answered.value { return .ready }
        let remainingAfterAttempt = deadline - ContinuousClock.now
        if remainingAfterAttempt <= .zero {
          return .timedOut
        }
        Thread.sleep(forTimeInterval: durationSeconds(min(pollInterval, remainingAfterAttempt)))
      }
    }

    private static func durationSeconds(_ duration: Duration) -> TimeInterval {
      let (seconds, attoseconds) = duration.components
      return Double(seconds) + Double(attoseconds) / 1e18
    }

    private static func dispatchInterval(for duration: Duration) -> DispatchTimeInterval {
      let clamped = max(.zero, duration)
      let (seconds, attoseconds) = clamped.components
      let millis = seconds.multipliedReportingOverflow(by: 1000)
      if millis.overflow { return .seconds(3600) }
      let extraMillis = attoseconds / 1_000_000_000_000_000
      let total = millis.partialValue.addingReportingOverflow(extraMillis)
      if total.overflow { return .seconds(3600) }
      let capped = min(Int64(3_600_000), max(1, total.partialValue))
      return .milliseconds(Int(capped))
    }

    private final class Answered: @unchecked Sendable {
      private let lock = NSLock()
      private var answered = false
      func set() { lock.withLock { answered = true } }
      var value: Bool { lock.withLock { answered } }
    }

    static func freePort(
      attempts: Int = 5,
      allocate: () -> UInt16? = allocateLoopbackPort
    ) throws -> UInt16 {
      for _ in 0..<max(1, attempts) {
        if let port = allocate(), port != 0, port != 8080 {
          return port
        }
      }
      throw WebTestError("Could not bind an ephemeral loopback port for the run's server.")
    }

    private static func allocateLoopbackPort() -> UInt16? {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      guard fd >= 0 else { return nil }
      defer { close(fd) }
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = 0
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let ok = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
          bind(fd, socketAddress, length) == 0 && getsockname(fd, socketAddress, &length) == 0
        }
      }
      guard ok else { return nil }
      return UInt16(bigEndian: address.sin_port)
    }

    // MARK: - Ending

    /// Stops the server and drops the database, once, at exit or on a signal.
    private static func installStop() {
      atexit { WebTestServer.Harness.stop() }
      for number in [SIGINT, SIGTERM, SIGHUP] {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler {
          WebTestServer.Harness.stop()
          exit(128 + number)
        }
        source.resume()
        signalLock.withLock { signalSources.append(source) }
      }
    }

    static func stop() {
      lifecycle.runShutdown { processes, name, marker, served in
        for process in processes where process.isRunning {
          process.terminate()
          let deadline = Date().addingTimeInterval(10)
          while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
          if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        guard let name else { return }
        if ProcessInfo.processInfo.environment["GNORIUM_WEB_TESTS_KEEP"] == "1" {
          try? writeKeepMarker(name: name)
          if let marker {
            try? record(
              name: name,
              marker: RunMarker(
                runID: marker.runID, databaseName: marker.databaseName, databaseCreated: marker.databaseCreated,
                hostName: marker.hostName, clusterEndpoint: marker.clusterEndpoint, runDirectory: marker.runDirectory,
                ownerPID: marker.ownerPID, ownerStartTime: marker.ownerStartTime, retained: true,
                server: marker.server, quotes: marker.quotes))
          }
          FileHandle.standardError.write(Data("web-tests: kept the run's database \(name)\n".utf8))
          return
        }
        let dropped = drop(name)
        // A run that served AND dropped cleanly: its folder (log, avatars,
        // mail sink) goes too. If the drop failed, keep the folder and marker intact.
        if dropped && served {
          try? FileManager.default.removeItem(at: stateDirectory.appendingPathComponent(name))
        }
      }
    }

    /// Drops `name` and removes its ownership markers ONLY when the SQL drop
    /// succeeds; preserves markers when the drop fails.
    @discardableResult
    private static func drop(_ name: String) -> Bool {
      guard isValidGeneratedDatabaseName(name) != nil, name != devDatabase else { return false }
      do {
        try psql(adminURL, "DROP DATABASE IF EXISTS \"\(name)\" WITH (FORCE);")
      } catch {
        FileHandle.standardError.write(
          Data("web-tests: failed to drop database \(name); preserving ownership marker: \(error)\n".utf8))
        return false
      }
      removeMarkers(in: stateDirectory.appendingPathComponent(name))
      return true
    }

    private static func removeMarkers(in folder: URL) {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(markerFilename))
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(legacyPIDFilename))
    }

    private static func writeKeepMarker(name: String) throws {
      let file = stateDirectory.appendingPathComponent(name).appendingPathComponent(keepMarkerFilename)
      try Data("GNORIUM_WEB_TESTS_KEEP=1\n".utf8).write(to: file, options: .atomic)
    }

    /// Persists the ownership record a later run verifies before signalling or
    /// dropping, throwing on failure so startup never proceeds with an unmarked
    /// database or unrecorded live child (`F23`, `F24`).
    private static func record(name: String, marker: RunMarker) throws {
      let file = stateDirectory.appendingPathComponent(name).appendingPathComponent(markerFilename)
      let data = try JSONEncoder().encode(marker)
      try data.write(to: file, options: .atomic)
    }

    private static func makeProcessRecord(
      pid: Int32, runDirectory: String, runID: String, commandTokens: [String]
    ) -> ProcessRecord? {
      guard let startTime = processStartTime(pid: pid), !startTime.isEmpty else { return nil }
      return ProcessRecord(
        pid: pid, startTime: startTime, runDirectory: runDirectory, runID: runID,
        commandTokens: commandTokens)
    }

    static func canonicalPath(_ url: URL) -> String {
      url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Strict parser for harness-generated database names:
    /// `gnorium_webtests_<positive_pid>_<8_lowercase_hex_chars>`.
    static func isValidGeneratedDatabaseName(_ name: String) -> (ownerPID: Int32, hexSuffix: String)? {
      let prefix = "gnorium_webtests_"
      guard name.hasPrefix(prefix), name.lowercased() != devDatabase else { return nil }
      let suffix = name.dropFirst(prefix.count)
      let parts = suffix.split(separator: "_", omittingEmptySubsequences: false)
      guard parts.count == 2 else { return nil }
      let pidPart = parts[0]
      let hexPart = parts[1]
      guard !pidPart.isEmpty, pidPart.allSatisfy({ $0.isASCII && $0.isNumber }),
        let pid = Int32(pidPart), pid > 0
      else { return nil }
      guard hexPart.count == 8,
        hexPart.unicodeScalars.allSatisfy({
          ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
        })
      else { return nil }
      return (pid, String(hexPart))
    }

    /// Pure fail-closed decision for whether `sweepStale` may drop a database.
    /// Every condition—exact generated name, persisted creation marker, matching
    /// run directory/host/cluster/owner PID, absence of retention marker, and
    /// non-alive (or proven reused) owner PID—must hold before deletion.
    static func evaluateStaleDatabase(
      name: String,
      canonicalRunDirectory: String,
      marker: RunMarker?,
      hasKeepMarkerFile: Bool,
      currentHostName: String,
      currentClusterEndpoint: String,
      isOwnerAlive: (Int32) -> Bool,
      currentOwnerStartTime: (Int32) -> String?
    ) -> SweepDecision {
      guard let parsed = isValidGeneratedDatabaseName(name) else {
        return .skip(.invalidDatabaseName)
      }
      guard let marker else {
        return .skip(.missingMarker)
      }
      guard marker.databaseCreated else {
        return .skip(.unverifiedCreation)
      }
      guard marker.databaseName == name else {
        return .skip(.mismatchedDatabaseName)
      }
      guard !marker.runID.isEmpty, marker.runDirectory == canonicalRunDirectory else {
        return .skip(.mismatchedRunDirectory)
      }
      guard marker.ownerPID == parsed.ownerPID else {
        return .skip(.mismatchedOwnerPID)
      }
      guard !currentHostName.isEmpty, marker.hostName == currentHostName else {
        return .skip(.mismatchedHost)
      }
      guard !currentClusterEndpoint.isEmpty, marker.clusterEndpoint == currentClusterEndpoint else {
        return .skip(.mismatchedCluster)
      }
      guard !marker.retained && !hasKeepMarkerFile else {
        return .skip(.retained)
      }
      if isOwnerAlive(parsed.ownerPID) {
        if let recordedOwnerStart = marker.ownerStartTime,
          !recordedOwnerStart.isEmpty,
          let liveStart = currentOwnerStartTime(parsed.ownerPID),
          !liveStart.isEmpty,
          liveStart != recordedOwnerStart
        {
          // Owner PID was reused after the original test process exited.
        } else {
          return .skip(.ownerStillAlive)
        }
      }
      return .drop(marker)
    }

    /// Executes stale-run sweeping using injected dependencies so every
    /// ownership and drop-failure invariant can be verified without live DDL.
    @discardableResult
    static func runSweepStale(
      databaseNames: [String],
      canonicalRunDirectory: (String) -> String,
      readMarker: (String) -> RunMarker?,
      hasKeepMarkerFile: (String) -> Bool,
      currentHostName: String,
      currentClusterEndpoint: String,
      isOwnerAlive: (Int32) -> Bool,
      currentOwnerStartTime: (Int32) -> String?,
      terminateProcess: (ProcessRecord) -> Void,
      dropDatabase: (String) -> Bool,
      removeMarkers: (String) -> Void
    ) -> (dropped: [String], kept: Set<String>) {
      var dropped: [String] = []
      var kept: Set<String> = []
      for name in databaseNames {
        let decision = evaluateStaleDatabase(
          name: name,
          canonicalRunDirectory: canonicalRunDirectory(name),
          marker: readMarker(name),
          hasKeepMarkerFile: hasKeepMarkerFile(name),
          currentHostName: currentHostName,
          currentClusterEndpoint: currentClusterEndpoint,
          isOwnerAlive: isOwnerAlive,
          currentOwnerStartTime: currentOwnerStartTime)
        switch decision {
        case .skip:
          kept.insert(name)
        case .drop(let marker):
          if let serverRecord = marker.server {
            terminateProcess(serverRecord)
          }
          if let quotesRecord = marker.quotes {
            terminateProcess(quotesRecord)
          }
          if dropDatabase(name) {
            removeMarkers(name)
            dropped.append(name)
          } else {
            // Drop failed: preserve ownership markers and folder for future retry.
            kept.insert(name)
          }
        }
      }
      return (dropped, kept)
    }

    /// Every run database whose test process is gone: ONLY dropped when its
    /// exact generated name, ownership marker, host, cluster, non-alive owner
    /// PID, and absence of a keep retention marker are ALL verified.
    private static func sweepStale(clusterEndpoint: String) {
      guard
        let names = try? psql(
          adminURL, "SELECT datname FROM pg_database WHERE datname LIKE 'gnorium\\_webtests\\_%' ORDER BY 1;")
      else { return }
      let databaseNames = names.split(whereSeparator: \.isNewline).map(String.init)
      let (_, kept) = runSweepStale(
        databaseNames: databaseNames,
        canonicalRunDirectory: { canonicalPath(stateDirectory.appendingPathComponent($0)) },
        readMarker: { readMarker(in: stateDirectory.appendingPathComponent($0)) },
        hasKeepMarkerFile: {
          FileManager.default.fileExists(
            atPath: stateDirectory.appendingPathComponent($0).appendingPathComponent(keepMarkerFilename).path)
        },
        currentHostName: currentHostName,
        currentClusterEndpoint: clusterEndpoint,
        isOwnerAlive: { pid in kill(pid, 0) == 0 || errno == EPERM },
        currentOwnerStartTime: { processStartTime(pid: $0) },
        terminateProcess: { terminateIfOwned($0) },
        dropDatabase: { name in
          do {
            try psql(adminURL, "DROP DATABASE IF EXISTS \"\(name)\" WITH (FORCE);")
            return true
          } catch {
            FileHandle.standardError.write(
              Data("web-tests: sweep failed to drop \(name); preserving ownership marker: \(error)\n".utf8))
            return false
          }
        },
        removeMarkers: { removeMarkers(in: stateDirectory.appendingPathComponent($0)) })
      let dayAgo = Date().addingTimeInterval(-86_400)
      for folder in (try? FileManager.default.contentsOfDirectory(
        at: stateDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
      where folder.lastPathComponent.hasPrefix("gnorium_webtests_") && !kept.contains(folder.lastPathComponent) {
        let hasKeep = FileManager.default.fileExists(
          atPath: folder.appendingPathComponent(keepMarkerFilename).path)
        let hasMarker = FileManager.default.fileExists(
          atPath: folder.appendingPathComponent(markerFilename).path)
        if hasKeep || hasMarker { continue }
        let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, modified < dayAgo { try? FileManager.default.removeItem(at: folder) }
      }
    }

    private static func readMarker(in folder: URL) -> RunMarker? {
      let file = folder.appendingPathComponent(markerFilename)
      guard let data = try? Data(contentsOf: file) else { return nil }
      return try? JSONDecoder().decode(RunMarker.self, from: data)
    }

    /// Verifies ownership immediately before `SIGTERM`, during the grace
    /// window, and immediately before `SIGKILL`; skips termination whenever
    /// ownership cannot be established.
    private static func terminateIfOwned(_ record: ProcessRecord) {
      guard matchesOwnership(record: record, snapshot: inspectProcess(record.pid)) else { return }
      kill(record.pid, SIGTERM)
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline, kill(record.pid, 0) == 0 {
        guard matchesOwnership(record: record, snapshot: inspectProcess(record.pid)) else { return }
        Thread.sleep(forTimeInterval: 0.1)
      }
      if kill(record.pid, 0) == 0, matchesOwnership(record: record, snapshot: inspectProcess(record.pid)) {
        kill(record.pid, SIGKILL)
      }
    }

    /// Pure ownership check comparing a persisted process record against a
    /// live process snapshot.
    static func matchesOwnership(record: ProcessRecord, snapshot: ProcessSnapshot?) -> Bool {
      guard let snapshot else { return false }
      guard !record.startTime.isEmpty,
        !record.runDirectory.isEmpty,
        !record.runID.isEmpty,
        !record.commandTokens.isEmpty
      else { return false }
      guard snapshot.startTime == record.startTime else { return false }
      guard snapshot.workingDirectory == record.runDirectory else { return false }
      guard record.commandTokens.allSatisfy({ snapshot.command.contains($0) }) else { return false }
      guard let envCommand = snapshot.environmentCommand else { return false }
      let expectedToken = Substring("\(runIDEnvironmentKey)=\(record.runID)")
      return envCommand.split(whereSeparator: \.isWhitespace).contains(expectedToken)
    }

    private static func inspectProcess(_ pid: Int32) -> ProcessSnapshot? {
      guard let startTime = processStartTime(pid: pid), !startTime.isEmpty else { return nil }
      guard let command = runTool("/bin/ps", ["-p", "\(pid)", "-o", "command="], environment: psEnvironment),
        !command.isEmpty
      else { return nil }
      let envCommand = runTool("/bin/ps", ["eww", "-p", "\(pid)", "-o", "command="], environment: psEnvironment)
      let cwd = processWorkingDirectory(pid: pid)
      return ProcessSnapshot(
        startTime: startTime, command: command, environmentCommand: envCommand, workingDirectory: cwd)
    }

    private static let psEnvironment: [String: String] = ["LC_ALL": "C", "TZ": "UTC", "PATH": "/usr/bin:/bin"]

    private static func processStartTime(pid: Int32) -> String? {
      guard let output = runTool("/bin/ps", ["-p", "\(pid)", "-o", "lstart="], environment: psEnvironment) else {
        return nil
      }
      let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }

    private static func processWorkingDirectory(pid: Int32) -> String? {
      guard let output = runTool("/usr/sbin/lsof", ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"], environment: psEnvironment)
      else { return nil }
      for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("n") {
        let raw = String(line.dropFirst())
        if !raw.isEmpty {
          return canonicalPath(URL(fileURLWithPath: raw))
        }
      }
      return nil
    }

    private static func runTool(_ path: String, _ arguments: [String], environment: [String: String]) -> String? {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = arguments
      process.environment = environment
      let output = Pipe()
      let errors = Pipe()
      process.standardOutput = output
      process.standardError = errors
      guard (try? process.run()) != nil else { return nil }
      let (stdoutData, _) = TestAdmin.drainPipes(output: output, errors: errors)
      process.waitUntilExit()
      guard process.terminationStatus == 0 else { return nil }
      return String(data: stdoutData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func randomHex(_ bytes: Int) -> String {
      (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }
  }
}
