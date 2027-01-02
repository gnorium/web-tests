import Foundation
import Testing
@testable import WebTests
@testable import WebTestsTesting

/// Deterministic unit tests for Chrome driver CDP response handling, pool eviction,
/// navigation barriers, monotonic deadlines, and input state unwinding:
/// - Zero Chrome launches and zero Safari launches.
/// - All waits use deterministic signals and bounded monotonic deadlines.
@Suite("Chrome driver, CDP late-success cleanup, pool and input state")
struct ChromeDriverTests {

  // MARK: - Helpers & Test Doubles

  private struct RecordedCDPCommand: Sendable {
    let id: Int
    let method: String
    let params: JSONValue
    let sessionID: String?
  }

  private final class Signal<Value: Sendable>: @unchecked Sendable {
    private struct State {
      var values: [Value] = []
      var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    }

    private let state = Locked(State())

    func push(_ value: Value) {
      let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
        state.values.append(value)
        let list = Array(state.waiters.values)
        state.waiters.removeAll()
        return list
      }
      for waiter in waiters { waiter.resume() }
    }

    var all: [Value] {
      state.withLock { $0.values }
    }

    func wait(
      timeout: Duration = .seconds(2),
      description: String,
      until predicate: @Sendable ([Value]) -> Bool
    ) async throws -> [Value] {
      let deadline = ContinuousClock.now + timeout
      while true {
        let current = state.withLock { $0.values }
        if predicate(current) { return current }
        let remaining = deadline - ContinuousClock.now
        guard remaining > .zero else {
          throw WebTestError("Timed out waiting for \(description).")
        }
        let waiterID = UUID()
        await withTaskCancellationHandler {
          await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
              if predicate(state.values) { return true }
              state.waiters[waiterID] = continuation
              return false
            }
            if ready {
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

  private final class MockChromeSession: ChromeSession, @unchecked Sendable {
    struct Call: Sendable {
      let method: String
      let params: JSONValue
      let sessionID: String?
      let timeout: Duration
      let uncanceled: Bool
    }

    private struct State {
      var healthy = true
      var calls: [Call] = []
      var listeners: [String: [CDPConnection.Listener]] = [:]
      var handler: @Sendable (Call) async throws -> JSONValue
    }

    let userAgent = "MockChrome/1.0"
    private let state: Locked<State>

    init(handler: @escaping @Sendable (Call) async throws -> JSONValue) {
      self.state = Locked(State(handler: handler))
    }

    var isHealthy: Bool {
      state.withLock { $0.healthy }
    }

    var calls: [Call] {
      state.withLock { $0.calls }
    }

    func setHealthy(_ healthy: Bool) {
      state.withLock { $0.healthy = healthy }
    }

    func setHandler(_ handler: @escaping @Sendable (Call) async throws -> JSONValue) {
      state.withLock { $0.handler = handler }
    }

    func send(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
      let call = Call(method: method, params: params, sessionID: sessionID, timeout: timeout, uncanceled: false)
      let handler = state.withLock { state -> @Sendable (Call) async throws -> JSONValue in
        state.calls.append(call)
        return state.handler
      }
      return try await handler(call)
    }

    func sendUncanceled(_ method: String, _ params: JSONValue, sessionID: String?, timeout: Duration) async throws -> JSONValue {
      let call = Call(method: method, params: params, sessionID: sessionID, timeout: timeout, uncanceled: true)
      let handler = state.withLock { state -> @Sendable (Call) async throws -> JSONValue in
        state.calls.append(call)
        return state.handler
      }
      return try await handler(call)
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
      for listener in listeners { listener(event) }
    }
  }

  private final class FakeBrowserDriver: BrowserDriver, @unchecked Sendable {
    let engine: BrowserEngine
    let capabilities = DriverCapabilities(
      touchEmulation: true, earlyErrorCapture: true, responseStatuses: true, parallelContexts: true)
    let tag: String
    private let state = Locked((healthy: true, closeCount: 0))

    init(engine: BrowserEngine = .chrome, tag: String) {
      self.engine = engine
      self.tag = tag
    }

    var isHealthy: Bool { state.withLock { $0.healthy } }
    var closeCount: Int { state.withLock { $0.closeCount } }

    func newContext() async throws -> any ContextDriver {
      throw WebTestError("unused")
    }

    func close() async {
      state.withLock {
        $0.healthy = false
        $0.closeCount += 1
      }
    }
  }

  private static func decodeCommand(_ text: String) -> RecordedCDPCommand? {
    guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)),
      let id = value["id"].int,
      let method = value["method"].string
    else { return nil }
    return RecordedCDPCommand(id: id, method: method, params: value["params"], sessionID: value["sessionId"].string)
  }

  private static func replySuccess(id: Int, result: JSONValue) -> String {
    JSONValue.object(["id": JSONValue(id), "result": result]).jsonText
  }

  private static func replyError(id: Int, code: Int = -32000, message: String) -> String {
    JSONValue.object(["id": JSONValue(id), "error": ["code": JSONValue(code), "message": .string(message)]]).jsonText
  }

  // MARK: - Atomic Response Classification & Late-Success Cleanup

  @Test
  func f03CDPConnectionInvokesLateSuccessHandlerExactlyOnceAfterTimeout() async throws {
    let commands = Signal<RecordedCDPCommand>()
    let connection = CDPConnection(
      lateHandlerTTL: .seconds(10),
      sendFrame: { text, done in
        if let command = Self.decodeCommand(text) {
          commands.push(command)
        }
        done(nil)
      })
    defer { connection.close() }

    let lateValues = Signal<String>()
    var timedOut = false
    do {
      _ = try await connection.send(
        "Target.createBrowserContext",
        ["disposeOnDetach": true],
        timeout: .milliseconds(20),
        onLateSuccess: { value in
          if let id = value["browserContextId"].string {
            lateValues.push(id)
          }
        })
      Issue.record("Expected send to time out before delayed response arrives")
    } catch is WebTestError {
      timedOut = true
    }
    #expect(timedOut)

    let sent = try await commands.wait(description: "createBrowserContext command") { !$0.isEmpty }
    let commandID = try #require(sent.first?.id)

    // Deliver delayed success twice; the late handler MUST fire exactly once.
    connection.receiveIncomingText(Self.replySuccess(id: commandID, result: ["browserContextId": "ctx-late-1"]))
    connection.receiveIncomingText(Self.replySuccess(id: commandID, result: ["browserContextId": "ctx-late-1"]))

    let observed = try await lateValues.wait(description: "late success handler") { !$0.isEmpty }
    #expect(observed == ["ctx-late-1"])
  }

  @Test
  func f03CDPConnectionSkipsLateSuccessOnInTimeSuccessDelayedErrorAndExpiry() async throws {
    let commands = Signal<RecordedCDPCommand>()
    let connection = CDPConnection(
      lateHandlerTTL: .milliseconds(35),
      sendFrame: { text, done in
        if let command = Self.decodeCommand(text) {
          commands.push(command)
        }
        done(nil)
      })
    defer { connection.close() }

    let lateInvocations = Locked(0)

    // 1. In-time success invokes ordinary continuation, NEVER late handler.
    let inTimeTask = Task {
      try await connection.send(
        "Target.createBrowserContext",
        timeout: .seconds(2),
        onLateSuccess: { _ in lateInvocations.withLock { $0 += 1 } })
    }
    let firstSent = try await commands.wait(description: "first command") { $0.count >= 1 }
    connection.receiveIncomingText(Self.replySuccess(id: firstSent[0].id, result: ["browserContextId": "ctx-ok"]))
    let firstResult = try await inTimeTask.value
    #expect(firstResult["browserContextId"].string == "ctx-ok")

    // 2. Timed-out command followed by delayed CDP error discards late handler.
    do {
      _ = try await connection.send(
        "Target.createBrowserContext",
        timeout: .milliseconds(15),
        onLateSuccess: { _ in lateInvocations.withLock { $0 += 1 } })
      Issue.record("Expected timeout on second command")
    } catch is WebTestError {}
    let secondSent = try await commands.wait(description: "second command") { $0.count >= 2 }
    connection.receiveIncomingText(Self.replyError(id: secondSent[1].id, message: "failed"))

    // 3. Timed-out command whose late handler expires past TTL becomes obsolete.
    do {
      _ = try await connection.send(
        "Target.createBrowserContext",
        timeout: .milliseconds(15),
        onLateSuccess: { _ in lateInvocations.withLock { $0 += 1 } })
      Issue.record("Expected timeout on third command")
    } catch is WebTestError {}
    let thirdSent = try await commands.wait(description: "third command") { $0.count >= 3 }
    let expiryDeadline = ContinuousClock.now + .seconds(2)
    while connection.pendingLateHandlerCount > 0 {
      guard ContinuousClock.now < expiryDeadline else {
        throw WebTestError("Timed out waiting for late-success handler TTL expiration.")
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    connection.receiveIncomingText(Self.replySuccess(id: thirdSent[2].id, result: ["browserContextId": "ctx-expired"]))

    // Verify none of the three scenarios invoked onLateSuccess.
    // Send a 4th in-time probe to flush the connection state cleanly.
    let probeTask = Task { try await connection.send("Browser.getVersion", timeout: .seconds(2)) }
    let fourthSent = try await commands.wait(description: "probe command") { $0.count >= 4 }
    connection.receiveIncomingText(Self.replySuccess(id: fourthSent[3].id, result: ["product": "Mock"]))
    _ = try await probeTask.value
    #expect(lateInvocations.current == 0)
  }

  @Test
  func f03ChromeBrowserDisposesLateBrowserContextOnTimeoutThenSuccess() async throws {
    let commands = Signal<RecordedCDPCommand>()
    let connectionBox = Locked<CDPConnection?>(nil)
    let connection = CDPConnection(
      lateHandlerTTL: .seconds(10),
      sendFrame: { text, done in
        done(nil)
        guard let command = Self.decodeCommand(text) else { return }
        commands.push(command)
        if command.method == "Target.disposeBrowserContext" {
          connectionBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
        }
      })
    connectionBox.withLock { $0 = connection }
    let browser = ChromeBrowser(connection: connection, createCommandTimeout: .milliseconds(25))
    defer {
      connection.close()
      connectionBox.withLock { $0 = nil }
    }

    var timedOut = false
    do {
      _ = try await browser.newContext()
      Issue.record("Expected newContext to time out")
    } catch is WebTestError {
      timedOut = true
    }
    #expect(timedOut)

    let sent = try await commands.wait(description: "Target.createBrowserContext") {
      $0.contains { $0.method == "Target.createBrowserContext" }
    }
    let createID = try #require(sent.first { $0.method == "Target.createBrowserContext" }?.id)

    // Delayed success arrives after timeout -> browser MUST dispose the leaked context once.
    connection.receiveIncomingText(Self.replySuccess(id: createID, result: ["browserContextId": "ctx-late-42"]))

    let allCommands = try await commands.wait(description: "Target.disposeBrowserContext for late context") { list in
      list.contains { $0.method == "Target.disposeBrowserContext" }
    }
    let disposals = allCommands.filter { $0.method == "Target.disposeBrowserContext" }
    #expect(disposals.count == 1)
    #expect(disposals.first?.params["browserContextId"].string == "ctx-late-42")
    #expect(browser.isHealthy)
  }

  @Test
  func f03ChromeContextClosesLateTargetOnTimeoutThenSuccess() async throws {
    let commands = Signal<RecordedCDPCommand>()
    let connectionBox = Locked<CDPConnection?>(nil)
    let connection = CDPConnection(
      lateHandlerTTL: .seconds(10),
      sendFrame: { text, done in
        done(nil)
        guard let command = Self.decodeCommand(text) else { return }
        commands.push(command)
        if command.method == "Target.closeTarget" {
          connectionBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: ["success": true]))
        }
      })
    connectionBox.withLock { $0 = connection }
    let browser = ChromeBrowser(connection: connection, createCommandTimeout: .milliseconds(25))
    let context = ChromeContext(browser: browser, contextID: "ctx-owner")
    defer {
      connection.close()
      connectionBox.withLock { $0 = nil }
    }

    var timedOut = false
    do {
      _ = try await context.newPage()
      Issue.record("Expected newPage to time out on Target.createTarget")
    } catch is WebTestError {
      timedOut = true
    }
    #expect(timedOut)

    let sent = try await commands.wait(description: "Target.createTarget") {
      $0.contains { $0.method == "Target.createTarget" }
    }
    let createID = try #require(sent.first { $0.method == "Target.createTarget" }?.id)

    // Delayed success arrives after timeout -> context MUST close the late target once.
    connection.receiveIncomingText(Self.replySuccess(id: createID, result: ["targetId": "target-late-99"]))

    let allCommands = try await commands.wait(description: "Target.closeTarget for late target") { list in
      list.contains { $0.method == "Target.closeTarget" }
    }
    let closes = allCommands.filter { $0.method == "Target.closeTarget" }
    #expect(closes.count == 1)
    #expect(closes.first?.params["targetId"].string == "target-late-99")
  }

  // MARK: - Failed Context Disposal Invalidates Browser & Evicts From Pool

  @Test
  func f09TwoImmediateDisposalErrorsInvalidateBrowserAndEvictFromPool() async throws {
    let disposeAttempts = Locked(0)
    let firstConnBox = Locked<CDPConnection?>(nil)
    let firstConn = CDPConnection(sendFrame: { text, done in
      done(nil)
      guard let command = Self.decodeCommand(text) else { return }
      switch command.method {
      case "Target.createBrowserContext":
        firstConnBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: ["browserContextId": "ctx-stuck"]))
      case "Target.disposeBrowserContext":
        disposeAttempts.withLock { $0 += 1 }
        firstConnBox.current?.receiveIncomingText(Self.replyError(id: command.id, message: "internal disposal failure"))
      default:
        firstConnBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
      }
    })
    firstConnBox.withLock { $0 = firstConn }

