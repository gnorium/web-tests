import Foundation

/// Abstraction over `ChromeBrowser`'s CDP transport so `ChromePage` can be
/// unit-tested with synthetic CDP events without spawning Chrome.
protocol ChromeSession: AnyObject, Sendable {
  var isHealthy: Bool { get }
  var userAgent: String { get }
  func send(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue
  func sendUncanceled(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue
  func addListener(sessionID: String?, _ listener: @escaping CDPConnection.Listener)
  func removeListeners(sessionID: String?)
}

/// Google Chrome, launched from its installed app with a throwaway profile
/// and driven over the Chrome DevTools Protocol.
public final class ChromeBrowser: BrowserDriver, ChromeSession, @unchecked Sendable {
  public let engine = BrowserEngine.chrome
  public let capabilities = DriverCapabilities(
    touchEmulation: true, earlyErrorCapture: true, responseStatuses: true, parallelContexts: true,
    networkIdleDetection: true)

  let connection: CDPConnection
  private let process: Process?
  private let profileDirectory: URL?
  private let mockProcessRunning: (@Sendable () -> Bool)?
  let createCommandTimeout: Duration
  let disposalRetryDelay: Duration
  /// The browser's own user agent, restored when a context leaves a phone
  /// viewport.
  let userAgent: String
  private let closed = Locked(false)
  private let invalidated = Locked(false)
  private let cleanupLock = NSLock()

  private var processIsRunning: Bool {
    if let mockProcessRunning { return mockProcessRunning() }
    return process?.isRunning ?? false
  }

  public var isHealthy: Bool {
    !closed.current && !invalidated.current && processIsRunning && !connection.isClosed
  }

  /// Marks this browser unhealthy after an unrecoverable context-disposal
  /// failure so the pool evicts it and subsequent tests launch a fresh Chrome.
  func invalidate(reason: String) {
    let first = invalidated.withLock { flag -> Bool in
      guard !flag else { return false }
      flag = true
      return true
    }
    if first {
      FileHandle.standardError.write(
        Data("web-tests: invalidating Chrome browser: \(reason)\n".utf8))
    }
  }

  /// The places Chrome is installed, in the order they are tried.
  public static let defaultExecutablePaths = [
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "\(NSHomeDirectory())/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  ]

  /// Chrome's headless shell, newest first: Chrome for Testing's (as
  /// Puppeteer installs it), then Playwright's build of it.
  ///
  /// Headless runs prefer it to the app. Every launch of Google Chrome.app
  /// clones the app bundle into the temporary folder
  /// (`X/com.google.Chrome.code_sign_clone`) and removes the clone only when
  /// Chrome quits on its own: a run that ends in a signal leaves a full copy
  /// of Chrome behind. The shell is a bare binary and makes no clone.
  public static func headlessShellPaths() -> [String] {
    let fileManager = FileManager.default
    let home = NSHomeDirectory()
    let roots = [
      ("\(home)/.cache/puppeteer/chrome-headless-shell", ""),
      ("\(home)/Library/Caches/ms-playwright", "chromium_headless_shell-"),
    ]
    return roots.flatMap { root, prefix -> [String] in
      let versions = ((try? fileManager.contentsOfDirectory(atPath: root)) ?? [])
        .filter { prefix.isEmpty || $0.hasPrefix(prefix) }
        .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
      return versions.flatMap { version -> [String] in
        let directory = "\(root)/\(version)"
        return ((try? fileManager.contentsOfDirectory(atPath: directory)) ?? [])
          .filter { $0.hasPrefix("chrome-headless-shell-") }
          .map { "\(directory)/\($0)/chrome-headless-shell" }
      }
    }
  }

  /// Launches Chrome.
  ///
  /// - Parameters:
  ///   - executablePath: The Chrome binary; when nil, the headless shell
  ///     for a headless run if one is installed, else the installed app.
  ///   - headless: Run without a window. The app runs as `--headless=new`;
  ///     the headless shell has no window to hide.
  public static func launch(executablePath: String? = nil, headless: Bool = true) async throws -> ChromeBrowser {
    let fileManager = FileManager.default
    let candidates = [executablePath].compactMap { $0 } + (headless ? headlessShellPaths() : []) + defaultExecutablePaths
    guard let executable = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) }) else {
      throw BrowserUnavailable(
        engine: .chrome, reason: "Google Chrome is not installed in /Applications (set WEB_TESTS_CHROME to its binary).")
    }

    let profile = fileManager.temporaryDirectory.appendingPathComponent("web-tests-chrome-\(UUID().uuidString)")
    try fileManager.createDirectory(at: profile, withIntermediateDirectories: true)

    var arguments = [
      "--remote-debugging-port=0",
      "--user-data-dir=\(profile.path)",
      "--no-first-run",
      "--no-default-browser-check",
      // Keep the Mac keychain out of it: no prompt, no stored secrets.
      "--use-mock-keychain",
      "--password-store=basic",
      "--disable-background-networking",
      "--disable-component-update",
      "--disable-default-apps",
      "--disable-extensions",
      "--disable-sync",
      "--disable-features=Translate,MediaRouter,OptimizationHints,AutofillServerCommunication,kMacAppCodeSignClone",
      // A context's page is never "in the background": timers, animation
      // frames and hydration run as in a front tab.
      "--disable-background-timer-throttling",
      "--disable-backgrounding-occluded-windows",
      "--disable-renderer-backgrounding",
      "--mute-audio",
      "--window-size=1400,900",
    ]
    let isHeadlessShell = URL(fileURLWithPath: executable).lastPathComponent == "chrome-headless-shell"
    if headless && !isHeadlessShell { arguments.append("--headless=new") }
    arguments.append("about:blank")

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      try? fileManager.removeItem(at: profile)
      throw BrowserUnavailable(engine: .chrome, reason: "Chrome would not start: \(error.localizedDescription)")
    }
    let launchCleanupToken = ExitCleanup.registerLaunch(process: process, profileDirectory: profile)

