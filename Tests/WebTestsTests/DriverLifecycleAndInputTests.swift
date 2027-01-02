import Foundation
import Testing
@testable import WebTests
@testable import WebTestsTesting

/// Unit tests for Chrome page close listener retention, Safari lifecycle cleanup,
/// cancellation/close-aware `AsyncGate`, and Safari WebDriver mouse input ordering
/// and coordinate validation. Zero browser or driver processes are launched.
@Suite("Driver lifecycle and input handling")
struct DriverLifecycleAndInputTests {

  // MARK: - Test Doubles

  private final class RecordingChromeSession: ChromeSession, @unchecked Sendable {
    private struct State {
      var healthy = true
      var listeners: [String: [CDPConnection.Listener]] = [:]
      var closeAttempts = 0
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

    var closeTargetAttempts: Int {
      state.withLock { $0.closeAttempts }
    }

    func setHealthy(_ healthy: Bool) {
      state.withLock { $0.healthy = healthy }
    }

    func setSendHandler(_ handler: @escaping @Sendable (String, JSONValue, String?) async throws -> JSONValue) {
      state.withLock { $0.sendHandler = handler }
    }

    func listenerCount(for sessionID: String?) -> Int {
      state.withLock { ($0.listeners[sessionID ?? ""] ?? []).count }
    }

    func send(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
      if method == "Target.closeTarget" {
        state.withLock { $0.closeAttempts += 1 }
      }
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

  private struct RecordedSafariCommand: Sendable {
    let method: String
    let path: String
    let body: JSONValue?
  }

  private final class RecordingSafariSession: SafariSessionTransport, @unchecked Sendable {
    private let commands = Locked<[RecordedSafariCommand]>([])

    var recorded: [RecordedSafariCommand] {
      commands.current
    }

    func clear() {
      commands.withLock { $0.removeAll() }
    }

    func command(_ method: String, _ path: String, _ body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
      commands.withLock { $0.append(RecordedSafariCommand(method: method, path: path, body: body)) }
      if path == "execute/async" {
        return ["__webTestsValue": true]
      }
      return .null
    }
  }

  private static func waitUntil(
    timeout: Duration = .seconds(2),
    _ condition: @escaping @Sendable () -> Bool
  ) async -> Bool {
    let deadline = Deadline(timeout)
    while !condition() {
      if deadline.hasPassed { return false }
      try? await Task.sleep(for: .milliseconds(5))
    }
    return true
  }

  // MARK: - ChromePage Close Listener Lifecycle

  @Test
  func chromePageCloseKeepsListenersOnTransientCloseFailureAndDetachesOnRetrySuccess() async throws {
    let session = RecordingChromeSession { method, _, _ in
      switch method {
      case "Page.getFrameTree":
        return ["frameTree": ["frame": ["id": "main", "loaderId": "L0", "url": "https://example.test/"]]]
      case "Target.closeTarget":
        throw CDPError(method: "Target.closeTarget", code: -32000, message: "temporary target busy")
      default:
        return [:]
      }
    }

    let page = ChromePage(session: session, targetID: "target-1", sessionID: "s1")
    try await page.initialize()
    #expect(session.listenerCount(for: "s1") == 1)

    // Transient failure while session stays healthy resets closed=false and MUST keep listeners attached.
    await page.close(timeout: .milliseconds(200))
    #expect(session.closeTargetAttempts == 1)
    #expect(session.listenerCount(for: "s1") == 1)

    // Subsequent CDP events are still observed after the failed close attempt.
    session.emit(
      method: "Runtime.consoleAPICalled",
      params: ["type": "error", "args": [["value": "still listening"]]],
      sessionID: "s1")
    let diagnostics = try await page.drainDiagnostics()
    #expect(diagnostics.count == 1)
    #expect(diagnostics.first?.message == "still listening")

    // Retry succeeds and detaches CDP listeners.
    session.setSendHandler { _, _, _ in [:] }
    await page.close(timeout: .milliseconds(200))
    #expect(session.closeTargetAttempts == 2)
    #expect(session.listenerCount(for: "s1") == 0)

    // Subsequent close calls are no-ops.
    await page.close(timeout: .milliseconds(200))
    #expect(session.closeTargetAttempts == 2)
  }

  @Test
  func chromePageCloseDetachesListenersWhenTargetAlreadyGoneOrSessionUnhealthy() async throws {
    let goneSession = RecordingChromeSession { method, _, _ in
      switch method {
      case "Page.getFrameTree":
        return ["frameTree": ["frame": ["id": "main", "loaderId": "L0", "url": "https://example.test/"]]]
      case "Target.closeTarget":
        throw CDPError(method: "Target.closeTarget", code: -32000, message: "No target with given id")
      default:
        return [:]
      }
    }
    let gonePage = ChromePage(session: goneSession, targetID: "target-gone", sessionID: "s-gone")
    try await gonePage.initialize()
    await gonePage.close(timeout: .milliseconds(200))
    #expect(goneSession.listenerCount(for: "s-gone") == 0)
    await gonePage.close(timeout: .milliseconds(200))
    #expect(goneSession.closeTargetAttempts == 1)

    let deadSession = RecordingChromeSession { method, _, _ in
      if method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main", "loaderId": "L0", "url": "https://example.test/"]]]
      }
      return [:]
    }
    let deadPage = ChromePage(session: deadSession, targetID: "target-dead", sessionID: "s-dead")
    try await deadPage.initialize()
    deadSession.setHealthy(false)
    await deadPage.close(timeout: .milliseconds(200))
    #expect(deadSession.closeTargetAttempts == 0)
    #expect(deadSession.listenerCount(for: "s-dead") == 0)
  }

