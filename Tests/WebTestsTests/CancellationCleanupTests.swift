import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Cancellation cleanup")
struct CancellationCleanupTests {
  @Test
  func cancellingWithPageDisposesChromeContextAndTab() async throws {
    guard configuration.engines.contains(.chrome) else { return }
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

    var opened: (contextID: String, targetID: String)?
    for await ids in openedStream {
      opened = ids
      break
    }
    let ids = try #require(opened, "page never opened before cancellation")

    #expect((try await chrome.browserContextIDs()).contains(ids.contextID))
    #expect((try await chrome.targetIDs(inContext: ids.contextID)).contains(ids.targetID))

    running.cancel()
    do {
      try await running.value
      Issue.record("expected cancelled withPage task to throw CancellationError")
    } catch is CancellationError {
      // Expected.
    }

    let remainingContexts = try await chrome.browserContextIDs()
    let remainingTargets = try await chrome.targetIDs()
    #expect(!remainingContexts.contains(ids.contextID), "leaked Chrome browser context \(ids.contextID)")
    #expect(!remainingTargets.contains(ids.targetID), "leaked Chrome target \(ids.targetID)")
  }

  @Test
  func closingChromeContextInsideAlreadyCancelledTaskStillDisposesContextAndTab() async throws {
    guard configuration.engines.contains(.chrome) else { return }
    let browser: Browser
    do {
      browser = try await BrowserPool.shared.browser(.chrome)
    } catch let error as BrowserUnavailable {
      try Test.cancel("\(error)")
    }
    let chrome = try #require(browser.driver as? ChromeBrowser)

    let context = try await browser.newContext(baseURL: configuration.baseURL)
    let page = try await context.newPage()
    let contextID = try #require(chrome.contextID(of: context))
    let targetID = try #require(chrome.targetID(of: page))

    #expect((try await chrome.browserContextIDs()).contains(contextID))
    #expect((try await chrome.targetIDs(inContext: contextID)).contains(targetID))

    // Cancel a task before it calls `context.close()` directly.
    let (closingStream, closingContinuation) = AsyncStream<Void>.makeStream()
    let closer = Task {
      for await _ in closingStream { break }
      await context.close()
    }
    closer.cancel()
    closingContinuation.finish()
    await closer.value

    let remainingContexts = try await chrome.browserContextIDs()
    let remainingTargets = try await chrome.targetIDs()
    #expect(!remainingContexts.contains(contextID), "leaked Chrome browser context \(contextID)")
    #expect(!remainingTargets.contains(targetID), "leaked Chrome target \(targetID)")
  }

  @Test
  func cancellingWithMultipleTabsDisposesAllTabsAndContext() async throws {
    guard configuration.engines.contains(.chrome) else { return }
    let browser: Browser
    do {
      browser = try await BrowserPool.shared.browser(.chrome)
    } catch let error as BrowserUnavailable {
      try Test.cancel("\(error)")
    }
    let chrome = try #require(browser.driver as? ChromeBrowser)

    let context = try await browser.newContext(baseURL: configuration.baseURL)
    let pageA = try await context.newPage()
    let pageB = try await context.newPage()
    let contextID = try #require(chrome.contextID(of: context))
    let targetA = try #require(chrome.targetID(of: pageA))
    let targetB = try #require(chrome.targetID(of: pageB))

    let (readyStream, readyContinuation) = AsyncStream<Void>.makeStream()
    let closer = Task {
      for await _ in readyStream { break }
      await context.close()
    }
    closer.cancel()
    readyContinuation.finish()
    await closer.value

    let remainingContexts = try await chrome.browserContextIDs()
    let remainingTargets = try await chrome.targetIDs()
    #expect(!remainingContexts.contains(contextID), "leaked Chrome browser context \(contextID)")
    #expect(!remainingTargets.contains(targetA), "leaked Chrome target \(targetA)")
    #expect(!remainingTargets.contains(targetB), "leaked Chrome target \(targetB)")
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