    func cleanupLaunch(_ connection: CDPConnection? = nil) {
      ExitCleanup.unregisterLaunch(launchCleanupToken)
      connection?.close()
      if process.isRunning {
        process.terminate()
        let end = Date().addingTimeInterval(2)
        while process.isRunning && Date() < end { usleep(20_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
      try? fileManager.removeItem(at: profile)
    }

    // Chrome writes the port it chose, and the browser endpoint's path, to
    // DevToolsActivePort in the profile once it listens.
    let portFile = profile.appendingPathComponent("DevToolsActivePort")
    let deadline = Deadline(.seconds(30))
    var endpoint: URL?
    do {
      while endpoint == nil {
        if let text = try? String(contentsOf: portFile, encoding: .utf8) {
          let lines = text.split(separator: "\n").map(String.init)
          if lines.count >= 2, let port = Int(lines[0]) {
            endpoint = URL(string: "ws://127.0.0.1:\(port)\(lines[1])")
          }
        }
        if endpoint != nil { break }
        if !process.isRunning || deadline.hasPassed {
          throw BrowserUnavailable(engine: .chrome, reason: "Chrome started but never opened its DevTools port.")
        }
        try await Task.sleep(for: .milliseconds(50))
      }
    } catch {
      cleanupLaunch()
      throw error
    }

    let connection = CDPConnection(url: endpoint!)
    let version: JSONValue
    do {
      version = try await connection.send("Browser.getVersion")
    } catch {
      cleanupLaunch(connection)
      throw error
    }
    let browser = ChromeBrowser(
      connection: connection, process: process, profileDirectory: profile,
      userAgent: version["userAgent"].string ?? "")
    ExitCleanup.register(browser)
    ExitCleanup.unregisterLaunch(launchCleanupToken)
    return browser
  }

  private init(connection: CDPConnection, process: Process, profileDirectory: URL, userAgent: String) {
    self.connection = connection
    self.process = process
    self.profileDirectory = profileDirectory
    self.mockProcessRunning = nil
    self.createCommandTimeout = .seconds(30)
    self.disposalRetryDelay = .milliseconds(100)
    self.userAgent = userAgent
  }

  /// Creates a `ChromeBrowser` backed by an in-memory `CDPConnection` for
  /// deterministic driver unit tests without spawning Chrome.
  init(
    connection: CDPConnection,
    process: Process? = nil,
    profileDirectory: URL? = nil,
    userAgent: String = "MockChrome/1.0",
    createCommandTimeout: Duration = .seconds(30),
    disposalRetryDelay: Duration = .milliseconds(100),
    isProcessRunning: (@Sendable () -> Bool)? = nil
  ) {
    self.connection = connection
    self.process = process
    self.profileDirectory = profileDirectory
    let fallbackRunning: (@Sendable () -> Bool)? = process == nil ? { @Sendable in true } : nil
    self.mockProcessRunning = isProcessRunning ?? fallbackRunning
    self.createCommandTimeout = createCommandTimeout
    self.disposalRetryDelay = disposalRetryDelay
    self.userAgent = userAgent
  }

  public func newContext() async throws -> any ContextDriver {
    try Task.checkCancellation()
    let connection = self.connection
    let result = try await connection.sendUncanceled(
      "Target.createBrowserContext", ["disposeOnDetach": true], timeout: createCommandTimeout,
      onLateSuccess: { [weak self] value in
        guard let lateID = value["browserContextId"].string, !connection.isClosed else { return }
        Task.detached {
          do {
            _ = try await connection.send(
              "Target.disposeBrowserContext", ["browserContextId": .string(lateID)], timeout: .seconds(5))
          } catch let error as CDPError where error.message.contains("Failed to find context") {
            return
          } catch {
            self?.invalidate(reason: "failed to dispose late Chrome browser context \(lateID): \(error)")
          }
        }
      },
      lateHandlerRetention: .untilClosed)
    guard let id = result["browserContextId"].string else {
      throw WebTestError("Chrome created a browser context without an id.")
    }
    let context = ChromeContext(browser: self, contextID: id)
    if Task.isCancelled {
      await context.close()
      throw CancellationError()
    }
    return context
  }

  /// Active browser context IDs reported by Chrome (`Target.getBrowserContexts`).
  public func browserContextIDs() async throws -> [String] {
    let result = try await connection.send("Target.getBrowserContexts", timeout: .seconds(5))
    return (result["browserContextIds"].array ?? []).compactMap(\.string)
  }

  /// Active target IDs belonging to `browserContextID` (or all targets when nil).
  public func targetIDs(inContext browserContextID: String? = nil) async throws -> [String] {
    let result = try await connection.send("Target.getTargets", timeout: .seconds(5))
    let infos = result["targetInfos"].array ?? []
    return infos.compactMap { info in
      if let browserContextID, info["browserContextId"].string != browserContextID { return nil }
      return info["targetId"].string
    }
  }

  /// The Chrome `browserContextId` backing `context`, when driven by Chrome.
  public func contextID(of context: BrowserContext) -> String? {
    (context.driver as? ChromeContext)?.contextID
  }

  /// The Chrome `targetId` backing `page`, when driven by Chrome.
  public func targetID(of page: Page) -> String? {
    (page.driver as? ChromePage)?.targetID
  }

  func send(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
    try await connection.send(method, params, sessionID: sessionID, timeout: timeout)
  }

  func sendUncanceled(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
    try await connection.sendUncanceled(method, params, sessionID: sessionID, timeout: timeout)
  }

  func addListener(sessionID: String?, _ listener: @escaping CDPConnection.Listener) {
    _ = connection.addListener(sessionID: sessionID, listener)
  }

  func removeListeners(sessionID: String?) {
    connection.removeListeners(sessionID: sessionID)
  }

  public func close() async {
    let shouldClose = closed.withLock { closed in
      defer { closed = true }
      return !closed
    }
    guard shouldClose else {
      connection.close()
      return
    }
    await Task.detached { [self] in
      if let process = self.process, process.isRunning && !self.connection.isClosed {
        _ = try? await self.connection.send("Browser.close", timeout: .seconds(5))
      }
      self.connection.close()
      if let process = self.process {
        let deadline = Deadline(.seconds(5))
        while process.isRunning && !deadline.hasPassed {
          try? await Task.sleep(for: .milliseconds(50))
        }
      }
      self.terminateProcessAndRemoveProfile()
    }.value
  }

  /// Ends the process and removes the profile, blocking: what an exit
  /// handler can still do. Chrome is first asked to quit (`Browser.close`),
  /// as only a Chrome that quits on its own removes its app clone; a signal
  /// is the fallback.
  func closeSynchronously() {
    let unclosed = closed.withLock { closed in
      defer { closed = true }
      return !closed
    }
    if unclosed, let process, process.isRunning, !connection.isClosed {
      let asked = DispatchSemaphore(value: 0)
      Task.detached { [connection] in
        _ = try? await connection.send("Browser.close", timeout: .seconds(3))
        asked.signal()
      }
      _ = asked.wait(timeout: .now() + 4)
    }
    // Always invalidate the WebSocket and URLSession, even if Chrome already crashed.
    connection.close()
    if unclosed, let process, process.isRunning {
      let deadline = Date().addingTimeInterval(5)
      while process.isRunning && Date() < deadline { usleep(20_000) }
    }
    terminateProcessAndRemoveProfile()
  }

  private func terminateProcessAndRemoveProfile() {
    cleanupLock.withLock {
      if let process, process.isRunning {
        process.terminate()
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
          let pid = process.processIdentifier
          if pid > 0 { kill(pid, SIGKILL) }
        }
      }
      // Only ever the directory this launch created.
      if let profileDirectory, profileDirectory.lastPathComponent.hasPrefix("web-tests-chrome-") {
        try? FileManager.default.removeItem(at: profileDirectory)
      }
      ExitCleanup.unregister(self)
    }
  }
}

/// One `Target.createBrowserContext`: an incognito-like profile of its own.
final class ChromeContext: ContextDriver, @unchecked Sendable {
  let browser: ChromeBrowser
  let contextID: String
  private let pages = Locked<[ChromePage]>([])
  private let closed = Locked(false)
  private let failedDisposal = Locked(false)