  // MARK: - AsyncGate Cancellation & Close + SafariBrowser Cleanup

  @Test
  func asyncGateWakesCancelledAndClosedWaitersWithoutDeadlock() async throws {
    let gate = AsyncGate()
    try await gate.acquire()

    let cancelledWaiter = Task {
      try await gate.acquire()
    }
    let nextWaiter = Task {
      try await gate.acquire()
      gate.release()
    }

    let twoQueued = await Self.waitUntil { gate.waiterCount == 2 }
    #expect(twoQueued)

    // Cancelling the first waiter wakes it immediately and preserves FIFO handoff to the second waiter.
    cancelledWaiter.cancel()
    do {
      try await cancelledWaiter.value
      Issue.record("Expected cancelled AsyncGate waiter to throw CancellationError")
    } catch is CancellationError {}

    let oneRemaining = await Self.waitUntil { gate.waiterCount == 1 }
    #expect(oneRemaining)

    gate.release()
    try await nextWaiter.value

    // Closing the gate wakes all queued waiters and rejects future acquires.
    try await gate.acquire()
    let closedWaiterA = Task { try await gate.acquire() }
    let closedWaiterB = Task { try await gate.acquire() }
    let bothQueued = await Self.waitUntil { gate.waiterCount == 2 }
    #expect(bothQueued)

    gate.close()

    for waiter in [closedWaiterA, closedWaiterB] {
      do {
        try await waiter.value
        Issue.record("Expected closed AsyncGate waiter to throw")
      } catch is WebTestError {}
    }

    do {
      try await gate.acquire()
      Issue.record("Expected acquire on closed AsyncGate to throw")
    } catch is WebTestError {}

    // Releasing an already-held token after close stays safe and idempotent.
    gate.release()
  }

