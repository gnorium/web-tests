import Foundation
import Testing
import WebTests

/// Thrown when `BROWSERS` contains an unknown engine, empty segment, or
/// resolves to no browser engines.
public struct InvalidBrowserConfiguration: Error, CustomStringConvertible, LocalizedError, Equatable, Sendable {
  public var message: String

  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
  public var errorDescription: String? { message }
}

/// Where tests point and which engines they run on.
public struct BrowserTestConfiguration: Sendable {
  public var baseURL: URL
  public var engines: [BrowserEngine]
  public var defaultTimeout: Duration
  /// Where a failing test's screenshot and page text go.
  public var artifactsDirectory: URL

  public init(
    baseURL: URL, engines: [BrowserEngine] = BrowserEngine.allCases, defaultTimeout: Duration = .seconds(5),
    artifactsDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("web-tests-artifacts")
  ) {
    self.baseURL = baseURL
    self.engines = engines
    self.defaultTimeout = defaultTimeout
    self.artifactsDirectory = artifactsDirectory
  }

  /// Parses a `BROWSERS` environment value into an ordered, deduplicated list
  /// of engines. `nil` and `""` default to `[.chrome]`. Any non-empty value
  /// with empty segments, whitespace-only content, or unknown engine names
  /// throws `InvalidBrowserConfiguration`.
  public static func parseEngines(_ raw: String?) throws -> [BrowserEngine] {
    guard let raw, !raw.isEmpty else { return [.chrome] }
    var engines: [BrowserEngine] = []
    var seen: Set<BrowserEngine> = []
    let validNames = BrowserEngine.allCases.map(\.rawValue).joined(separator: ", ")
    for segment in raw.split(separator: ",", omittingEmptySubsequences: false) {
      let token = segment.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !token.isEmpty else {
        throw InvalidBrowserConfiguration(
          "BROWSERS='\(raw)' contains an empty engine entry (valid engines: \(validNames)).")
      }
      guard let engine = BrowserEngine(rawValue: token) else {
        throw InvalidBrowserConfiguration(
          "Unknown browser engine '\(token)' in BROWSERS='\(raw)' (valid engines: \(validNames)).")
      }
      if seen.insert(engine).inserted {
        engines.append(engine)
      }
    }
    guard !engines.isEmpty else {
      throw InvalidBrowserConfiguration("BROWSERS='\(raw)' resolved to no browser engines.")
    }
    return engines
  }

  /// Cancels the current test visibly if `engine` is not enabled in `engines`,
  /// preventing silent early-return passes.
  public func requireEngine(
    _ engine: BrowserEngine,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    guard engines.contains(engine) else {
      try Test.cancel("\(engine) is not in the configured engines.", sourceLocation: sourceLocation)
    }
  }

  /// Reads `<PREFIX>_BASE_URL` and `BROWSERS` (a comma-separated list:
  /// "chrome,safari"), falling back to `defaultBaseURL` and Chrome alone:
  /// Safari runs only when named (it takes over the desktop).
  /// `WEB_TESTS_ARTIFACTS` moves the artifacts directory.
  public static func fromEnvironment(prefix: String, defaultBaseURL: String) -> BrowserTestConfiguration {
    let environment = ProcessInfo.processInfo.environment
    let base = environment["\(prefix)_BASE_URL"].flatMap { $0.isEmpty ? nil : $0 } ?? defaultBaseURL
    let engines: [BrowserEngine]
    do {
      engines = try parseEngines(environment["BROWSERS"])
    } catch {
      preconditionFailure("Invalid BROWSERS configuration: \(error)")
    }
    precondition(!engines.isEmpty, "BrowserTestConfiguration resolved to no browser engines.")
    var configuration = BrowserTestConfiguration(baseURL: URL(string: base)!, engines: engines)
    if let artifacts = environment["WEB_TESTS_ARTIFACTS"], !artifacts.isEmpty {
      configuration.artifactsDirectory = URL(fileURLWithPath: artifacts)
    }
    return configuration
  }
}