  var disposalFailed: Bool {
    failedDisposal.current
  }

  init(browser: ChromeBrowser, contextID: String) {
    self.browser = browser
    self.contextID = contextID
  }

  func newPage() async throws -> any PageDriver {
    try Task.checkCancellation()
    let connection = browser.connection
    let target = try await connection.sendUncanceled(
      "Target.createTarget", ["url": "about:blank", "browserContextId": .string(contextID)],
      timeout: browser.createCommandTimeout,
      onLateSuccess: { [weak browser] value in
        guard let lateTargetID = value["targetId"].string, !connection.isClosed else { return }
        Task.detached {
          do {
            _ = try await connection.send(
              "Target.closeTarget", ["targetId": .string(lateTargetID)], timeout: .seconds(5))
          } catch let error as CDPError where error.message.contains("No target with given id") {
            return
          } catch {
            browser?.invalidate(reason: "failed to close late Chrome target \(lateTargetID): \(error)")
          }
        }
      },
      lateHandlerRetention: .untilClosed)
    guard let targetID = target["targetId"].string else {
      throw WebTestError("Chrome opened a tab without a target id.")
    }
    var page: ChromePage?
    do {
      try Task.checkCancellation()
      let attached = try await connection.send("Target.attachToTarget", ["targetId": .string(targetID), "flatten": true])
      guard let sessionID = attached["sessionId"].string else {
        throw WebTestError("Chrome attached to a tab without a session id.")
      }
      let created = ChromePage(browser: browser, targetID: targetID, sessionID: sessionID)
      page = created
      try await created.initialize()
      try Task.checkCancellation()
      pages.withLock { $0.append(created) }
      return created
    } catch {
      if let page {
        await page.close()
      } else {
        do {
          _ = try await connection.sendUncanceled(
            "Target.closeTarget", ["targetId": .string(targetID)], timeout: .seconds(5))
        } catch let closeError as CDPError where closeError.message.contains("No target with given id") {
          // Already gone.
        } catch {
          if !connection.isClosed {
            FileHandle.standardError.write(
              Data("web-tests: failed to close Chrome target \(targetID): \(error)\n".utf8))
          }
        }
      }
      throw error
    }
  }