    let secondConnBox = Locked<CDPConnection?>(nil)
    let secondConn = CDPConnection(sendFrame: { text, done in
      done(nil)
      guard let command = Self.decodeCommand(text) else { return }
      secondConnBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
    })
    secondConnBox.withLock { $0 = secondConn }
    defer {
      firstConn.close()
      secondConn.close()
      firstConnBox.withLock { $0 = nil }
      secondConnBox.withLock { $0 = nil }
    }

    let firstChrome = ChromeBrowser(connection: firstConn, disposalRetryDelay: .milliseconds(1))
    let secondChrome = ChromeBrowser(connection: secondConn, disposalRetryDelay: .milliseconds(1))
    let launchCount = Locked(0)
    let pool = BrowserPool { _, _ in
      let attempt = launchCount.withLock { count -> Int in
        count += 1
        return count
      }
      return Browser(driver: attempt == 1 ? firstChrome : secondChrome)
    }

    let options = Browser.LaunchOptions(headless: true, chromePath: nil)
    let browser1 = try await pool.browser(.chrome, options: options)
    #expect(browser1.driver === firstChrome)
    let context = try await browser1.newContext()

    let cleanedUp = await closeUncanceled(
      context,
      browser: browser1,
      engine: .chrome,
      options: options,
      pool: pool,
      timeout: .seconds(5))