  @Test
  func safariBrowserCloseUnregistersCleanupWakesWaitersAndInvalidatesClient() async throws {
    let client = WebDriverClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let browser = SafariBrowser(client: client, process: Process())
    ExitCleanup.register(browser)
    #expect(ExitCleanup.isRegistered(browser))

    try await browser.gate.acquire()
    let queuedWaiter = Task {
      try await browser.gate.acquire()
    }
    let waiterParked = await Self.waitUntil { browser.gate.waiterCount == 1 }
    #expect(waiterParked)

    await browser.close()

    #expect(!ExitCleanup.isRegistered(browser))
    #expect(!browser.isHealthy)

    do {
      try await queuedWaiter.value
      Issue.record("Expected SafariBrowser.close() to wake queued gate waiters with an error")
    } catch is WebTestError {}

    // Invalidated URLSession rejects subsequent commands immediately.
    do {
      _ = try await client.command("GET", "status", timeout: 5)
      Issue.record("Expected invalidated WebDriverClient session to fail commands")
    } catch {}
  }

  // MARK: - SafariPage Mouse Ordering, Empty-Batch Skipping & Coordinate Validation

  @Test
  func safariPageDispatchMousePreservesActionOrderAroundWheelAndSkipsEmptyPointerPost() async throws {
    let session = RecordingSafariSession()
    let page = SafariPage(session: session)

    // Interleaved pointer -> wheel -> pointer dispatches in exact sequence.
    try await page.dispatchMouse([
      .move(x: 10.4, y: 20.6),
      .wheel(x: 10, y: 20, deltaX: 0, deltaY: 120),
      .down(x: 10, y: 20, button: .left, clickCount: 1),
      .up(x: 10, y: 20, button: .left, clickCount: 1),
    ])

    let actionPosts = session.recorded.filter { $0.method == "POST" && $0.path == "actions" }
    #expect(actionPosts.count == 3)

    #expect(actionPosts[0].body?["actions"][0]["type"].string == "pointer")
    let firstSteps = actionPosts[0].body?["actions"][0]["actions"].array ?? []
    #expect(firstSteps.count == 1)
    #expect(firstSteps[0]["type"].string == "pointerMove")
    #expect(firstSteps[0]["x"].int == 10)
    #expect(firstSteps[0]["y"].int == 21)

    #expect(actionPosts[1].body?["actions"][0]["type"].string == "wheel")
    let wheelSteps = actionPosts[1].body?["actions"][0]["actions"].array ?? []
    #expect(wheelSteps.count == 1)
    #expect(wheelSteps[0]["type"].string == "scroll")
    #expect(wheelSteps[0]["deltaY"].int == 120)

    #expect(actionPosts[2].body?["actions"][0]["type"].string == "pointer")
    let finalSteps = actionPosts[2].body?["actions"][0]["actions"].array ?? []
    #expect(finalSteps.map { $0["type"].string } == ["pointerMove", "pointerDown", "pointerMove", "pointerUp"])

    // Wheel-only dispatch sends only the wheel POST (no trailing empty pointer `actions: []`).
    session.clear()
    try await page.dispatchMouse([.wheel(x: 50, y: 60, deltaX: -15, deltaY: 80)])
    let wheelOnlyPosts = session.recorded.filter { $0.method == "POST" && $0.path == "actions" }
    #expect(wheelOnlyPosts.count == 1)
    #expect(wheelOnlyPosts[0].body?["actions"][0]["type"].string == "wheel")

    // Empty mouse action list sends zero commands.
    session.clear()
    try await page.dispatchMouse([])
    #expect(session.recorded.isEmpty)
  }

  @Test
  func safariPageDispatchMouseRejectsNonFiniteAndOutOfRangeCoordinatesWithoutDispatching() async throws {
    let session = RecordingSafariSession()
    let page = SafariPage(session: session)

    let invalidSequences: [[MouseAction]] = [
      [.move(x: .nan, y: 10)],
      [.move(x: 10, y: .infinity)],
      [.down(x: -.infinity, y: 0, button: .left, clickCount: 1)],
      [.up(x: 0, y: .nan, button: .left, clickCount: 1)],
      [.wheel(x: 0, y: 0, deltaX: .nan, deltaY: 10)],
      [.wheel(x: 0, y: 0, deltaX: 0, deltaY: .infinity)],
      [.move(x: 10, y: 20), .wheel(x: 1e30, y: 0, deltaX: 0, deltaY: 1)],
    ]

    for sequence in invalidSequences {
      session.clear()
      do {
        try await page.dispatchMouse(sequence)
        Issue.record("Expected non-finite or out-of-range coordinate to throw WebTestError")
      } catch is WebTestError {}
      #expect(session.recorded.isEmpty)
    }
  }

