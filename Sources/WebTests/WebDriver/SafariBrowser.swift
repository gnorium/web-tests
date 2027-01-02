import Foundation

/// Safari, driven through the `safaridriver` that ships with macOS, over W3C
/// WebDriver (classic).
///
/// What Safari cannot do, and how this backend meets it:
/// - No headless mode: each session opens a real, automation-only Safari
///   window (striped address bar) that ignores the user's own browsing.
/// - One session at a time: contexts queue for it, so Safari tests run one
///   after another even when the suite runs in parallel.
/// - No touch or mobile emulation: a touch viewport is refused with an
///   `EngineLimitation`; `Viewport.narrow` gives the 375-wide layout with a
///   mouse. A real phone needs the iOS Simulator, a later backend.
/// - No console or network events: a capture script is injected after each
///   navigation (errors thrown while the document first loads are missed),
///   `fetch` is wrapped to see HTTP statuses, and failed subresources are
///   caught by their `error` events.
public final class SafariBrowser: BrowserDriver, @unchecked Sendable {
  public let engine = BrowserEngine.safari
  public let capabilities = DriverCapabilities(
    touchEmulation: false, earlyErrorCapture: false, responseStatuses: false, parallelContexts: false,
    networkIdleDetection: false)

  let client: WebDriverClient
  private let process: Process?
  private let mockProcessRunning: (@Sendable () -> Bool)?
  /// Safari allows one automation session, so one context at a time.
  let gate = AsyncGate()
  private let closed = Locked(false)
  private let invalidated = Locked(false)

  private var processIsRunning: Bool {
    if let mockProcessRunning { return mockProcessRunning() }
    return process?.isRunning ?? false
  }

  public var isHealthy: Bool {
    !closed.current && !invalidated.current && processIsRunning
  }

  /// Marks this browser unhealthy after an unrecoverable session-disposal
  /// failure so the pool evicts it and subsequent tests launch a fresh
  /// `safaridriver`.
  func invalidate(reason: String) {
    let first = invalidated.withLock { flag -> Bool in
      guard !flag else { return false }
      flag = true
      return true
    }
    if first {
      FileHandle.standardError.write(
        Data("web-tests: invalidating Safari browser: \(reason)\n".utf8))
    }
  }

  /// The one-time setup Safari needs before it can be automated.
  public static let setupHelp = """
    Safari's remote automation is off. Once, as an administrator: run `sudo safaridriver --enable`, \
    then in Safari open Settings → Advanced, tick "Show features for web developers", and in the \
    Develop menu tick "Allow Remote Automation". Quit Safari fully afterwards: a Safari that was \
    already running when automation was enabled times out when asked for a session.
    """

  public static let driverPath = "/usr/bin/safaridriver"

  /// Starts safaridriver on a free port.
  public static func launch() async throws -> SafariBrowser {
    guard FileManager.default.isExecutableFile(atPath: driverPath) else {
      throw BrowserUnavailable(engine: .safari, reason: "\(driverPath) is missing; Safari automation needs macOS.")
    }
    let port = try freePort()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: driverPath)
    process.arguments = ["--port", "\(port)"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let launchCleanupToken = ExitCleanup.registerLaunch(process: process)

    let client = WebDriverClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!)
    let deadline = Deadline(.seconds(10))
    do {
      while true {
        if let status = try? await client.command("GET", "status", timeout: 2), status["ready"].bool == true { break }
        if !process.isRunning || deadline.hasPassed {
          throw BrowserUnavailable(engine: .safari, reason: "safaridriver did not start. \(setupHelp)")
        }
        try await Task.sleep(for: .milliseconds(100))
      }
    } catch {
      ExitCleanup.unregisterLaunch(launchCleanupToken)
      client.close()
      if process.isRunning {
        process.terminate()
        let end = Date().addingTimeInterval(2)
        while process.isRunning && Date() < end { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
      throw error
    }
    let browser = SafariBrowser(client: client, process: process)
    ExitCleanup.register(browser)
    ExitCleanup.unregisterLaunch(launchCleanupToken)
    return browser
  }

  init(
    client: WebDriverClient,
    process: Process? = nil,
    isProcessRunning: (@Sendable () -> Bool)? = nil
  ) {
    self.client = client
    self.process = process
    let fallbackRunning: (@Sendable () -> Bool)? = process == nil ? { @Sendable in true } : nil
    self.mockProcessRunning = isProcessRunning ?? fallbackRunning
  }

  public func newContext() async throws -> any ContextDriver {
    try await gate.acquire()
    do {
      try Task.checkCancellation()
      guard isHealthy else {
        throw WebTestError("The Safari browser is closed or unhealthy.")
      }
      let created = try await client.command(
        "POST", "session",
        ["capabilities": ["alwaysMatch": ["browserName": "safari", "pageLoadStrategy": "normal"]]],
        timeout: 90)
      guard let sessionID = created["sessionId"].string else {
        throw WebTestError("safaridriver created a session without an id.")
      }
      let context = SafariContext(browser: self, sessionID: sessionID)
      do {
        try Task.checkCancellation()
        try await context.configure()
        try Task.checkCancellation()
      } catch {
        await Task.detached { [context] in
          await context.disposeAfterConfigurationFailure()
        }.value
        throw error
      }
      return context
    } catch let error as WebDriverError where error.error == "session not created" {
      gate.release()
      throw BrowserUnavailable(engine: .safari, reason: "\(error.message) \(Self.setupHelp)")
    } catch {
      gate.release()
      throw error
    }
  }

  public func close() async {
    closeSynchronously()
  }

  func closeSynchronously() {
    let shouldClose = closed.withLock { closed in
      defer { closed = true }
      return !closed
    }
    ExitCleanup.unregister(self)
    client.close()
    gate.close()
    guard shouldClose else { return }
    if let process, process.isRunning {
      process.terminate()
      let deadline = Date().addingTimeInterval(3)
      while process.isRunning && Date() < deadline { usleep(20_000) }
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
  }

  /// A TCP port nothing listens on: bind port 0, read what the kernel gave,
  /// close.
  private static func freePort() throws -> Int {
    let socketFD = socket(AF_INET, SOCK_STREAM, 0)
    guard socketFD >= 0 else { throw WebTestError("Could not open a socket to find a free port.") }
    defer { Darwin.close(socketFD) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(socketFD, $0, length) == 0 && getsockname(socketFD, $0, &length) == 0
      }
    }
    guard bound else { throw WebTestError("Could not bind a socket to find a free port.") }
    return Int(UInt16(bigEndian: address.sin_port))
  }
}

/// Abstraction over a Safari WebDriver session's command transport so
/// `SafariPage` can be unit-tested without launching `safaridriver` or Safari.
protocol SafariSessionTransport: AnyObject, Sendable {
  func command(_ method: String, _ path: String, _ body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue
}

extension SafariSessionTransport {
  func command(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: TimeInterval = 120) async throws -> JSONValue {
    try await command(method, path, body, timeout: timeout)
  }
}

/// A Safari context is a whole WebDriver session with its one window: a
/// fresh session is Safari's only isolated profile.
final class SafariContext: ContextDriver, SafariSessionTransport, @unchecked Sendable {
  private struct State {
    var page: SafariPage?
    var closed = false
    var disposalFailed = false
  }