/// Runs `body` with a fresh page in a fresh context of `engine`'s shared
/// browser, then closes the context.
///
/// - A browser that cannot run here (not installed, Safari automation not
///   enabled) cancels the test with the reason, rather than failing it.
/// - So does a check the engine cannot make (`EngineLimitation`: touch in
///   Safari).
/// - Anything else that throws fails the test at the line that threw, after
///   a screenshot, the page's text and its diagnostics are saved to the
///   artifacts directory, whose path is printed.
///
/// ```swift
/// @Test(arguments: configuration.engines)
/// func signIn(engine: BrowserEngine) async throws {
///   try await withPage(engine, configuration) { page in
///     try await page.goto("/auth/sign-in")
///     try await expect(page.getByRole(.heading, name: "Sign in")).toBeVisible()
///   }
/// }
/// ```
public func withPage(
  _ engine: BrowserEngine,
  _ configuration: BrowserTestConfiguration,
  viewport: Viewport = .desktop,
  cookies: [Cookie] = [],
  sourceLocation: SourceLocation = #_sourceLocation,
  _ body: (Page) async throws -> Void
) async throws {
  try configuration.requireEngine(engine, sourceLocation: sourceLocation)

  let launchOptions = Browser.LaunchOptions.fromEnvironment()
  var browser: Browser
  do {
    browser = try await BrowserPool.shared.browser(engine, options: launchOptions)
  } catch let error as BrowserUnavailable {
    try Test.cancel("\(error)", sourceLocation: sourceLocation)
  }

  let context: BrowserContext
  do {
    context = try await browser.newContext(baseURL: configuration.baseURL)
  } catch let error as BrowserUnavailable {
    if !browser.driver.isHealthy {
      await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
    }
    try Test.cancel("\(error)", sourceLocation: sourceLocation)
  } catch is CancellationError {
    if !browser.driver.isHealthy {
      await Task.detached { [browser] in
        await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
      }.value
    }
    throw CancellationError()
  } catch {
    if !browser.driver.isHealthy {
      await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
      try Task.checkCancellation()
      do {
        browser = try await BrowserPool.shared.browser(engine, options: launchOptions)
        context = try await browser.newContext(baseURL: configuration.baseURL)
      } catch let retryError as BrowserUnavailable {
        if !browser.driver.isHealthy {
          await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
        }
        try Test.cancel("\(retryError)", sourceLocation: sourceLocation)
      } catch is CancellationError {
        if !browser.driver.isHealthy {
          await Task.detached { [browser] in
            await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
          }.value
        }
        throw CancellationError()
      } catch {
        if !browser.driver.isHealthy {
          await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
        }
        throw error
      }
    } else {
      throw error
    }
  }

  var page: Page?
  do {
    if !cookies.isEmpty { try await context.addCookies(cookies) }
    let opened = try await context.newPage()
    page = opened
    opened.defaultTimeout = configuration.defaultTimeout
    try await opened.setViewport(viewport)
    try await opened.clearDiagnostics()
    try await body(opened)
    let cleanedUp = await closeUncanceled(
      context, browser: browser, engine: engine, options: launchOptions)
    if !cleanedUp {
      Issue.record(
        Comment(rawValue: "Browser context teardown failed or timed out for \(engine); evicted pooled browser."),
        sourceLocation: sourceLocation)
    }
  } catch is CancellationError {
    await closeUncanceled(context, browser: browser, engine: engine, options: launchOptions)
    throw CancellationError()
  } catch let limitation as EngineLimitation {
    await closeUncanceled(context, browser: browser, engine: engine, options: launchOptions)
    try Test.cancel("\(limitation)", sourceLocation: sourceLocation)
  } catch {
    var message = "\(error)"
    if let page, !Task.isCancelled {
      if let artifacts = await saveArtifacts(page: page, error: error, configuration: configuration) {
        message += "\nArtifacts: \(artifacts.path)"
        print("web-tests: artifacts for the failure are in \(artifacts.path)")
      }
    }
    await closeUncanceled(context, browser: browser, engine: engine, options: launchOptions)
    if !browser.driver.isHealthy {
      await BrowserPool.shared.evict(engine, options: launchOptions, browser: browser)
    }
    // A failed #require has recorded its own issue already.
    if error is ExpectationFailedError {
      if message != "\(error)" { Issue.record(Comment(rawValue: message), severity: .warning, sourceLocation: sourceLocation) }
      return
    }
    let location = (error as? WebTestError)?.location.map {
      SourceLocation(fileID: $0.fileID, filePath: $0.filePath, line: $0.line, column: $0.column)
    }
    Issue.record(Comment(rawValue: message), sourceLocation: location ?? sourceLocation)
  }
}

/// Closes `context` in a detached, uncanceled task with a hard `timeout`
/// boundary so cancelling a test task never leaves Chrome tabs or browser
/// contexts stranded, and a wedged browser cannot hang teardown indefinitely.
///
/// Claims one-shot completion BEFORE cancelling the watchdog, and returns
/// immediately when the watchdog catches `CancellationError`, so a successful
/// `context.close()` can never race the watchdog and evict a healthy browser.
@discardableResult
internal func closeUncanceled(
  _ context: BrowserContext,
  browser: Browser,
  engine: BrowserEngine,
  options: Browser.LaunchOptions = .fromEnvironment(),
  pool: BrowserPool = .shared,
  timeout: Duration = .seconds(10),
  onWatchdogStart: (@Sendable () -> Void)? = nil
) async -> Bool {
  final class OneShot: @unchecked Sendable {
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
  let finishedInTime = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
    let once = OneShot()
    let watchdog = Task.detached {
      onWatchdogStart?()
      do {
        try await Task.sleep(for: timeout)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      if once.claim() { continuation.resume(returning: false) }
    }
    Task.detached {
      await context.close()
      let won = once.claim()
      watchdog.cancel()
      if won { continuation.resume(returning: true) }
    }
  }
  if !finishedInTime || context.disposalFailed || !browser.driver.isHealthy {
    await pool.evict(engine, options: options, browser: browser)
    return false
  }
  return true
}

/// Saves a screenshot, the page's text and URL, and its diagnostics.
private func saveArtifacts(page: Page, error: any Error, configuration: BrowserTestConfiguration) async -> URL? {
  let testName = (Test.current?.name ?? "test")
    .replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
  let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
  let directory = configuration.artifactsDirectory
    .appendingPathComponent("\(testName)-\(page.engine.rawValue)-\(stamp)-\(UUID().uuidString.prefix(4))")
  do {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = (try? await page.url()) ?? "unknown"
    let text = (try? await page.text()) ?? ""
    let diagnostics: String
    do {
      let collected = try await page.diagnostics()
      diagnostics = collected.isEmpty ? "none" : collected.map { "\($0)" }.joined(separator: "\n")
    } catch {
      diagnostics = "unavailable (collection failed: \(error))"
    }
    let report = """
      Test: \(Test.current?.name ?? "unknown")
      Engine: \(page.engine)
      Viewport: \(page.viewport.map { "\($0)" } ?? "default")
      URL: \(url)

      Error:
      \(error)

      Diagnostics:
      \(diagnostics)
      """
    try Data(report.utf8).write(to: directory.appendingPathComponent("failure.txt"))
    try Data(text.utf8).write(to: directory.appendingPathComponent("page.txt"))
    if let png = try? await page.screenshot() {
      try png.write(to: directory.appendingPathComponent("screenshot.png"))
    }
    return directory
  } catch {
    return nil
  }
}