  // MARK: - WebDriverClient HTTP/JSON Validation & SafariPage Error Classification

  private final class StubWebDriverURLProtocol: URLProtocol, @unchecked Sendable {
    static let handlers = Locked<[String: @Sendable (URLRequest) -> (status: Int, body: Data)]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
      guard let url = request.url, let host = url.host,
        let handler = Self.handlers.withLock({ $0[host] })
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      let result = handler(request)
      let response = HTTPURLResponse(
        url: url,
        statusCode: result.status,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json; charset=utf-8"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: result.body)
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private final class ThrowingSafariSession: SafariSessionTransport, @unchecked Sendable {
    private let errorToThrow: Locked<any Error>

    init(_ error: any Error) {
      self.errorToThrow = Locked(error)
    }

    func setError(_ error: any Error) {
      errorToThrow.withLock { $0 = error }
    }

    func command(_ method: String, _ path: String, _ body: JSONValue?, timeout: TimeInterval) async throws -> JSONValue {
      throw errorToThrow.current
    }
  }

  @Test
  func webDriverClientRejectsNon2xxAndInvalidJSONWhileSurfacingWebDriverError() async throws {
    let host = "wd-\(UUID().uuidString.lowercased()).invalid"
    let baseURL = URL(string: "http://\(host)")!
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubWebDriverURLProtocol.self]
    let session = URLSession(configuration: config)
    let client = WebDriverClient(baseURL: baseURL, session: session)
    defer {
      _ = StubWebDriverURLProtocol.handlers.withLock { $0.removeValue(forKey: host) }
      client.close()
    }

    func stub(status: Int, body: String) {
      let data = Data(body.utf8)
      StubWebDriverURLProtocol.handlers.withLock { $0[host] = { _ in (status, data) } }
    }

    // 1. Valid 2xx WebDriver responses succeed (including {"value": null}).
    stub(status: 200, body: #"{"value":{"ready":true}}"#)
    let ready = try await client.command("GET", "status")
    #expect(ready["ready"].bool == true)

    stub(status: 200, body: #"{"value":null}"#)
    let nullValue = try await client.command("POST", "url", ["url": "about:blank"])
    #expect(nullValue.isNull)

    // 2. Structured W3C WebDriver error on HTTP 500 surfaces as WebDriverError.
    stub(status: 500, body: #"{"value":{"error":"javascript error","message":"ReferenceError: missing"}}"#)
    do {
      _ = try await client.command("POST", "execute/async", [:])
      Issue.record("Expected structured WebDriver error to throw WebDriverError")
    } catch let error as WebDriverError {
      #expect(error.error == "javascript error")
      #expect(error.message == "ReferenceError: missing")
    }

    // 3. Non-2xx with non-JSON body throws WebTestError (never returns .null).
    stub(status: 502, body: "<html>Bad Gateway</html>")
    do {
      _ = try await client.command("GET", "status")
      Issue.record("Expected HTTP 502 HTML body to throw WebTestError")
    } catch let error as WebTestError {
      #expect(error.message.contains("HTTP 502"))
    }

    // 4. Non-2xx with JSON body lacking a WebDriver error string throws WebTestError.
    stub(status: 500, body: #"{"value":null}"#)
    do {
      _ = try await client.command("GET", "status")
      Issue.record("Expected HTTP 500 without WebDriver error to throw WebTestError")
    } catch let error as WebTestError {
      #expect(error.message.contains("HTTP 500"))
    }

    // 5. 2xx with invalid JSON throws WebTestError.
    stub(status: 200, body: "not-json")
    do {
      _ = try await client.command("GET", "status")
      Issue.record("Expected invalid JSON on HTTP 200 to throw WebTestError")
    } catch let error as WebTestError {
      #expect(error.message.contains("invalid JSON"))
    }

    // 6. 2xx JSON object missing the required "value" envelope throws WebTestError.
    stub(status: 200, body: #"{"other":1}"#)
    do {
      _ = try await client.command("GET", "status")
      Issue.record("Expected malformed WebDriver JSON missing value to throw WebTestError")
    } catch let error as WebTestError {
      #expect(error.message.contains("value"))
    }
  }

  @Test
  func safariPageEvaluateTreatsGenericJavaScriptErrorAsNonTransient() async throws {
    let session = ThrowingSafariSession(
      WebDriverError(error: "javascript error", message: "SyntaxError: Unexpected token"))
    let page = SafariPage(session: session)

    do {
      _ = try await page.evaluate("1 +")
      Issue.record("Expected generic javascript error to throw JavaScriptError")
    } catch let error as JavaScriptError {
      #expect(!error.isTransient)
      #expect(error.message.contains("SyntaxError"))
    }

    session.setError(WebDriverError(error: "no such window", message: "window navigated"))
    do {
      _ = try await page.evaluate("document.title")
      Issue.record("Expected no such window error to throw JavaScriptError")
    } catch let error as JavaScriptError {
      #expect(error.isTransient)
    }
  }

  // MARK: - Safari Context Retain Cycle, Disposal Failure & Network-Idle Limitation

  @Test
  func safariContextCloseBreaksPageRetainCycleAndRefusesPostCloseNewPage() async throws {
    let client = WebDriverClient { method, path, _, _ in
      switch (method, path) {
      case ("POST", "session"):
        return ["sessionId": "safari-cycle-1"]
      default:
        return [:]
      }
    }
    let browser = SafariBrowser(client: client)

    weak var weakContext: SafariContext?
    weak var weakPage: SafariPage?

    do {
      let contextDriver = try await browser.newContext()
      let safariContext = try #require(contextDriver as? SafariContext)
      weakContext = safariContext
      let pageDriver = try await safariContext.newPage()
      let safariPage = try #require(pageDriver as? SafariPage)
      weakPage = safariPage

      await safariContext.close()

      do {
        _ = try await safariContext.newPage()
        Issue.record("Expected closed SafariContext.newPage() to throw")
      } catch is WebTestError {}
    }

    #expect(weakPage == nil)
    #expect(weakContext == nil)
    #expect(browser.isHealthy)
  }

  @Test
  func safariDisposalFailureInvalidatesBrowserBeforeGateReleaseAndEvictsFromPool() async throws {
    let sessionPosts = Locked(0)
    let firstClient = WebDriverClient { method, path, _, _ in
      switch (method, path) {
      case ("POST", "session"):
        sessionPosts.withLock { $0 += 1 }
        return ["sessionId": "safari-stuck-1"]
      case ("DELETE", "session/safari-stuck-1"):
        throw WebTestError("safaridriver refused DELETE")
      default:
        return [:]
      }
    }
    let secondClient = WebDriverClient { method, path, _, _ in
      switch (method, path) {
      case ("POST", "session"):
        return ["sessionId": "safari-fresh-2"]
      default:
        return [:]
      }
    }
    let firstSafari = SafariBrowser(client: firstClient)
    let secondSafari = SafariBrowser(client: secondClient)
    let launches = Locked(0)
    let pool = BrowserPool { _, _ in
      let count = launches.withLock { n -> Int in
        n += 1
        return n
      }
      return Browser(driver: count == 1 ? firstSafari : secondSafari)
    }

    let options = Browser.LaunchOptions()
    let browser1 = try await pool.browser(.safari, options: options)
    let context = try await browser1.newContext()
    #expect(sessionPosts.current == 1)

    // Queue a second caller waiting on the single-session gate while context 1 is open.
    let queuedContextTask = Task {
      try await firstSafari.newContext()
    }
    let waiterQueued = await Self.waitUntil { firstSafari.gate.waiterCount == 1 }
    #expect(waiterQueued)

    let cleanedUp = await closeUncanceled(
      context, browser: browser1, engine: .safari, options: options, pool: pool, timeout: .seconds(5))

    #expect(!cleanedUp)
    #expect(context.disposalFailed)
    #expect(!firstSafari.isHealthy)
    // The queued waiter MUST wake up seeing the invalidated browser instead of posting a second session.
    do {
      _ = try await queuedContextTask.value
      Issue.record("Expected queued Safari newContext() waiter to fail after invalidation")
    } catch is WebTestError {}
    #expect(sessionPosts.current == 1)

    let stillCached = await pool.hasCachedBrowser(.safari, options: options, matching: browser1)
    #expect(!stillCached)

    let browser2 = try await pool.browser(.safari, options: options)
    #expect(browser2.driver === secondSafari)
    #expect(launches.current == 2)
  }

  @Test
  func safariFailedSessionConfigurationInvalidatesBrowserWhenCleanupDeleteFails() async throws {
    let deleteAttempts = Locked(0)
    let client = WebDriverClient { method, path, _, _ in
      switch (method, path) {
      case ("POST", "session"):
        return ["sessionId": "safari-cfg-1"]
      case ("POST", "session/safari-cfg-1/timeouts"):
        throw WebTestError("timeouts rejected")
      case ("DELETE", "session/safari-cfg-1"):
        deleteAttempts.withLock { $0 += 1 }
        throw WebTestError("delete failed after configure error")
      default:
        return [:]
      }
    }
    let browser = SafariBrowser(client: client)

    do {
      _ = try await browser.newContext()
      Issue.record("Expected newContext() to throw on timeouts failure")
    } catch let error as WebTestError {
      #expect(error.message.contains("timeouts rejected"))
    }
    #expect(deleteAttempts.current == 1)
    #expect(!browser.isHealthy)

    // Gate was released AFTER invalidation, so a subsequent call fails fast instead of hanging.
    do {
      _ = try await browser.newContext()
      Issue.record("Expected subsequent newContext() on invalidated SafariBrowser to throw")
    } catch let error as WebTestError {
      #expect(error.message.contains("unhealthy"))
    }
  }

  @Test
  func safariNetworkIdleThrowsExplicitEngineLimitation() async throws {
    let browser = SafariBrowser(client: WebDriverClient { _, _, _, _ in [:] })
    #expect(!browser.capabilities.networkIdleDetection)

    let session = RecordingSafariSession()
    let page = SafariPage(session: session)

    do {
      try await page.waitForLoadState(.networkIdle, timeout: .seconds(1))
      Issue.record("Expected Safari waitForLoadState(.networkIdle) to throw EngineLimitation")
    } catch let limitation as EngineLimitation {
      #expect(limitation.engine == .safari)
    }

    do {
      _ = try await page.navigate(to: URL(string: "https://example.test/")!, waitUntil: .networkIdle, timeout: .seconds(1))
      Issue.record("Expected Safari navigate(waitUntil: .networkIdle) to throw EngineLimitation")
    } catch let limitation as EngineLimitation {
      #expect(limitation.engine == .safari)
    }

    do {
      _ = try await page.reload(waitUntil: .networkIdle, timeout: .seconds(1))
      Issue.record("Expected Safari reload(waitUntil: .networkIdle) to throw EngineLimitation")
    } catch let limitation as EngineLimitation {
      #expect(limitation.engine == .safari)
    }
    #expect(session.recorded.isEmpty)
  }
}