  func addCookies(_ cookies: [Cookie]) async throws {
    let params: [JSONValue] = cookies.map { cookie in
      [
        "name": .string(cookie.name),
        "value": .string(cookie.value),
        "url": .string(cookie.url.absoluteString),
        "httpOnly": .bool(cookie.httpOnly),
        "secure": .bool(cookie.secure),
      ]
    }
    _ = try await browser.connection.send(
      "Storage.setCookies", ["cookies": .array(params), "browserContextId": .string(contextID)])
  }

  func close() async {
    let shouldClose = closed.withLock { closed -> Bool in
      if closed { return false }
      closed = true
      return true
    }
    guard shouldClose else { return }
    let openPages = pages.withLock { list -> [ChromePage] in
      defer { list.removeAll() }
      return list
    }
    let pageBudget = Deadline(.seconds(5))
    await withTaskGroup(of: Void.self) { group in
      for page in openPages {
        let remaining = max(.milliseconds(200), pageBudget.remaining)
        group.addTask { await page.close(timeout: remaining) }
      }
      await group.waitForAll()
    }
    let detachAllOpenPages = {
      for page in openPages {
        page.detachAfterContextDisposal()
      }
    }
    guard browser.isHealthy else {
      detachAllOpenPages()
      return
    }
    for attempt in 0..<2 {
      do {
        _ = try await browser.connection.sendUncanceled(
          "Target.disposeBrowserContext", ["browserContextId": .string(contextID)], timeout: .seconds(5))
        detachAllOpenPages()
        return
      } catch let error as CDPError where error.message.contains("Failed to find context") {
        detachAllOpenPages()
        return
      } catch {
        guard browser.isHealthy else {
          detachAllOpenPages()
          return
        }
        if attempt == 0 {
          if browser.disposalRetryDelay > .zero {
            try? await Task.sleep(for: browser.disposalRetryDelay)
          }
          continue
        }
        failedDisposal.withLock { $0 = true }
        browser.invalidate(reason: "failed to dispose Chrome browser context \(contextID): \(error)")
        detachAllOpenPages()
        return
      }
    }
  }
}
