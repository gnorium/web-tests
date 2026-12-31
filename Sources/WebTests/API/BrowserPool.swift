import Foundation

/// One browser per engine for the whole test process, launched on first use
/// and shut down when the process exits.
///
/// Launching Chrome costs about a second; a context costs milliseconds. So
/// tests share the browser and each gets its own context, as in Playwright.
/// Failed launches are never cached, and a browser whose process exited or
/// whose transport disconnected (`!driver.isHealthy`) is evicted and replaced
/// by a single coalesced launch.
public actor BrowserPool {
  public static let shared = BrowserPool()

  /// Canonical pool slot identity combining engine, resolved executable path,
  /// and headless mode so launches, lookups, and evictions never cross
  /// incompatible launch configurations.
  public struct PoolKey: Hashable, Sendable {
    public let engine: BrowserEngine
    public let normalizedExecutablePath: String?
    public let headless: Bool

    public init(engine: BrowserEngine, normalizedExecutablePath: String?, headless: Bool) {
      self.engine = engine
      self.normalizedExecutablePath = normalizedExecutablePath
      self.headless = headless
    }

    public init(engine: BrowserEngine, options: Browser.LaunchOptions) {
      self.engine = engine
      if engine == .chrome {
        self.normalizedExecutablePath = options.normalizedChromePath
        self.headless = options.headless
      } else {
        self.normalizedExecutablePath = nil
        self.headless = false
      }
    }
  }

  private enum Slot {
    case launching(generation: UInt64, task: Task<Browser, any Error>)
    case ready(generation: UInt64, browser: Browser)
  }

  private let launcher: @Sendable (BrowserEngine, Browser.LaunchOptions) async throws -> Browser
  private var slots: [PoolKey: Slot] = [:]
  private var nextGeneration: UInt64 = 0

  public init(
    launcher: @escaping @Sendable (BrowserEngine, Browser.LaunchOptions) async throws -> Browser = { engine, options in
      try await Browser.launch(engine, options: options)
    }
  ) {
    self.launcher = launcher
  }

  /// The shared browser for `(engine, options)`, launching it the first time
  /// or whenever a previously pooled instance became unhealthy. Failed launch
  /// tasks are cleared immediately so subsequent callers can recover.
  public func browser(_ engine: BrowserEngine, options: Browser.LaunchOptions = .fromEnvironment()) async throws -> Browser {
    let key = PoolKey(engine: engine, options: options)
    while true {
      switch slots[key] {
      case .ready(_, let browser):
        if browser.driver.isHealthy {
          return browser
        }
        slots[key] = nil
        Task.detached { await browser.close() }
        continue

      case .launching(_, let task):
        let browser = try await task.value
        if browser.driver.isHealthy {
          return browser
        }
        await evict(key: key, browser: browser)
        continue

      case nil:
        nextGeneration &+= 1
        let generation = nextGeneration
        let launchFn = self.launcher
        let launch = Task { try await launchFn(engine, options) }
        slots[key] = .launching(generation: generation, task: launch)
        do {
          let browser = try await launch.value
          if !browser.driver.isHealthy {
            if case .launching(let currentGeneration, _) = slots[key], currentGeneration == generation {
              slots[key] = nil
            }
            Task.detached { await browser.close() }
            throw WebTestError("\(engine) launched in an unhealthy state.")
          }
          if case .launching(let currentGeneration, _) = slots[key], currentGeneration == generation {
            slots[key] = .ready(generation: generation, browser: browser)
          }
          ExitCleanup.register(browser.driver)
          return browser
        } catch {
          if case .launching(let currentGeneration, _) = slots[key], currentGeneration == generation {
            slots[key] = nil
          }
          throw error
        }
      }
    }
  }

  /// Evicts the pooled browser for `(engine, options)` (matching `browser`
  /// when given) and closes it cleanly so subsequent calls launch a fresh
  /// instance.
  public func evict(
    _ engine: BrowserEngine,
    options: Browser.LaunchOptions = .fromEnvironment(),
    browser: Browser? = nil
  ) async {
    await evict(key: PoolKey(engine: engine, options: options), browser: browser)
  }

  /// Evicts the pooled browser for `key` (matching `browser` when given) and
  /// closes it cleanly.
  public func evict(key: PoolKey, browser: Browser? = nil) async {
    guard case .ready(_, let existing) = slots[key] else { return }
    if let browser, existing.driver !== browser.driver { return }
    slots[key] = nil
    await existing.close()
  }

  /// Whether `browser` is currently cached as the ready pooled instance for
  /// `(engine, options)`.
  internal func hasCachedBrowser(
    _ engine: BrowserEngine,
    options: Browser.LaunchOptions = .fromEnvironment(),
    matching browser: Browser
  ) -> Bool {
    let key = PoolKey(engine: engine, options: options)
    guard case .ready(_, let existing) = slots[key] else { return false }
    return existing.driver === browser.driver
  }
}

/// Kills the browsers this process started, and removes their temporary
/// profiles, when the process exits: a test runner has no teardown hook
/// after its last test.
enum ExitCleanup {
  private struct PendingLaunch: @unchecked Sendable {
    let process: Process
    let profileDirectory: URL?
  }

  private static let drivers = Locked<[ObjectIdentifier: any BrowserDriver]>([:])
  private static let launches = Locked<[UUID: PendingLaunch]>([:])
  private static let installed = Locked(false)

  private static func ensureInstalled() {
    let install = installed.withLock { installed in
      defer { installed = true }
      return !installed
    }
    if install {
      atexit {
        ExitCleanup.run()
      }
    }
  }

  static func register(_ driver: any BrowserDriver) {
    drivers.withLock { $0[ObjectIdentifier(driver)] = driver }
    ensureInstalled()
  }

  static func unregister(_ driver: any BrowserDriver) {
    _ = drivers.withLock { $0.removeValue(forKey: ObjectIdentifier(driver)) }
  }

  static func isRegistered(_ driver: any BrowserDriver) -> Bool {
    drivers.withLock { $0[ObjectIdentifier(driver)] != nil }
  }

  static func registerLaunch(process: Process, profileDirectory: URL? = nil) -> UUID {
    let token = UUID()
    launches.withLock { $0[token] = PendingLaunch(process: process, profileDirectory: profileDirectory) }
    ensureInstalled()
    return token
  }

  static func unregisterLaunch(_ token: UUID) {
    _ = launches.withLock { $0.removeValue(forKey: token) }
  }

  static func run() {
    let pending = launches.withLock { launches in
      defer { launches.removeAll() }
      return Array(launches.values)
    }
    for launch in pending {
      if launch.process.isRunning {
        launch.process.terminate()
        let deadline = Date().addingTimeInterval(2)
        while launch.process.isRunning && Date() < deadline { usleep(20_000) }
        if launch.process.isRunning { kill(launch.process.processIdentifier, SIGKILL) }
      }
      if let profileDirectory = launch.profileDirectory,
         profileDirectory.lastPathComponent.hasPrefix("web-tests-chrome-")
      {
        try? FileManager.default.removeItem(at: profileDirectory)
      }
    }
    for driver in drivers.withLock({ drivers in
      defer { drivers.removeAll() }
      return Array(drivers.values)
    }) {
      if let chrome = driver as? ChromeBrowser { chrome.closeSynchronously() }
      if let safari = driver as? SafariBrowser { safari.closeSynchronously() }
    }
  }
}