  let browser: SafariBrowser
  let sessionID: String
  private let state = Locked(State())

  var disposalFailed: Bool {
    state.withLock { $0.disposalFailed }
  }

  init(browser: SafariBrowser, sessionID: String) {
    self.browser = browser
    self.sessionID = sessionID
  }

  func command(_ method: String, _ path: String, _ body: JSONValue? = nil, timeout: TimeInterval = 120) async throws -> JSONValue {
    let suffix = path.isEmpty ? "" : "/\(path)"
    return try await browser.client.command(method, "session/\(sessionID)\(suffix)", body, timeout: timeout)
  }

  func configure() async throws {
    _ = try await command("POST", "timeouts", ["script": 60_000, "pageLoad": 60_000, "implicit": 0])
  }

  func newPage() async throws -> any PageDriver {
    try state.withLock { state in
      if state.closed {
        throw WebTestError("The Safari context is closed.")
      }
      if state.page != nil {
        throw EngineLimitation(engine: .safari, reason: "a Safari context holds one page (its session's window).")
      }
      let created = SafariPage(context: self)
      state.page = created
      return created
    }
  }

  func addCookies(_ cookies: [Cookie]) async throws {
    // WebDriver sets cookies only for the document showing, so visit each
    // cookie's origin first.
    for cookie in cookies {
      guard var components = URLComponents(url: cookie.url, resolvingAgainstBaseURL: false) else { continue }
      components.path = "/"
      components.query = nil
      _ = try await command("POST", "url", ["url": .string(components.url!.absoluteString)])
      _ = try await command(
        "POST", "cookie",
        [
          "cookie": [
            "name": .string(cookie.name), "value": .string(cookie.value), "path": "/",
            "httpOnly": .bool(cookie.httpOnly), "secure": .bool(cookie.secure),
          ]
        ])
    }
    if let existing = state.withLock({ $0.page }) {
      _ = try await existing.drainDiagnostics()
    }
  }

  /// Disposes the newly created session after `configure()` fails or is
  /// cancelled, recording disposal failure and invalidating the browser before
  /// `newContext()` releases `browser.gate`.
  func disposeAfterConfigurationFailure() async {
    let shouldDispose = state.withLock { state -> Bool in
      guard !state.closed else { return false }
      state.closed = true
      state.page = nil
      return true
    }
    guard shouldDispose else { return }
    await deleteSession(reasonPrefix: "failed to delete Safari session after configuration error")
  }

  func close() async {
    let shouldClose = state.withLock { state -> Bool in
      guard !state.closed else { return false }
      state.closed = true
      state.page = nil
      return true
    }
    guard shouldClose else { return }
    await Task.detached { [self] in
      defer { self.browser.gate.release() }
      await self.deleteSession(reasonPrefix: "failed to delete Safari session")
    }.value
  }

  private func deleteSession(reasonPrefix: String) async {
    guard browser.isHealthy else { return }
    do {
      _ = try await command("DELETE", "", timeout: 10)
    } catch let error as WebDriverError where error.error == "invalid session id" {
      return
    } catch {
      state.withLock { $0.disposalFailed = true }
      browser.invalidate(reason: "\(reasonPrefix) \(sessionID): \(error)")
    }
  }
}
