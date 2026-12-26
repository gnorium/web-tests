import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Cancellation cleanup")
struct CancellationCleanupTests {
  private final class BoundedOneShot: @unchecked Sendable {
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

  /// Runs `operation` in a detached, uncanceled task and returns as soon as it
  /// completes or `timeout` elapses, never blocking on a wedged cleanup call.
  private static func runUncanceledBounded(
    timeout: Duration = .seconds(5),
    _ operation: @escaping @Sendable () async -> Void
  ) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let once = BoundedOneShot()
      let watchdog = Task.detached {
        do {
          try await Task.sleep(for: timeout)
        } catch {
          return
        }
        guard !Task.isCancelled else { return }
        if once.claim() { continuation.resume() }
      }
      Task.detached {
        await operation()
        let won = once.claim()
        watchdog.cancel()
        if won { continuation.resume() }
      }
    }
  }

  /// Closes `context` in a detached, uncanceled task with a hard timeout so an
  /// early throw or task cancellation inside a test can never strand a live
  /// Chrome browser context.
  private static func closeContextBounded(_ context: BrowserContext, timeout: Duration = .seconds(5)) async {
    await runUncanceledBounded(timeout: timeout) {
      await context.close()
    }
  }

  /// Cancels `task` and awaits its termination in a detached, uncanceled task
  /// bounded by `timeout` so no child task is ever left unjoined on failure.
  private static func cancelAndJoinBounded<T: Sendable>(
    _ task: Task<T, any Error>,
    timeout: Duration = .seconds(5)
  ) async {
    task.cancel()
    await runUncanceledBounded(timeout: timeout) {
      _ = try? await task.value
    }
  }

  private static func cancelAndJoinBounded(
    _ task: Task<Void, Never>,
    timeout: Duration = .seconds(5)
  ) async {
    task.cancel()
    await runUncanceledBounded(timeout: timeout) {
      await task.value
    }
  }

  @Test
  func cancellingWithPageDisposesChromeContextAndTab() async throws {
    try configuration.requireEngine(.chrome)
    let browser: Browser
    do {
      browser = try await BrowserPool.shared.browser(.chrome)
    } catch let error as BrowserUnavailable {
      try Test.cancel("\(error)")
    }
    let chrome = try #require(browser.driver as? ChromeBrowser)

    let (openedStream, openedContinuation) = AsyncStream<(contextID: String, targetID: String)>.makeStream()
    let running = Task {
      defer { openedContinuation.finish() }
      try await withPage(.chrome, configuration) { page in
        try await page.setContent("<main><h1>Cancellation cleanup test</h1></main>")
        if let contextID = chrome.contextID(of: page.context), let targetID = chrome.targetID(of: page) {
          openedContinuation.yield((contextID, targetID))
        }
        openedContinuation.finish()
        try await Task.sleep(for: .seconds(30))
      }
    }

    var taskJoined = false
    do {
      var opened: (contextID: String, targetID: String)?
      for await ids in openedStream {
        opened = ids
        break
      }
      let ids = try #require(opened, "page never opened before cancellation")

      let activeContexts = try await chrome.browserContextIDs()
      let activeTargets = try await chrome.targetIDs(inContext: ids.contextID)
      #expect(activeContexts.contains(ids.contextID))
      #expect(activeTargets.contains(ids.targetID))

      running.cancel()
      do {
        try await running.value
        taskJoined = true
        Issue.record("expected cancelled withPage task to throw CancellationError")
      } catch is CancellationError {
        taskJoined = true
      }

      let remainingContexts = try await chrome.browserContextIDs()
      let remainingTargets = try await chrome.targetIDs()
      #expect(!remainingContexts.contains(ids.contextID), "leaked Chrome browser context \(ids.contextID)")
      #expect(!remainingTargets.contains(ids.targetID), "leaked Chrome target \(ids.targetID)")
    } catch {
      openedContinuation.finish()
      if !taskJoined {
        await Self.cancelAndJoinBounded(running)
      }
      throw error
    }
  }

  @Test
  func closingChromeContextInsideAlreadyCancelledTaskStillDisposesContextAndTab() async throws {
    try configuration.requireEngine(.chrome)
    let browser: Browser
    do {
      browser = try await BrowserPool.shared.browser(.chrome)
    } catch let error as BrowserUnavailable {
      try Test.cancel("\(error)")
    }
    let chrome = try #require(browser.driver as? ChromeBrowser)

    let context = try await browser.newContext(baseURL: configuration.baseURL)
    let (closingStream, closingContinuation) = AsyncStream<Void>.makeStream()
    var closer: Task<Void, Never>?
    var closerJoined = false
    do {
      let page = try await context.newPage()
      let contextID = try #require(chrome.contextID(of: context))
      let targetID = try #require(chrome.targetID(of: page))

      let activeContexts = try await chrome.browserContextIDs()
      let activeTargets = try await chrome.targetIDs(inContext: contextID)
      #expect(activeContexts.contains(contextID))
      #expect(activeTargets.contains(targetID))

      // Cancel a task before it calls `context.close()` directly.
      let task = Task {
        for await _ in closingStream { break }
        await context.close()
      }
      closer = task
      task.cancel()
      closingContinuation.finish()
      await task.value
      closerJoined = true

      let remainingContexts = try await chrome.browserContextIDs()
      let remainingTargets = try await chrome.targetIDs()
      #expect(!remainingContexts.contains(contextID), "leaked Chrome browser context \(contextID)")
      #expect(!remainingTargets.contains(targetID), "leaked Chrome target \(targetID)")
    } catch {
      closingContinuation.finish()
      if let closer, !closerJoined {
        await Self.cancelAndJoinBounded(closer)
      }
      await Self.closeContextBounded(context)
      throw error
    }
  }

  @Test
  func cancellingWithMultipleTabsDisposesAllTabsAndContext() async throws {
    try configuration.requireEngine(.chrome)
    let browser: Browser
    do {
      browser = try await BrowserPool.shared.browser(.chrome)
    } catch let error as BrowserUnavailable {
      try Test.cancel("\(error)")
    }
    let chrome = try #require(browser.driver as? ChromeBrowser)

    let context = try await browser.newContext(baseURL: configuration.baseURL)
    let (readyStream, readyContinuation) = AsyncStream<Void>.makeStream()
    var closer: Task<Void, Never>?
    var closerJoined = false
    do {
      let pageA = try await context.newPage()
      let pageB = try await context.newPage()
      let contextID = try #require(chrome.contextID(of: context))
      let targetA = try #require(chrome.targetID(of: pageA))
      let targetB = try #require(chrome.targetID(of: pageB))

      let task = Task {
        for await _ in readyStream { break }
        await context.close()
      }
      closer = task
      task.cancel()
      readyContinuation.finish()
      await task.value
      closerJoined = true

      let remainingContexts = try await chrome.browserContextIDs()
      let remainingTargets = try await chrome.targetIDs()
      #expect(!remainingContexts.contains(contextID), "leaked Chrome browser context \(contextID)")
      #expect(!remainingTargets.contains(targetA), "leaked Chrome target \(targetA)")
      #expect(!remainingTargets.contains(targetB), "leaked Chrome target \(targetB)")
    } catch {
      readyContinuation.finish()
      if let closer, !closerJoined {
        await Self.cancelAndJoinBounded(closer)
      }
      await Self.closeContextBounded(context)
      throw error
    }
  }

  @Test
  func browserPoolDoesNotCacheFailedLaunchAndEvictsUnhealthyBrowser() async throws {
    final class FakeDriver: BrowserDriver, @unchecked Sendable {
      let engine = BrowserEngine.chrome
      let capabilities = DriverCapabilities(
        touchEmulation: false, earlyErrorCapture: false, responseStatuses: false, parallelContexts: true)
      private let lock = NSLock()
      private var healthy = true
      private var closeCount = 0

      var isHealthy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return healthy
      }

      var closedCalls: Int {
        lock.lock()
        defer { lock.unlock() }
        return closeCount
      }

      func markUnhealthy() {
        lock.lock()
        healthy = false
        lock.unlock()
      }

      func newContext() async throws -> any ContextDriver {
        throw WebTestError("not implemented")
      }

      func close() async {
        lock.withLock {
          healthy = false
          closeCount += 1
        }
      }
    }

    final class Counter: @unchecked Sendable {
      private let lock = NSLock()
      var attempts = 0
      func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        attempts += 1
        return attempts
      }
    }

    let counter = Counter()
    let firstDriver = FakeDriver()
    let secondDriver = FakeDriver()
    let pool = BrowserPool { _, _ in
      let attempt = counter.next()
      if attempt == 1 {
        throw WebTestError("transient launch failure")
      }
      if attempt == 2 {
        return Browser(driver: firstDriver)
      }
      return Browser(driver: secondDriver)
    }

    // Attempt 1 fails: MUST NOT be cached forever.
    do {
      _ = try await pool.browser(.chrome)
      Issue.record("expected first launch to fail")
    } catch let error as WebTestError {
      #expect(error.message == "transient launch failure")
    }

    // Attempt 2 succeeds and is cached while healthy.
    let b1 = try await pool.browser(.chrome)
    let b1Again = try await pool.browser(.chrome)
    #expect(b1.driver === firstDriver)
    #expect(b1Again.driver === firstDriver)
    #expect(counter.attempts == 2)

    // Crash/disconnect: pool evicts unhealthy browser and launches a replacement.
    firstDriver.markUnhealthy()
    let b2 = try await pool.browser(.chrome)
    #expect(b2.driver === secondDriver)
    #expect(counter.attempts == 3)
  }

  @Test
  func expectPropagatesRemainingMonotonicDeadlineIntoEvaluations() async throws {
    final class SlowPageDriver: PageDriver, @unchecked Sendable {
      private let lock = NSLock()
      private var seenTimeouts: [Duration] = []
      var observedTimeouts: [Duration] {
        lock.lock()
        defer { lock.unlock() }
        return seenTimeouts
      }

      func navigate(to url: URL, waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
      func reload(waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
      func waitForLoadState(_ state: LoadState, timeout: Duration) async throws {}
      func evaluate(_ expression: String) async throws -> JSONValue {
        try await Task.sleep(for: .seconds(10))
        return ["count": 1, "visible": true]
      }
      func evaluate(_ expression: String, timeout: Duration) async throws -> JSONValue {
        lock.withLock {
          seenTimeouts.append(timeout)
        }
        try await Task.sleep(for: timeout + .milliseconds(40))
        return ["count": 1, "visible": true]
      }
      func setViewport(_ viewport: Viewport) async throws {}
      func setTimeZone(_ identifier: String) async throws {}
      func addInitScript(_ source: String) async throws {}
      func dispatchMouse(_ actions: [MouseAction]) async throws {}
      func tap(x: Double, y: Double) async throws {}
      func dispatchKeys(_ actions: [KeyAction]) async throws {}
      func insertText(_ text: String) async throws {}
      func setInputFiles(_ expression: String, paths: [String]) async throws {}
      func screenshot() async throws -> Data { Data() }
      func drainDiagnostics() async throws -> [Diagnostic] { [] }
      func close() async {}
    }

    final class SlowContextDriver: ContextDriver, @unchecked Sendable {
      let pageDriver: SlowPageDriver
      init(pageDriver: SlowPageDriver) { self.pageDriver = pageDriver }
      func newPage() async throws -> any PageDriver { pageDriver }
      func addCookies(_ cookies: [Cookie]) async throws {}
      func close() async {}
    }

    final class SlowBrowserDriver: BrowserDriver, @unchecked Sendable {
      let engine = BrowserEngine.chrome
      let capabilities = DriverCapabilities(
        touchEmulation: false, earlyErrorCapture: false, responseStatuses: false, parallelContexts: true)
      let pageDriver: SlowPageDriver
      init(pageDriver: SlowPageDriver) { self.pageDriver = pageDriver }
      func newContext() async throws -> any ContextDriver { SlowContextDriver(pageDriver: pageDriver) }
      func close() async {}
    }

    let pageDriver = SlowPageDriver()
    let browser = Browser(driver: SlowBrowserDriver(pageDriver: pageDriver))
    let context = try await browser.newContext()
    let page = try await context.newPage()

    let start = ContinuousClock.now
    do {
      try await expect(page.locator("#late"), timeout: .milliseconds(150)).toBeVisible()
      Issue.record("expected late evaluation past deadline to fail")
    } catch is WebTestError {
      // Expected: late result rejected after deadline!
    }
    let elapsed = ContinuousClock.now - start
    #expect(elapsed < .seconds(2), "expect stalled far beyond its deadline: \(elapsed)")
    #expect(!pageDriver.observedTimeouts.isEmpty)
    #expect(pageDriver.observedTimeouts.allSatisfy { $0 <= .milliseconds(160) })
  }
}
