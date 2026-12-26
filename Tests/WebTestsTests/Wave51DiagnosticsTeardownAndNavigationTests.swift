import Foundation
import Testing
@testable import WebTests
@testable import WebTestsTesting

/// Pure unit tests for Wave 51 `WP-51B` (`F58`, `F59`, `F60`):
/// - Zero Safari / `safaridriver` launches (uses `SafariSessionTransport` mock).
/// - Zero Chrome launches (uses `ChromeSession` and `BrowserDriver` mocks).
/// - No `await` inside assertion autoclosures.
@Suite("Wave 51 diagnostics, teardown race and Chrome loader supersession")
struct Wave51DiagnosticsTeardownAndNavigationTests {

  // MARK: - Test Doubles

  private final class MockSafariSession: SafariSessionTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: @Sendable (String, String, JSONValue?) async throws -> JSONValue

    init(handler: @escaping @Sendable (String, String, JSONValue?) async throws -> JSONValue) {
      self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (String, String, JSONValue?) async throws -> JSONValue) {
      lock.lock()
      self.handler = handler
      lock.unlock()
    }

    func command(_ method: String, _ path: String, _ body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
      let current = lock.withLock { handler }
      return try await current(method, path, body)
    }
  }

  private final class MockChromeSession: ChromeSession, @unchecked Sendable {
    private struct State {
      var healthy = true
      var listeners: [String: [CDPConnection.Listener]] = [:]
      var sendHandler: @Sendable (String, JSONValue, String?) async throws -> JSONValue
    }

    let userAgent = "MockChrome/1.0"
    private let state: Locked<State>

    init(sendHandler: @escaping @Sendable (String, JSONValue, String?) async throws -> JSONValue) {
      self.state = Locked(State(sendHandler: sendHandler))
    }

    var isHealthy: Bool {
      state.withLock { $0.healthy }
    }

    func setHealthy(_ healthy: Bool) {
      state.withLock { $0.healthy = healthy }
    }

    func setSendHandler(_ handler: @escaping @Sendable (String, JSONValue, String?) async throws -> JSONValue) {
      state.withLock { $0.sendHandler = handler }
    }

    func send(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
      let handler = state.withLock { $0.sendHandler }
      return try await handler(method, params, sessionID)
    }

    func sendUncanceled(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
      try await send(method, params, sessionID: sessionID, timeout: timeout)
    }

    func addListener(sessionID: String?, _ listener: @escaping CDPConnection.Listener) {
      state.withLock { $0.listeners[sessionID ?? "", default: []].append(listener) }
    }

    func removeListeners(sessionID: String?) {
      _ = state.withLock { $0.listeners.removeValue(forKey: sessionID ?? "") }
    }

    func emit(method: String, params: JSONValue, sessionID: String? = "s1") {
      let listeners = state.withLock { $0.listeners[sessionID ?? ""] ?? [] }
      let event = CDPEvent(method: method, params: params, sessionID: sessionID)
      for listener in listeners {
        listener(event)
      }
    }
  }

  private final class StubPageDriver: PageDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var drainResult: Result<[Diagnostic], any Error>

    init(drainResult: Result<[Diagnostic], any Error>) {
      self.drainResult = drainResult
    }

    func setDrainResult(_ result: Result<[Diagnostic], any Error>) {
      lock.lock()
      drainResult = result
      lock.unlock()
    }

    func navigate(to url: URL, waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
    func reload(waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
    func waitForLoadState(_ state: LoadState, timeout: Duration) async throws {}
    func evaluate(_ expression: String) async throws -> JSONValue { .string("https://example.test/") }
    func setViewport(_ viewport: Viewport) async throws {}
    func setTimeZone(_ identifier: String) async throws {}
    func addInitScript(_ source: String) async throws {}
    func dispatchMouse(_ actions: [MouseAction]) async throws {}
    func tap(x: Double, y: Double) async throws {}
    func dispatchKeys(_ actions: [KeyAction]) async throws {}
    func insertText(_ text: String) async throws {}
    func setInputFiles(_ expression: String, paths: [String]) async throws {}
    func screenshot() async throws -> Data { Data() }
    func drainDiagnostics() async throws -> [Diagnostic] {
      let result = lock.withLock { drainResult }
      return try result.get()
    }
    func close() async {}
  }

  private final class StubContextDriver: ContextDriver, @unchecked Sendable {
    private let pageFactory: @Sendable () -> any PageDriver
    private let onClose: @Sendable () async -> Void
    private let lock = NSLock()
    private var closedCount = 0

    var closeCount: Int {
      lock.withLock { closedCount }
    }

    init(
      pageFactory: @escaping @Sendable () -> any PageDriver,
      onClose: @escaping @Sendable () async -> Void = {}
    ) {
      self.pageFactory = pageFactory
      self.onClose = onClose
    }

    func newPage() async throws -> any PageDriver { pageFactory() }
    func addCookies(_ cookies: [Cookie]) async throws {}
    func close() async {
      await onClose()
      lock.withLock { closedCount += 1 }
    }
  }

  private final class StubBrowserDriver: BrowserDriver, @unchecked Sendable {
    let engine: BrowserEngine
    let capabilities: DriverCapabilities
    private let lock = NSLock()
    private var healthy = true
    private var closeCalls = 0
    private let contextFactory: @Sendable () -> any ContextDriver

    var isHealthy: Bool {
      lock.withLock { healthy }
    }

    var closedCount: Int {
      lock.withLock { closeCalls }
    }

    init(
      engine: BrowserEngine = .chrome,
      capabilities: DriverCapabilities = DriverCapabilities(
        touchEmulation: true, earlyErrorCapture: true, responseStatuses: true, parallelContexts: true),
      contextFactory: @escaping @Sendable () -> any ContextDriver
    ) {
      self.engine = engine
      self.capabilities = capabilities
      self.contextFactory = contextFactory
    }

    func markUnhealthy() {
      lock.withLock { healthy = false }
    }

    func newContext() async throws -> any ContextDriver { contextFactory() }

    func close() async {
      lock.withLock {
        healthy = false
        closeCalls += 1
      }
    }
  }

  private static func makePage(
    driver: any PageDriver,
    engine: BrowserEngine = .chrome,
    earlyErrorCapture: Bool = true
  ) async throws -> Page {
    let caps = DriverCapabilities(
      touchEmulation: engine == .chrome,
      earlyErrorCapture: earlyErrorCapture,
      responseStatuses: engine == .chrome,
      parallelContexts: engine == .chrome)
    let browser = Browser(driver: StubBrowserDriver(engine: engine, capabilities: caps) {
      StubContextDriver(pageFactory: { driver })
    })
    let context = try await browser.newContext(baseURL: URL(string: "https://example.test"))
    return try await context.newPage()
  }

  // MARK: - F58: Diagnostic Collection Error Propagation & Coverage Tracking

  @Test
  func f58PageExpectNoErrorsFailsClosedWhenDriverDrainThrows() async throws {
    let driver = StubPageDriver(drainResult: .failure(JavaScriptError("Execution context destroyed")))
    let page = try await Self.makePage(driver: driver, engine: .chrome, earlyErrorCapture: true)
    #expect(page.diagnosticCoverage == .preDocument)

    var caughtError: WebTestError?
    do {
      try await page.expectNoErrors()
      Issue.record("Expected expectNoErrors() to fail closed when drainDiagnostics throws")
    } catch let error as WebTestError {
      caughtError = error
    }
    let message = try #require(caughtError?.message)
    #expect(message.contains("Failed to collect diagnostics"))
    #expect(message.contains("Execution context destroyed"))
  }

  @Test
  func f58SafariPagePropagatesCollectionFailuresAndCorruptBufferWithoutLaunchingSafari() async throws {
    let session = MockSafariSession { _, path, _ in
      if path == "execute/async" {
        throw WebDriverError(error: "javascript error", message: "blocked by CSP")
      }
      return .null
    }
    let safariDriver = SafariPage(session: session)
    let page = try await Self.makePage(driver: safariDriver, engine: .safari, earlyErrorCapture: false)
    #expect(page.diagnosticCoverage == .postNavigation)

    // 1. Failing JS evaluation during drainDiagnostics MUST throw WebTestError (never return []).
    var evalError: WebTestError?
    do {
      try await page.expectNoErrors()
      Issue.record("Expected SafariPage diagnostic failure to throw WebTestError")
    } catch let error as WebTestError {
      evalError = error
    }
    let evalMessage = try #require(evalError?.message)
    #expect(evalMessage.contains("Safari failed to collect page diagnostics"))
    #expect(evalMessage.contains("blocked by CSP"))

    // 2. Corrupted/overwritten capture buffer MUST throw WebTestError.
    session.setHandler { _, path, _ in
      if path == "execute/async" {
        return ["__webTestsValue": ["installed": false, "invalid": true, "entries": []]]
      }
      return .null
    }
    var corruptError: WebTestError?
    do {
      _ = try await page.diagnostics()
      Issue.record("Expected corrupted Safari diagnostic buffer to throw WebTestError")
    } catch let error as WebTestError {
      corruptError = error
    }
    let corruptMessage = try #require(corruptError?.message)
    #expect(corruptMessage.contains("overwritten"))

    // 3. Valid diagnostic entry is surfaced cleanly and fails expectNoErrors().
    session.setHandler { _, path, _ in
      if path == "execute/async" {
        return [
          "__webTestsValue": [
            "installed": true,
            "invalid": false,
            "entries": [[
              "kind": "consoleError",
              "message": "safari boom",
              "documentURL": "https://example.test/",
            ]],
          ]
        ]
      }
      return .null
    }
    let collected = try await page.diagnostics()
    #expect(collected.count == 1)
    #expect(collected.first?.message == "safari boom")

    // 4. Requiring pre-document coverage on Safari throws EngineLimitation explicitly.
    var limitation: EngineLimitation?
    do {
      try await page.expectNoErrors(requirePreDocumentCoverage: true)
      Issue.record("Expected requirePreDocumentCoverage on postNavigation page to throw EngineLimitation")
    } catch let error as EngineLimitation {
      limitation = error
    }
    let limitationReason = try #require(limitation?.reason)
    #expect(limitationReason.contains("postNavigation"))
  }

  @Test
  func f58ChromePageDrainDiagnosticsFailsClosedWhenUnhealthyOrClosed() async throws {
    let session = MockChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "https://example.test/"]]]
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "target-1", sessionID: "s1")
    try await chromePage.initialize()
    let page = try await Self.makePage(driver: chromePage, engine: .chrome, earlyErrorCapture: true)
    #expect(page.diagnosticCoverage == .preDocument)

    // Healthy & initialized: succeeds with no errors.
    try await page.expectNoErrors()

    // Connection drops: expectNoErrors() MUST fail closed with WebTestError.
    session.setHealthy(false)
    var disconnectError: WebTestError?
    do {
      try await page.expectNoErrors()
      Issue.record("Expected unhealthy ChromePage to fail diagnostic collection")
    } catch let error as WebTestError {
      disconnectError = error
    }
    let disconnectMessage = try #require(disconnectError?.message)
    #expect(disconnectMessage.contains("closed"))
  }

  // MARK: - F59: Teardown Watchdog Cancellation Race Must Never Evict Healthy Browser

  @Test
  func f59SuccessfulTeardownNeverEvictsSharedHealthyBrowserAcrossSiblingContext() async throws {
    let activeContexts = Locked(0)
    let nextGate = Locked<AsyncStream<Void>?>(nil)
    let stubDriver = StubBrowserDriver(engine: .chrome) {
      activeContexts.withLock { $0 += 1 }
      let gate = nextGate.withLock { current -> AsyncStream<Void>? in
        defer { current = nil }
        return current
      }
      return StubContextDriver(
        pageFactory: { StubPageDriver(drainResult: .success([])) },
        onClose: {
          if let gate {
            for await _ in gate { break }
            await Task.yield()
          }
          activeContexts.withLock { $0 -= 1 }
        })
    }
    let launches = Locked(0)
    let pool = BrowserPool { _, _ in
      launches.withLock { $0 += 1 }
      return Browser(driver: stubDriver)
    }

    let browser = try await pool.browser(.chrome)
    // Open a sibling context that stays live while other contexts repeatedly close.
    let siblingContext = try await browser.newContext(baseURL: URL(string: "https://example.test"))
    let siblingPage = try await siblingContext.newPage()

    // Deterministically synchronize watchdog startup so every iteration cancels
    // an active sleeping watchdog immediately after context.close() succeeds.
    for _ in 0..<100 {
      let (watchdogReady, watchdogSignal) = AsyncStream<Void>.makeStream()
      nextGate.withLock { $0 = watchdogReady }
      let closingContext = try await browser.newContext(baseURL: URL(string: "https://example.test"))
      let finishedInTime = await closeUncanceled(
        closingContext,
        browser: browser,
        engine: .chrome,
        pool: pool,
        timeout: .seconds(5),
        onWatchdogStart: {
          watchdogSignal.yield()
          watchdogSignal.finish()
        })
      #expect(finishedInTime)
      #expect(stubDriver.closedCount == 0)
      let stillCached = await pool.hasCachedBrowser(.chrome, matching: browser)
      #expect(stillCached)
    }

    // Sibling context and shared pooled browser remain intact and healthy.
    let sameBrowser = try await pool.browser(.chrome)
    #expect(sameBrowser.driver === stubDriver)
    #expect(launches.current == 1)
    #expect(stubDriver.isHealthy)
    #expect(activeContexts.current == 1)
    let siblingURL = try await siblingPage.url()
    #expect(siblingURL == "https://example.test/")

    await siblingContext.close()
    #expect(activeContexts.current == 0)
  }

  @Test
  func f59UnhealthyBrowserIsStillEvictedWhenCloseCompletesInTime() async throws {
    let stubDriver = StubBrowserDriver(engine: .chrome) {
      StubContextDriver(pageFactory: { StubPageDriver(drainResult: .success([])) })
    }
    let pool = BrowserPool { _, _ in Browser(driver: stubDriver) }
    let browser = try await pool.browser(.chrome)
    let context = try await browser.newContext(baseURL: URL(string: "https://example.test"))
    stubDriver.markUnhealthy()

    let healthyAfterClose = await closeUncanceled(
      context,
      browser: browser,
      engine: .chrome,
      pool: pool,
      timeout: .seconds(5))
    #expect(!healthyAfterClose)
    #expect(stubDriver.closedCount == 1)
    let stillCached = await pool.hasCachedBrowser(.chrome, matching: browser)
    #expect(!stillCached)
  }

  @Test
  func f59HungTeardownExceedingTimeoutDoesEvictWedgedBrowser() async throws {
    let stubDriver = StubBrowserDriver(engine: .chrome) {
      StubContextDriver(
        pageFactory: { StubPageDriver(drainResult: .success([])) },
        onClose: {
          // Simulate a wedged context.close() that outlives the teardown timeout.
          try? await Task.sleep(for: .seconds(5))
        })
    }
    let pool = BrowserPool { _, _ in Browser(driver: stubDriver) }
    let browser = try await pool.browser(.chrome)
    let wedgedContext = try await browser.newContext(baseURL: URL(string: "https://example.test"))

    let finishedInTime = await closeUncanceled(
      wedgedContext,
      browser: browser,
      engine: .chrome,
      pool: pool,
      timeout: .milliseconds(80))
    #expect(!finishedInTime)
    #expect(stubDriver.closedCount == 1)
    let stillCached = await pool.hasCachedBrowser(.chrome, matching: browser)
    #expect(!stillCached)
  }

  // MARK: - F60 & Wave 60 F11/F12: Chrome Atomic Loader Identity, Supersession & Event Barriers

  /// Races explicit driver-processing barriers against early navigation
  /// completion/failure and an absolute monotonic deadline so tests never poll
  /// indefinitely or guess processing timing with fixed sleeps.
  private final class NavigationBarrier: @unchecked Sendable {
    private struct State {
      var emitted = false
      var waitChecks: [String] = []
      var processedEvents: [String] = []
      var navOutcome: Result<NavigationResult, any Error>?
      var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Locked(State())

    func markEmitted() {
      notify { $0.emitted = true }
    }

    func recordWaitCheck(_ loaderID: String) {
      notify { $0.waitChecks.append(loaderID) }
    }

    func recordEventProcessed(_ method: String) {
      notify { $0.processedEvents.append(method) }
    }

    func markNavCompleted(_ outcome: Result<NavigationResult, any Error>) {
      notify { $0.navOutcome = outcome }
    }

    func waitCheckCount(for loaderID: String) -> Int {
      state.withLock { $0.waitChecks.filter { $0 == loaderID }.count }
    }

    func processedEventCount(for method: String) -> Int {
      state.withLock { $0.processedEvents.filter { $0 == method }.count }
    }

    private func notify(_ update: (inout State) -> Void) {
      let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
        update(&state)
        let list = Array(state.waiters.values)
        state.waiters.removeAll()
        return list
      }
      for waiter in waiters { waiter.resume() }
    }

    func waitUntil(
      deadline: ContinuousClock.Instant,
      description: String,
      predicate: @Sendable (Bool, [String], [String]) -> Bool
    ) async throws {
      while true {
        let (done, earlyOutcome) = state.withLock { state -> (Bool, Result<NavigationResult, any Error>?) in
          if let outcome = state.navOutcome {
            return (false, outcome)
          }
          return (predicate(state.emitted, state.waitChecks, state.processedEvents), nil)
        }
        if let earlyOutcome {
          switch earlyOutcome {
          case .success(let result):
            throw WebTestError(
              "Navigation completed prematurely (status: \(String(describing: result.status))) while waiting for \(description).")
          case .failure(let error):
            throw WebTestError("Navigation failed early while waiting for \(description): \(error)")
          }
        }
        if done { return }
        let remaining = deadline - ContinuousClock.now
        guard remaining > .zero else {
          throw WebTestError("Timed out waiting for \(description).")
        }
        let waiterID = UUID()
        await withTaskCancellationHandler {
          await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let wakeImmediately = state.withLock { state -> Bool in
              if state.navOutcome != nil || predicate(state.emitted, state.waitChecks, state.processedEvents) {
                return true
              }
              state.waiters[waiterID] = continuation
              return false
            }
            if wakeImmediately {
              continuation.resume()
              return
            }
            Task.detached { [weak self] in
              try? await Task.sleep(for: remaining)
              guard let self else { return }
              let pending = self.state.withLock { $0.waiters.removeValue(forKey: waiterID) }
              pending?.resume()
            }
          }
        } onCancel: {
          let pending = state.withLock { $0.waiters.removeValue(forKey: waiterID) }
          pending?.resume()
        }
        try Task.checkCancellation()
      }
    }
  }

  @Test
  func f60SupersededLoadBetweenPollsWaitsForReplacementAndReturnsReplacementStatus() async throws {
    let session = MockChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "about:blank"]]]
      }
      return [:]
    }
    let barrier = NavigationBarrier()
    let chromePage = ChromePage(
      session: session,
      targetID: "t1",
      sessionID: "s1",
      onEventProcessed: { event in barrier.recordEventProcessed(event.method) },
      onWaitCheck: { loaderID in barrier.recordWaitCheck(loaderID) })
    try await chromePage.initialize()

    // Emit the exact race sequence atomically BEFORE Page.navigate returns so
    // the very first poll observes both load(A) and frameNavigated(B), using a
    // realistic timestamp-only Page.loadEventFired (Chrome sends no loaderId):
    //   response(A, 200) -> init(A) -> load(A) -> loadEventFired(timestamp) -> frameNavigated(B)
    session.setSendHandler { [session, barrier] method, _, _ in
      if method == "Page.navigate" {
        session.emit(
          method: "Network.responseReceived",
          params: [
            "requestId": "req-A",
            "type": "Document",
            "frameId": "main-frame",
            "loaderId": "A",
            "response": ["status": 200, "statusText": "OK", "url": "https://example.test/start"],
          ])
        session.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "main-frame", "loaderId": "A", "name": "init"])
        session.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "main-frame", "loaderId": "A", "name": "load"])
        session.emit(
          method: "Page.loadEventFired",
          params: ["timestamp": 100.5])
        session.emit(
          method: "Page.frameNavigated",
          params: ["frame": ["id": "main-frame", "loaderId": "B", "url": "https://example.test/final"]])
        barrier.markEmitted()
        return ["frameId": "main-frame", "loaderId": "A"]
      }
      return [:]
    }

    let navTask = Task {
      do {
        let result = try await chromePage.navigate(
          to: URL(string: "https://example.test/start")!,
          waitUntil: .load,
          timeout: .seconds(3))
        barrier.markNavCompleted(.success(result))
        return result
      } catch {
        barrier.markNavCompleted(.failure(error))
        throw error
      }
    }

    let result: NavigationResult
    do {
      let deadline = ContinuousClock.now + .seconds(2)
      // Wait deterministically until Page.navigate emits A+B and waitFor has
      // transitioned to waiting on replacement loader B (raced against navTask
      // failing or completing early and bounded by deadline).
      try await barrier.waitUntil(deadline: deadline, description: "supersession to loader B") { emitted, waitChecks, _ in
        emitted && waitChecks.contains("B")
      }

      let loadFiredBefore = barrier.processedEventCount(for: "Page.loadEventFired")
      let lifecycleBefore = barrier.processedEventCount(for: "Page.lifecycleEvent")
      let bChecksBefore = barrier.waitCheckCount(for: "B")

      // A stray late lifecycle event on A and a realistic loaderless
      // timestamp-only Page.loadEventFired from A arriving AFTER B starts must
      // never roll active loader back to A or prematurely complete B.
      session.emit(
        method: "Page.lifecycleEvent",
        params: ["frameId": "main-frame", "loaderId": "A", "name": "networkIdle"])
      session.emit(
        method: "Page.loadEventFired",
        params: ["timestamp": 101.25])

      // Explicit processing barrier: confirm the driver processed both stale
      // events AND completed a subsequent waitFor poll on B without finishing.
      try await barrier.waitUntil(
        deadline: deadline,
        description: "driver processing stale loadEventFired on loader B"
      ) { _, waitChecks, processed in
        let loadFiredCount = processed.filter { $0 == "Page.loadEventFired" }.count
        let lifecycleCount = processed.filter { $0 == "Page.lifecycleEvent" }.count
        let bCheckCount = waitChecks.filter { $0 == "B" }.count
        return loadFiredCount > loadFiredBefore && lifecycleCount > lifecycleBefore && bCheckCount > bChecksBefore
      }

      // Now finish replacement document B with status 201 via B's genuine
      // main-frame Page.lifecycleEvent(name: "load", loaderId: "B").
      session.emit(
        method: "Network.responseReceived",
        params: [
          "requestId": "req-B",
          "type": "Document",
          "frameId": "main-frame",
          "loaderId": "B",
          "response": ["status": 201, "statusText": "Created", "url": "https://example.test/final"],
        ])
      session.emit(
        method: "Page.lifecycleEvent",
        params: ["frameId": "main-frame", "loaderId": "B", "name": "load"])

      result = try await navTask.value
    } catch {
      navTask.cancel()
      _ = try? await navTask.value
      throw error
    }
    #expect(result.status == 201)
  }

  @Test
  func f12NavigationBarrierFailsImmediatelyWhenNavigationThrowsEarly() async throws {
    let session = MockChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "about:blank"]]]
      }
      if method == "Page.navigate" {
        throw WebTestError("simulated early navigation failure")
      }
      return [:]
    }
    let barrier = NavigationBarrier()
    let chromePage = ChromePage(session: session, targetID: "t-early", sessionID: "s1")
    try await chromePage.initialize()

    let navTask = Task {
      do {
        let result = try await chromePage.navigate(
          to: URL(string: "https://example.test/fail")!,
          waitUntil: .load,
          timeout: .seconds(3))
        barrier.markNavCompleted(.success(result))
        return result
      } catch {
        barrier.markNavCompleted(.failure(error))
        throw error
      }
    }

    let start = ContinuousClock.now
    var caught: WebTestError?
    do {
      try await barrier.waitUntil(
        deadline: ContinuousClock.now + .seconds(5),
        description: "mock emit that never arrives"
      ) { emitted, _, _ in emitted }
      Issue.record("Expected barrier to fail immediately when navigation task throws early")
    } catch let error as WebTestError {
      caught = error
    }
    navTask.cancel()
    _ = try? await navTask.value
    let elapsed = ContinuousClock.now - start

    let message = try #require(caught?.message)
    #expect(message.contains("simulated early navigation failure"))
    #expect(elapsed < .seconds(1), "Barrier waited instead of failing immediately on early task error: \(elapsed)")
  }

  @Test
  func f60SupersededDocumentStatusIsNeverReturnedWhenReplacementHasNoHTTPStatus() async throws {
    let session = MockChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "about:blank"]]]
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t2", sessionID: "s1")
    try await chromePage.initialize()

    session.setSendHandler { [session] method, _, _ in
      if method == "Page.navigate" {
        session.emit(
          method: "Network.responseReceived",
          params: [
            "requestId": "req-A",
            "type": "Document",
            "frameId": "main-frame",
            "loaderId": "A",
            "response": ["status": 302, "statusText": "Found", "url": "https://example.test/redirect"],
          ])
        // B replaces A even without A emitting init, then B loads with no HTTP status.
        session.emit(
          method: "Page.frameNavigated",
          params: ["frame": ["id": "main-frame", "loaderId": "B", "url": "data:text/html,ok"]])
        session.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "main-frame", "loaderId": "B", "name": "load"])
        return ["frameId": "main-frame", "loaderId": "A"]
      }
      return [:]
    }

    let result = try await chromePage.navigate(
      to: URL(string: "https://example.test/redirect")!,
      waitUntil: .load,
      timeout: .seconds(2))
    #expect(result.status == nil)
  }

  @Test
  func f60ChainedSupersessionsHonorOneAbsoluteNavigationDeadline() async throws {
    let session = MockChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "about:blank"]]]
      }
      if method == "Page.navigate" {
        return ["frameId": "main-frame", "loaderId": "A"]
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t3", sessionID: "s1")
    try await chromePage.initialize()

    // Emit a fresh supersession every 40ms so any implementation that resets
    // the deadline on supersession would hang far past 160ms.
    let emitter = Task {
      for index in 1...12 {
        try? await Task.sleep(for: .milliseconds(40))
        if Task.isCancelled { return }
        session.emit(
          method: "Page.frameNavigated",
          params: [
            "frame": .object([
              "id": .string("main-frame"),
              "loaderId": .string("R\(index)"),
              "url": .string("https://example.test/r\(index)"),
            ])
          ])
      }
    }
    defer { emitter.cancel() }

    let start = ContinuousClock.now
    var timeoutError: WebTestError?
    do {
      _ = try await chromePage.navigate(
        to: URL(string: "https://example.test/loop")!,
        waitUntil: .load,
        timeout: .milliseconds(160))
      Issue.record("Expected chained supersessions without load to time out under one deadline")
    } catch let error as WebTestError {
      timeoutError = error
    }
    let elapsed = ContinuousClock.now - start

    let message = try #require(timeoutError?.message)
    #expect(message.contains("Timed out"))
    #expect(elapsed < .milliseconds(700), "Supersessions reset the navigation deadline: elapsed \(elapsed)")
  }
}