    #expect(!cleanedUp)
    #expect(disposeAttempts.current == 2)
    #expect(context.disposalFailed)
    #expect(!firstChrome.isHealthy)

    // Second close() must be a no-op because closed was NOT reset on final failure.
    await context.close()
    #expect(disposeAttempts.current == 2)

    let stillCached = await pool.hasCachedBrowser(.chrome, options: options, matching: browser1)
    #expect(!stillCached)

    // Subsequent pool acquisition launches a fresh healthy Chrome browser.
    let browser2 = try await pool.browser(.chrome, options: options)
    #expect(browser2.driver === secondChrome)
    #expect(launchCount.current == 2)
  }

  // MARK: - BrowserPool Canonical PoolKey Identity

  @Test
  func f10BrowserPoolIsolatesByNormalizedExecutablePathAndHeadlessMode() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("web-tests-poolkey-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let binA = tempDir.appendingPathComponent("chrome-a")
    let binB = tempDir.appendingPathComponent("chrome-b")
    let symlinkToA = tempDir.appendingPathComponent("chrome-a-link")
    try Data("stub".utf8).write(to: binA)
    try Data("stub".utf8).write(to: binB)
    try FileManager.default.createSymbolicLink(at: symlinkToA, withDestinationURL: binA)

    let launches = Locked(0)
    let pool = BrowserPool { engine, options in
      let n = launches.withLock { count -> Int in
        count += 1
        return count
      }
      return Browser(driver: FakeBrowserDriver(engine: engine, tag: "\(n)-\(options.headless)-\(options.chromePath ?? "nil")"))
    }

    let headlessA = Browser.LaunchOptions(headless: true, chromePath: binA.path)
    let headlessASymlink = Browser.LaunchOptions(headless: true, chromePath: symlinkToA.path)
    let headlessADotDot = Browser.LaunchOptions(
      headless: true,
      chromePath: tempDir.appendingPathComponent("sub/../chrome-a").path)
    let headedA = Browser.LaunchOptions(headless: false, chromePath: binA.path)
    let headlessB = Browser.LaunchOptions(headless: true, chromePath: binB.path)

    let b1 = try await pool.browser(.chrome, options: headlessA)
    let b1ViaSymlink = try await pool.browser(.chrome, options: headlessASymlink)
    let b1ViaDotDot = try await pool.browser(.chrome, options: headlessADotDot)
    #expect(b1.driver === b1ViaSymlink.driver)
    #expect(b1.driver === b1ViaDotDot.driver)
    #expect(launches.current == 1)

    let bHeaded = try await pool.browser(.chrome, options: headedA)
    #expect(bHeaded.driver !== b1.driver)
    #expect(launches.current == 2)

    let bOtherPath = try await pool.browser(.chrome, options: headlessB)
    #expect(bOtherPath.driver !== b1.driver)
    #expect(bOtherPath.driver !== bHeaded.driver)
    #expect(launches.current == 3)

    // Evicting one PoolKey MUST NOT evict distinct PoolKey entries.
    await pool.evict(.chrome, options: headlessASymlink, browser: b1)
    let aCached = await pool.hasCachedBrowser(.chrome, options: headlessA, matching: b1)
    let headedCached = await pool.hasCachedBrowser(.chrome, options: headedA, matching: bHeaded)
    let bCached = await pool.hasCachedBrowser(.chrome, options: headlessB, matching: bOtherPath)
    #expect(!aCached)
    #expect(headedCached)
    #expect(bCached)

    let b1Replacement = try await pool.browser(.chrome, options: headlessA)
    #expect(b1Replacement.driver !== b1.driver)
    #expect(launches.current == 4)
  }

  @Test
  func f10ConcurrentLaunchesCoalesceOnlyWithinSamePoolKey() async throws {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("web-tests-poolkey-concurrent-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let binA = tempDir.appendingPathComponent("chrome-a")
    let symlinkToA = tempDir.appendingPathComponent("chrome-a-link")
    try Data("stub".utf8).write(to: binA)
    try FileManager.default.createSymbolicLink(at: symlinkToA, withDestinationURL: binA)

    let started = Signal<Bool>()
    let release = Signal<Bool>()
    let launches = Locked(0)
    let pool = BrowserPool { engine, options in
      let n = launches.withLock { count -> Int in
        count += 1
        return count
      }
      started.push(options.headless)
      _ = try await release.wait(description: "launch gate") { !$0.isEmpty }
      return Browser(driver: FakeBrowserDriver(engine: engine, tag: "\(n)-\(options.headless)"))
    }

    let headlessOpts = Browser.LaunchOptions(headless: true, chromePath: binA.path)
    let symlinkOpts = Browser.LaunchOptions(headless: true, chromePath: symlinkToA.path)
    let headedOpts = Browser.LaunchOptions(headless: false, chromePath: binA.path)

    let task1 = Task { try await pool.browser(.chrome, options: headlessOpts) }
    _ = try await started.wait(description: "first headless launch") { $0.contains(true) }

    // Same canonical PoolKey joins the in-flight launch; distinct PoolKey starts its own launch.
    let task2 = Task { try await pool.browser(.chrome, options: symlinkOpts) }
    let task3 = Task { try await pool.browser(.chrome, options: headedOpts) }
    _ = try await started.wait(description: "concurrent headed launch") { $0.contains(false) }

    release.push(true)
    let b1 = try await task1.value
    let b2 = try await task2.value
    let b3 = try await task3.value

    #expect(b1.driver === b2.driver)
    #expect(b1.driver !== b3.driver)
    #expect(launches.current == 2)
  }

  // MARK: - Loaderless Timestamp-Only loadEventFired Never Completes Replacement Navigation

  @Test
  func f11TimestampOnlyLoadEventFiredAndSubframeLoadNeverCompleteReplacementNavigation() async throws {
    let session = MockChromeSession { call in
      if call.method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main-frame", "loaderId": "L0", "url": "about:blank"]]]
      }
      return [:]
    }
    let processedEvents = Signal<String>()
    let waitChecks = Signal<String>()
    let chromePage = ChromePage(
      session: session,
      targetID: "t-f11",
      sessionID: "s1",
      onEventProcessed: { event in processedEvents.push(event.method) },
      onWaitCheck: { loaderID in waitChecks.push(loaderID) })
    try await chromePage.initialize()

    // Verify lifecycle events were enabled on attach.
    let enabledLifecycle = session.calls.contains {
      $0.method == "Page.setLifecycleEventsEnabled" && $0.params["enabled"].bool == true
    }
    #expect(enabledLifecycle)

    session.setHandler { [session] call in
      if call.method == "Page.navigate" {
        session.emit(
          method: "Page.frameNavigated",
          params: ["frame": ["id": "main-frame", "loaderId": "B", "url": "https://example.test/b"]])
        return ["frameId": "main-frame", "loaderId": "A"]
      }
      return [:]
    }

    let completed = Locked(false)
    let navTask = Task {
      let result = try await chromePage.navigate(
        to: URL(string: "https://example.test/a")!,
        waitUntil: .load,
        timeout: .seconds(3))
      completed.withLock { $0 = true }
      return result
    }

    let result: NavigationResult
    do {
      _ = try await waitChecks.wait(description: "waitFor transition to loader B") { $0.contains("B") }
      let checksBefore = waitChecks.all.filter { $0 == "B" }.count

      // 1. Realistic timestamp-only Page.loadEventFired (no loaderId).
      session.emit(method: "Page.loadEventFired", params: ["timestamp": 555.25])
      // 2. Subframe lifecycle load carrying B's loaderId (wrong frameId).
      session.emit(
        method: "Page.lifecycleEvent",
        params: ["frameId": "child-frame", "loaderId": "B", "name": "load"])
      // 3. Stale loader A lifecycle load on main frame.
      session.emit(
        method: "Page.lifecycleEvent",
        params: ["frameId": "main-frame", "loaderId": "A", "name": "load"])

      _ = try await processedEvents.wait(description: "processing stale/subframe events") { list in
        list.contains("Page.loadEventFired") && list.filter { $0 == "Page.lifecycleEvent" }.count >= 2
      }
      _ = try await waitChecks.wait(description: "subsequent waitFor check on B") { list in
        list.filter { $0 == "B" }.count > checksBefore
      }
      #expect(!completed.current, "Stale loadEventFired or subframe load must never complete loader B")

      // 4. Genuine main-frame lifecycle load for B completes navigation with B's status.
      session.emit(
        method: "Network.responseReceived",
        params: [
          "requestId": "req-B",
          "type": "Document",
          "frameId": "main-frame",
          "loaderId": "B",
          "response": ["status": 204, "statusText": "No Content", "url": "https://example.test/b"],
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
    #expect(result.status == 204)
  }

  // MARK: - Monotonic Deadlines on ChromePage Input/Upload/Evaluate

  @Test
  func f13MonotonicDeadlinesBoundChromePageCommandsAndRejectExpiredBudget() async throws {
    let session = MockChromeSession { call in
      if call.method == "Input.dispatchKeyEvent" && call.params["key"].string == "Control"
        && call.params["type"].string == "rawKeyDown"
      {
        try await Task.sleep(for: .milliseconds(120))
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t-f13", sessionID: "s1")

    // Already-expired deadline rejects immediately with zero CDP sends.
    let expired = ContinuousClock.now - .milliseconds(1)
    let keyA = try KeyDefinition.named("a")
    do {
      _ = try await chromePage.evaluate("1", deadline: expired)
      Issue.record("Expected expired evaluate to throw timeout")
    } catch is WebTestError {}
    do {
      try await chromePage.dispatchKeys([.down(keyA), .up(keyA)], deadline: expired)
      Issue.record("Expected expired dispatchKeys to throw timeout")
    } catch is WebTestError {}
    do {
      try await chromePage.dispatchMouse([.move(x: 10, y: 10)], deadline: expired)
      Issue.record("Expected expired dispatchMouse to throw timeout")
    } catch is WebTestError {}
    do {
      try await chromePage.tap(x: 10, y: 10, deadline: expired)
      Issue.record("Expected expired tap to throw timeout")
    } catch is WebTestError {}
    do {
      try await chromePage.insertText("hi", deadline: expired)
      Issue.record("Expected expired insertText to throw timeout")
    } catch is WebTestError {}
    do {
      try await chromePage.setInputFiles("document.querySelector('input')", paths: ["/tmp/a"], deadline: expired)
      Issue.record("Expected expired setInputFiles to throw timeout")
    } catch is WebTestError {}
    #expect(session.calls.isEmpty)

    // Tight 80ms deadline consumed during Control-down rejects completion AND unwinds Control-up.
    let control = try KeyDefinition.named("Control")
    let tightDeadline = ContinuousClock.now + .milliseconds(80)
    var timedOutMidChord = false
    do {
      try await chromePage.dispatchKeys([.down(control), .down(keyA), .up(keyA), .up(control)], deadline: tightDeadline)
      Issue.record("Expected tight deadline to time out after slow Control-down")
    } catch is WebTestError {
      timedOutMidChord = true
    }
    #expect(timedOutMidChord)

    // Control-down got a bounded timeout (<= 100ms), 'a' was NEVER dispatched, and Control was unwound!
    let controlDown = try #require(session.calls.first)
    #expect(controlDown.method == "Input.dispatchKeyEvent")
    #expect(controlDown.timeout <= .milliseconds(100))
    #expect(!session.calls.contains { $0.params["key"].string == "a" })
    let unwind = try #require(session.calls.last)
    #expect(unwind.uncanceled)
    #expect(unwind.params["type"].string == "keyUp")
    #expect(unwind.params["key"].string == "Control")
  }

  // MARK: - File-Input Failure Releases Remote Object Exactly Once

  @Test
  func f14SetInputFilesReleasesRemoteObjectExactlyOnceOnEveryExit() async throws {
    // 1. Failure during DOM.enable releases remote object once and preserves original error.
    let session1 = MockChromeSession { call in
      switch call.method {
      case "Runtime.evaluate":
        return ["result": ["objectId": "obj-dom-fail"]]
      case "DOM.enable":
        throw CDPError(method: "DOM.enable", code: -32000, message: "dom enable failed")
      default:
        return [:]
      }
    }
    let page1 = ChromePage(session: session1, targetID: "t-f14-1", sessionID: "s1")
    var domError: CDPError?
    do {
      try await page1.setInputFiles("document.querySelector('input')", paths: ["/tmp/a.txt"])
      Issue.record("Expected DOM.enable failure to propagate")
    } catch let error as CDPError {
      domError = error
    }
    #expect(domError?.message == "dom enable failed")
    let releases1 = session1.calls.filter { $0.method == "Runtime.releaseObject" }
    #expect(releases1.count == 1)
    #expect(releases1.first?.params["objectId"].string == "obj-dom-fail")
    #expect(releases1.first?.uncanceled == true)

    // 2. Failure during DOM.setFileInputFiles releases remote object once and preserves original error.
    let session2 = MockChromeSession { call in
      switch call.method {
      case "Runtime.evaluate":
        return ["result": ["objectId": "obj-set-fail"]]
      case "DOM.setFileInputFiles":
        throw CDPError(method: "DOM.setFileInputFiles", code: -32000, message: "not a file input")
      default:
        return [:]
      }
    }
    let page2 = ChromePage(session: session2, targetID: "t-f14-2", sessionID: "s1")
    var setError: CDPError?
    do {
      try await page2.setInputFiles("document.querySelector('div')", paths: ["/tmp/b.txt"])
      Issue.record("Expected DOM.setFileInputFiles failure to propagate")
    } catch let error as CDPError {
      setError = error
    }
    #expect(setError?.message == "not a file input")
    let releases2 = session2.calls.filter { $0.method == "Runtime.releaseObject" }
    #expect(releases2.count == 1)
    #expect(releases2.first?.params["objectId"].string == "obj-set-fail")

    // 3. Normal success releases remote object exactly once.
    let session3 = MockChromeSession { call in
      if call.method == "Runtime.evaluate" {
        return ["result": ["objectId": "obj-ok"]]
      }
      return [:]
    }
    let page3 = ChromePage(session: session3, targetID: "t-f14-3", sessionID: "s1")
    try await page3.setInputFiles("document.querySelector('input')", paths: ["/tmp/c.txt"])
    let releases3 = session3.calls.filter { $0.method == "Runtime.releaseObject" }
    #expect(releases3.count == 1)
    #expect(releases3.first?.params["objectId"].string == "obj-ok")
  }

  // MARK: - KeyDefinition Chord Parsing

  @Test
  func f16KeyDefinitionChordAcceptsValidPlusChordsAndRejectsMalformed() throws {
    let plusOnly = try KeyDefinition.chord("+")
    #expect(plusOnly.map(\.key) == ["+"])

    let controlPlus = try KeyDefinition.chord("Control++")
    #expect(controlPlus.map(\.key) == ["Control", "+"])

    let multiModPlus = try KeyDefinition.chord("Ctrl+Shift++")
    #expect(multiModPlus.map(\.key) == ["Control", "Shift", "+"])

    let shiftPageDown = try KeyDefinition.chord("Shift+PageDown")
    #expect(shiftPageDown.map(\.key) == ["Shift", "PageDown"])

    for malformed in ["", "Control+", "Control++a", "+a", "++", "+++", "Control+++", "a++", "+Control++"] {
      #expect(throws: WebTestError.self, "Expected malformed chord \"\(malformed)\" to throw") {
        _ = try KeyDefinition.chord(malformed)
      }
    }
  }

  // MARK: - Input State Committed After Ack, Unwound On Failure, Page Retired On Unwind Failure

  @Test
  func f17RejectedControlDownDoesNotPoisonNextKey() async throws {
    let session = MockChromeSession { call in
      if call.method == "Input.dispatchKeyEvent", call.params["key"].string == "Control" {
        throw CDPError(method: "Input.dispatchKeyEvent", code: -32000, message: "control down rejected")
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t-f17-1", sessionID: "s1")
    let control = try KeyDefinition.named("Control")
    let keyA = try KeyDefinition.named("a")

    do {
      try await chromePage.dispatchKeys([.down(control), .down(keyA), .up(keyA), .up(control)])
      Issue.record("Expected Control-down rejection to throw")
    } catch let error as CDPError {
      #expect(error.message == "control down rejected")
    }

    // Page stays usable (not retired) and next ordinary character has modifiers == 0 with text intact.
    #expect(!chromePage.isRetired)
    try await chromePage.dispatchKeys([.down(keyA), .up(keyA)])
    let aDown = try #require(session.calls.first { $0.params["key"].string == "a" && $0.params["type"].string != "keyUp" })
    #expect(aDown.params["modifiers"].int == 0)
    #expect(aDown.params["type"].string == "keyDown")
    #expect(aDown.params["text"].string == "a")
  }

  @Test
  func f17MidChordFailureUnwindsNewlyPressedKeysWhilePreservingPreExistingHolds() async throws {
    let session = MockChromeSession { call in
      if call.method == "Input.dispatchKeyEvent", call.params["key"].string == "a" {
        throw CDPError(method: "Input.dispatchKeyEvent", code: -32000, message: "a rejected")
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t-f17-2", sessionID: "s1")
    let shift = try KeyDefinition.named("Shift")
    let control = try KeyDefinition.named("Control")
    let keyA = try KeyDefinition.named("a")
    let keyB = try KeyDefinition.named("b")

    // Establish a pre-existing Shift hold before running a failing Control+a chord.
    try await chromePage.dispatchKeys([.down(shift)])

    do {
      try await chromePage.dispatchKeys([.down(control), .down(keyA), .up(keyA), .up(control)])
      Issue.record("Expected mid-chord 'a' failure to throw")
    } catch let error as CDPError {
      #expect(error.message == "a rejected")
    }

    #expect(!chromePage.isRetired)
    // Verify Control was unwound via sendUncanceled, while Shift remained held.
    let keyUps = session.calls.filter { $0.params["type"].string == "keyUp" }
    #expect(keyUps.count == 1)
    #expect(keyUps.first?.params["key"].string == "Control")
    #expect(keyUps.first?.params["modifiers"].int == KeyModifiers.shift.rawValue)
    #expect(keyUps.first?.uncanceled == true)

    // Next key 'b' carries Shift only (NO leaked Control) and retains its text.
    try await chromePage.dispatchKeys([.down(keyB), .up(keyB)])
    let bDown = try #require(session.calls.first { $0.params["key"].string == "b" && $0.params["type"].string != "keyUp" })
    #expect(bDown.params["modifiers"].int == KeyModifiers.shift.rawValue)
    #expect(bDown.params["type"].string == "keyDown")
    #expect(bDown.params["text"].string == "b")
  }

  @Test
  func f17FailedUnwindRetiresPageAndFailsSubsequentCommandsFast() async throws {
    let session = MockChromeSession { call in
      if call.method == "Input.dispatchKeyEvent" {
        let key = call.params["key"].string
        let type = call.params["type"].string
        if key == "a" || (key == "Control" && type == "keyUp") {
          throw CDPError(method: "Input.dispatchKeyEvent", code: -32000, message: "dispatch failed")
        }
      }
      return [:]
    }
    let chromePage = ChromePage(session: session, targetID: "t-f17-3", sessionID: "s1")
    let control = try KeyDefinition.named("Control")
    let keyA = try KeyDefinition.named("a")
    let keyB = try KeyDefinition.named("b")

    do {
      try await chromePage.dispatchKeys([.down(control), .down(keyA), .up(keyA), .up(control)])
      Issue.record("Expected chord failure")
    } catch is CDPError {}

    #expect(chromePage.isRetired)
    let callsAfterRetire = session.calls.count

    // Subsequent commands fail fast with WebTestError without touching CDP.
    var retiredError: WebTestError?
    do {
      try await chromePage.dispatchKeys([.down(keyB), .up(keyB)])
      Issue.record("Expected retired page to reject dispatchKeys")
    } catch let error as WebTestError {
      retiredError = error
    }
    let message = try #require(retiredError?.message)
    #expect(message.contains("retired"))

    do {
      try await chromePage.dispatchMouse([.move(x: 1, y: 1)])
      Issue.record("Expected retired page to reject dispatchMouse")
    } catch is WebTestError {}

    do {
      _ = try await chromePage.evaluate("1 + 1")
      Issue.record("Expected retired page to reject evaluate")
    } catch is WebTestError {}

    #expect(session.calls.count == callsAfterRetire)
  }

  @Test
  func f17MouseStateCommitsAfterAckUnwindsPartialClickAndRetiresOnUnwindFailure() async throws {
    // 1. Rejected mousePressed does not contaminate subsequent mouseMoved.
    let session1 = MockChromeSession { call in
      if call.method == "Input.dispatchMouseEvent", call.params["type"].string == "mousePressed" {
        throw CDPError(method: "Input.dispatchMouseEvent", code: -32000, message: "press rejected")
      }
      return [:]
    }
    let page1 = ChromePage(session: session1, targetID: "t-f17-m1", sessionID: "s1")
    do {
      try await page1.dispatchMouse([.down(x: 10, y: 20, button: .left, clickCount: 1)])
      Issue.record("Expected rejected mousePressed to throw")
    } catch is CDPError {}
    #expect(!page1.isRetired)
    try await page1.dispatchMouse([.move(x: 30, y: 40)])
    let moved = try #require(session1.calls.last)
    #expect(moved.params["type"].string == "mouseMoved")
    #expect(moved.params["button"].string == "none")
    #expect(moved.params["buttons"].int == 0)

    // 2. Partial click where mouseReleased fails on normal send AND unwind fails retires the page.
    let session2 = MockChromeSession { call in
      if call.method == "Input.dispatchMouseEvent", call.params["type"].string == "mouseReleased" {
        throw CDPError(method: "Input.dispatchMouseEvent", code: -32000, message: "release rejected")
      }
      return [:]
    }
    let page2 = ChromePage(session: session2, targetID: "t-f17-m2", sessionID: "s1")
    do {
      try await page2.dispatchMouse([
        .move(x: 10, y: 20),
        .down(x: 10, y: 20, button: .left, clickCount: 1),
        .up(x: 10, y: 20, button: .left, clickCount: 1),
      ])
      Issue.record("Expected failed mouseReleased to throw")
    } catch is CDPError {}
    #expect(page2.isRetired)
    let callsBefore = session2.calls.count
    do {
      try await page2.dispatchMouse([.move(x: 5, y: 5)])
      Issue.record("Expected retired page to reject further mouse input")
    } catch is WebTestError {}
    #expect(session2.calls.count == callsBefore)
  }

  // MARK: - Exit Cleanup Unregistration & Context Disposal Listener Detachment

  @Test
  func chromeBrowserExitCleanupStaysRegisteredUntilTerminationAndCloseSynchronouslyCleansUpInFlightClose() async throws {
    let profileDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("web-tests-chrome-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sleep")
    process.arguments = ["30"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()

    defer {
      if process.isRunning {
        process.terminate()
        let deadline = Date().addingTimeInterval(1)
        while process.isRunning && Date() < deadline { usleep(10_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
      try? FileManager.default.removeItem(at: profileDir)
    }

    let commands = Signal<RecordedCDPCommand>()
    let connection = CDPConnection(sendFrame: { text, done in
      done(nil)
      if let command = Self.decodeCommand(text) {
        commands.push(command)
      }
      // Deliberately withhold a reply to Browser.close so async close() stays in flight.
    })
    let browser = ChromeBrowser(
      connection: connection,
      process: process,
      profileDirectory: profileDir)
    ExitCleanup.register(browser)
    defer { ExitCleanup.unregister(browser) }
    #expect(ExitCleanup.isRegistered(browser))

    let closeTask = Task { await browser.close() }
    _ = try await commands.wait(description: "in-flight Browser.close") { list in
      list.contains { $0.method == "Browser.close" }
    }

    // While async close() is awaiting Browser.close, ExitCleanup MUST remain registered.
    #expect(ExitCleanup.isRegistered(browser))
    #expect(process.isRunning)
    #expect(FileManager.default.fileExists(atPath: profileDir.path))

    // Synchronous exit cleanup running concurrently with in-flight async close()
    // MUST still terminate the process, delete the temp profile, and unregister.
    browser.closeSynchronously()

    #expect(!process.isRunning)
    #expect(!FileManager.default.fileExists(atPath: profileDir.path))
    #expect(!ExitCleanup.isRegistered(browser))

    await closeTask.value
    #expect(!ExitCleanup.isRegistered(browser))
  }

  @Test
  func chromeContextCloseDetachesOpenPageListenersAfterDisposeEvenWhenCloseTargetFails() async throws {
    let connBox = Locked<CDPConnection?>(nil)
    let connection = CDPConnection(sendFrame: { text, done in
      done(nil)
      guard let command = Self.decodeCommand(text) else { return }
      switch command.method {
      case "Target.createTarget":
        connBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: ["targetId": "target-stuck"]))
      case "Target.attachToTarget":
        connBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: ["sessionId": "session-stuck"]))
      case "Page.getFrameTree":
        connBox.current?.receiveIncomingText(
          Self.replySuccess(
            id: command.id,
            result: ["frameTree": ["frame": ["id": "main", "loaderId": "L0", "url": "about:blank"]]]))
      case "Target.closeTarget":
        connBox.current?.receiveIncomingText(Self.replyError(id: command.id, message: "target busy"))
      case "Target.disposeBrowserContext":
        connBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
      default:
        connBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
      }
    })
    connBox.withLock { $0 = connection }
    defer {
      connection.close()
      connBox.withLock { $0 = nil }
    }

    let browser = ChromeBrowser(connection: connection)
    let context = ChromeContext(browser: browser, contextID: "ctx-dispose")
    let page = try await context.newPage()

    #expect(connection.listenerCount(forSessionID: "session-stuck") == 1)

    await context.close()

    #expect(connection.listenerCount(forSessionID: "session-stuck") == 0)
    do {
      _ = try await page.drainDiagnostics()
      Issue.record("Expected disposed context page to reject drainDiagnostics")
    } catch is WebTestError {}
  }

  @Test
  func chromeResourceCreationLateHandlersSurviveTTLExpiryUntilReplyOrClose() async throws {
    let commands = Signal<RecordedCDPCommand>()
    let connBox = Locked<CDPConnection?>(nil)
    let connection = CDPConnection(
      lateHandlerTTL: .milliseconds(25),
      sendFrame: { text, done in
        done(nil)
        guard let command = Self.decodeCommand(text) else { return }
        commands.push(command)
        switch command.method {
        case "Target.disposeBrowserContext", "Target.closeTarget":
          connBox.current?.receiveIncomingText(Self.replySuccess(id: command.id, result: [:]))
        default:
          break
        }
      })
    connBox.withLock { $0 = connection }
    let browser = ChromeBrowser(connection: connection, createCommandTimeout: .milliseconds(15))
    let context = ChromeContext(browser: browser, contextID: "ctx-existing")
    defer {
      connection.close()
      connBox.withLock { $0 = nil }
    }

    // 1. Timed-out createBrowserContext retains cleanup past lateHandlerTTL.
    do {
      _ = try await browser.newContext()
      Issue.record("Expected newContext() to time out")
    } catch is WebTestError {}
    let afterContextCmd = try await commands.wait(description: "Target.createBrowserContext") {
      $0.contains { $0.method == "Target.createBrowserContext" }
    }
    let createContextID = try #require(afterContextCmd.first { $0.method == "Target.createBrowserContext" }?.id)

    try await Task.sleep(for: .milliseconds(70))
    #expect(connection.pendingLateHandlerCount == 1)

    connection.receiveIncomingText(
      Self.replySuccess(id: createContextID, result: ["browserContextId": "ctx-after-ttl"]))
    let afterDispose = try await commands.wait(description: "late Target.disposeBrowserContext after TTL") {
      $0.contains { $0.method == "Target.disposeBrowserContext" }
    }
    #expect(afterDispose.first { $0.method == "Target.disposeBrowserContext" }?.params["browserContextId"].string == "ctx-after-ttl")
    #expect(connection.pendingLateHandlerCount == 0)

    // 2. Timed-out createTarget retains cleanup past lateHandlerTTL.
    do {
      _ = try await context.newPage()
      Issue.record("Expected newPage() to time out")
    } catch is WebTestError {}
    let afterTargetCmd = try await commands.wait(description: "Target.createTarget") {
      $0.contains { $0.method == "Target.createTarget" }
    }
    let createTargetID = try #require(afterTargetCmd.first { $0.method == "Target.createTarget" }?.id)

    try await Task.sleep(for: .milliseconds(70))
    #expect(connection.pendingLateHandlerCount == 1)

    connection.receiveIncomingText(Self.replySuccess(id: createTargetID, result: ["targetId": "target-after-ttl"]))
    let afterClose = try await commands.wait(description: "late Target.closeTarget after TTL") {
      $0.contains { $0.method == "Target.closeTarget" }
    }
    #expect(afterClose.first { $0.method == "Target.closeTarget" }?.params["targetId"].string == "target-after-ttl")
    #expect(connection.pendingLateHandlerCount == 0)

    // 3. Connection closure clears retained creation callbacks cleanly.
    do {
      _ = try await browser.newContext()
      Issue.record("Expected second newContext() to time out")
    } catch is WebTestError {}
    #expect(connection.pendingLateHandlerCount == 1)
    connection.close()
    #expect(connection.pendingLateHandlerCount == 0)
  }

  @Test
  func chromePageInitializePreservesEarlyMainFrameLifecycleEventsAndIgnoresSubframes() async throws {
    // 1. Main-frame load emitted BEFORE Page.getFrameTree returns is buffered and replayed.
    let earlySession = MockChromeSession { _ in [:] }
    earlySession.setHandler { [earlySession] call in
      switch call.method {
      case "Page.enable":
        earlySession.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "sub-frame", "loaderId": "L-sub", "name": "load"])
        earlySession.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "main-early", "loaderId": "L0", "name": "load"])
        return [:]
      case "Page.getFrameTree":
        return ["frameTree": ["frame": ["id": "main-early", "loaderId": "L0", "url": "https://example.test/"]]]
      default:
        return [:]
      }
    }
    let earlyPage = ChromePage(session: earlySession, targetID: "t-early-load", sessionID: "s1")
    try await earlyPage.initialize()
    try await earlyPage.waitForLoadState(.load, timeout: .milliseconds(300))

    // 2. Subframe-only early load never satisfies main-frame load.
    let subframeOnlySession = MockChromeSession { _ in [:] }
    subframeOnlySession.setHandler { [subframeOnlySession] call in
      switch call.method {
      case "Page.enable":
        subframeOnlySession.emit(
          method: "Page.lifecycleEvent",
          params: ["frameId": "sub-frame", "loaderId": "L0", "name": "load"])
        return [:]
      case "Page.getFrameTree":
        return ["frameTree": ["frame": ["id": "main-only", "loaderId": "L0", "url": "https://example.test/"]]]
      default:
        return [:]
      }
    }
    let subframeOnlyPage = ChromePage(session: subframeOnlySession, targetID: "t-sub-only", sessionID: "s1")
    try await subframeOnlyPage.initialize()
    do {
      try await subframeOnlyPage.waitForLoadState(.load, timeout: .milliseconds(80))
      Issue.record("Expected subframe-only early load to time out")
    } catch is WebTestError {}
  }

  @Test
  func chromePageNetworkIdleWaitsForActiveRequestsAndContinuousQuietWindow() async throws {
    let session = MockChromeSession { call in
      if call.method == "Page.getFrameTree" {
        return ["frameTree": ["frame": ["id": "main", "loaderId": "L0", "url": "https://example.test/"]]]
      }
      return [:]
    }
    let chromePage = ChromePage(
      session: session, targetID: "t-net-idle", sessionID: "s1", networkIdleQuietWindow: .milliseconds(120))
    try await chromePage.initialize()

    // Document loads and Chrome emits a historical `networkIdle` lifecycle event.
    session.emit(method: "Page.lifecycleEvent", params: ["frameId": "main", "loaderId": "L0", "name": "load"])
    session.emit(method: "Page.lifecycleEvent", params: ["frameId": "main", "loaderId": "L0", "name": "networkIdle"])

    // A slow fetch starts after the historical networkIdle event.
    session.emit(
      method: "Network.requestWillBeSent",
      params: ["requestId": "req-slow", "request": ["url": "https://example.test/api"], "documentURL": "https://example.test/"])

    // Waiting for networkIdle MUST fail while req-slow is outstanding.
    do {
      try await chromePage.waitForLoadState(.networkIdle, timeout: .milliseconds(180))
      Issue.record("Expected networkIdle to block while a request is still in flight")
    } catch let error as WebTestError {
      #expect(error.message.contains("1 network request(s) still active"))
    }

    // Start waiting for networkIdle; finish req-slow, then interrupt the quiet window with req-burst.
    let finished = Locked(false)
    let idleTask = Task {
      try await chromePage.waitForLoadState(.networkIdle, timeout: .seconds(2))
      finished.withLock { $0 = true }
    }

    try await Task.sleep(for: .milliseconds(40))
    #expect(!finished.current)
    session.emit(method: "Network.loadingFinished", params: ["requestId": "req-slow"])

    // Interrupt 50ms into the 120ms quiet window: quiet timer must reset.
    try await Task.sleep(for: .milliseconds(50))
    #expect(!finished.current)
    session.emit(
      method: "Network.requestWillBeSent",
      params: ["requestId": "req-burst", "request": ["url": "https://example.test/burst"], "documentURL": "https://example.test/"])
    session.emit(method: "Network.loadingFinished", params: ["requestId": "req-burst"])

    // 50ms after req-burst finished, the reset 120ms quiet window still has not elapsed.
    try await Task.sleep(for: .milliseconds(50))
    #expect(!finished.current)

    // After the continuous 120ms quiet window finishes, networkIdle succeeds.
    try await idleTask.value
    #expect(finished.current)
  }
}
