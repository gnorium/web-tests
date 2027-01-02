import Foundation

/// One tab in a Chrome context, attached in flat mode.
final class ChromePage: PageDriver, @unchecked Sendable {
  private struct State {
    struct EarlyLifecycleEvent {
      let frameID: String
      let loaderID: String
      let name: String
      let timestamp: ContinuousClock.Instant
    }

    var mainFrameID = ""
    var documentURL = ""
    /// The lifecycle events seen for each document load, by loader id.
    var lifecycle: [String: Set<String>] = [:]
    /// Lifecycle events received before `mainFrameID` was established,
    /// replayed in arrival order once `Page.getFrameTree` or
    /// `Page.frameNavigated` identifies the main frame.
    var earlyLifecycleEvents: [EarlyLifecycleEvent] = []
    /// Monotonic timestamp when each loader first reported main-frame `load`.
    var loadCompletedAt: [String: ContinuousClock.Instant] = [:]
    var currentLoaderID = ""
    /// Monotonic activation order for main-frame loaders so supersession is
    /// resolved atomically without ever rolling back to an older loader.
    var loaderSequence: UInt64 = 0
    var loaderOrder: [String: UInt64] = [:]
    /// Direct supersession links (`oldLoaderID -> newerLoaderID`).
    var supersededBy: [String: String] = [:]
    var documentStatus: [String: Int] = [:]
    /// Active in-flight network requests tracked across `requestWillBeSent`,
    /// `loadingFinished`, and `loadingFailed`.
    var requests: [String: (url: String, documentURL: String)] = [:]
    /// Monotonic timestamp when the active request count most recently dropped
    /// to zero; `nil` while requests are active or before any finished.
    var networkQuietSince: ContinuousClock.Instant? = nil
    var diagnostics: [Diagnostic] = []
    var diagnosticsEnabled = false
    var modifiers: KeyModifiers = []
    /// Mouse buttons currently held down (in press order): moving while held
    /// drags, as a person's does (extending selection or autoscrolling).
    var pressedButtons: [MouseButton] = []
    var retiredReason: String?
    var closed = false

    mutating func activateLoader(_ loaderID: String) {
      guard !loaderID.isEmpty else { return }
      if loaderOrder[loaderID] == nil {
        loaderSequence &+= 1
        loaderOrder[loaderID] = loaderSequence
      }
      if !currentLoaderID.isEmpty && currentLoaderID != loaderID {
        let currentSeq = loaderOrder[currentLoaderID] ?? 0
        let newSeq = loaderOrder[loaderID] ?? 0
        if newSeq > currentSeq {
          supersededBy[currentLoaderID] = loaderID
          currentLoaderID = loaderID
        }
      } else {
        currentLoaderID = loaderID
      }
    }

    mutating func recordLifecycleEvent(loaderID: String, name: String, at timestamp: ContinuousClock.Instant) {
      if name == "init" || loaderOrder[loaderID] == nil {
        activateLoader(loaderID)
      }
      let inserted = lifecycle[loaderID, default: []].insert(name).inserted
      if name == "load" && (inserted || loadCompletedAt[loaderID] == nil) {
        loadCompletedAt[loaderID] = timestamp
      }
    }

    mutating func recordMainFrameID(_ frameID: String, initialLoaderID: String? = nil) {
      guard !frameID.isEmpty else { return }
      let wasEmpty = mainFrameID.isEmpty
      mainFrameID = frameID
      if let initialLoaderID, !initialLoaderID.isEmpty, currentLoaderID.isEmpty {
        activateLoader(initialLoaderID)
      }
      guard wasEmpty, !earlyLifecycleEvents.isEmpty else { return }
      let buffered = earlyLifecycleEvents
      earlyLifecycleEvents.removeAll()
      for event in buffered where event.frameID == frameID {
        recordLifecycleEvent(loaderID: event.loaderID, name: event.name, at: event.timestamp)
      }
    }

    func latestReplacement(for loaderID: String) -> String? {
      guard var replacement = supersededBy[loaderID] else { return nil }
      var visited: Set<String> = [loaderID]
      while visited.insert(replacement).inserted, let next = supersededBy[replacement] {
        replacement = next
      }
      return replacement
    }
  }

  private let session: any ChromeSession
  let targetID: String
  private let sessionID: String
  private let state = Locked(State())
  private let networkIdleQuietWindow: Duration
  private let onEventProcessed: (@Sendable (CDPEvent) -> Void)?
  private let onWaitCheck: (@Sendable (String) -> Void)?

  convenience init(browser: ChromeBrowser, targetID: String, sessionID: String) {
    self.init(session: browser, targetID: targetID, sessionID: sessionID)
  }

  init(
    session: any ChromeSession,
    targetID: String,
    sessionID: String,
    networkIdleQuietWindow: Duration = .milliseconds(500),
    onEventProcessed: (@Sendable (CDPEvent) -> Void)? = nil,
    onWaitCheck: (@Sendable (String) -> Void)? = nil
  ) {
    self.session = session
    self.targetID = targetID
    self.sessionID = sessionID
    self.networkIdleQuietWindow = networkIdleQuietWindow
    self.onEventProcessed = onEventProcessed
    self.onWaitCheck = onWaitCheck
  }

  /// Whether the page was retired after failing to unwind a partial input
  /// gesture, causing subsequent commands to fail fast instead of running
  /// with corrupted modifier or button state.
  var isRetired: Bool {
    state.withLock { $0.retiredReason != nil }
  }

  private func retire(reason: String) {
    state.withLock { state in
      if state.retiredReason == nil {
        state.retiredReason = reason
      }
    }
  }

  private func checkNotRetired(operation: String) throws {
    if let reason = state.withLock({ $0.retiredReason }) {
      throw WebTestError("Chrome page was retired and cannot run \(operation): \(reason)")
    }
  }

  private func remainingBudget(
    until deadline: ContinuousClock.Instant?,
    defaultTimeout: Duration = .seconds(30),
    operation: String
  ) throws -> Duration {
    guard let deadline else { return defaultTimeout }
    let remaining = deadline - ContinuousClock.now
    guard remaining > .zero else {
      throw WebTestError("Timed out while \(operation): action deadline expired.")
    }
    return remaining
  }

  private func send(_ method: String, _ params: JSONValue = [:], timeout: Duration = .seconds(30)) async throws -> JSONValue {
    try checkNotRetired(operation: method)
    do {
      return try await session.send(method, params, sessionID: sessionID, timeout: timeout)
    } catch let error as CDPError {
      throw CDPError(method: method, code: error.code, message: error.message)
    }
  }

  func initialize() async throws {
    session.addListener(sessionID: sessionID) { [weak self] event in
      self?.handle(event)
    }
    _ = try await send("Page.enable")
    // Establish initial main-frame and loader identity before enabling
    // lifecycle event delivery so initial `load` events are never rejected.
    let tree = try await send("Page.getFrameTree")
    let frame = tree["frameTree"]["frame"]
    state.withLock { state in
      let frameID = frame["id"].string ?? ""
      let loaderID = frame["loaderId"].string
      if !frameID.isEmpty {
        state.recordMainFrameID(frameID, initialLoaderID: loaderID)
      } else if let loaderID, !loaderID.isEmpty, state.currentLoaderID.isEmpty {
        state.activateLoader(loaderID)
      }
      if state.documentURL.isEmpty {
        state.documentURL = frame["url"].string ?? ""
      }
    }
    _ = try await send("Page.setLifecycleEventsEnabled", ["enabled": true])
    _ = try await send("Runtime.enable")
    _ = try await send("Network.enable")
    // Focus follows the page even when the window is not the key window,
    // so focus rings, :focus-visible and focus events behave as for a user.
    _ = try await send("Emulation.setFocusEmulationEnabled", ["enabled": true])
    _ = try await send("Page.bringToFront")
    state.withLock { state in
      state.diagnosticsEnabled = true
    }
  }

  // MARK: - Events

  private func handle(_ event: CDPEvent) {
    defer { onEventProcessed?(event) }
    let params = event.params
    switch event.method {
    case "Page.lifecycleEvent":
      guard let loaderID = params["loaderId"].string, !loaderID.isEmpty, let name = params["name"].string else { return }
      let frameID = params["frameId"].string ?? ""
      let now = ContinuousClock.now
      state.withLock { state in
        if state.mainFrameID.isEmpty {
          guard !frameID.isEmpty else { return }
          state.earlyLifecycleEvents.append(
            State.EarlyLifecycleEvent(frameID: frameID, loaderID: loaderID, name: name, timestamp: now))
          return
        }
        guard frameID == state.mainFrameID else { return }
        state.recordLifecycleEvent(loaderID: loaderID, name: name, at: now)
      }

    case "Page.frameNavigated":
      let frame = params["frame"]
      state.withLock { state in
        guard frame["parentId"].isNull, let url = frame["url"].string else { return }
        if let frameID = frame["id"].string, !frameID.isEmpty {
          state.recordMainFrameID(frameID)
        }
        state.documentURL = url
        if let loaderID = frame["loaderId"].string, !loaderID.isEmpty {
          state.activateLoader(loaderID)
        }
      }

    case "Page.loadEventFired":
      // CDP `Page.loadEventFired` carries only a timestamp (no `loaderId` or
      // `frameId`), so attributing it to `currentLoaderID` would allow a stale
      // document's load to complete a newer navigation. Loader-specific `load`
      // waits complete solely from main-frame `Page.lifecycleEvent` (`name: "load"`).
      break

    case "Runtime.consoleAPICalled":
      guard params["type"].string == "error" || params["type"].string == "assert" else { return }
      let text = (params["args"].array ?? []).map(Self.describe).joined(separator: " ")
      let url = params["stackTrace"]["callFrames"][0]["url"].string
      append(Diagnostic(kind: .consoleError, message: text, url: url?.isEmpty == false ? url : nil))

    case "Runtime.exceptionThrown":
      let details = params["exceptionDetails"]
      let message = details["exception"]["description"].string ?? details["text"].string ?? "Uncaught exception"
      append(Diagnostic(kind: .pageError, message: message, url: details["url"].string))

    case "Network.requestWillBeSent":
      guard let id = params["requestId"].string, let url = params["request"]["url"].string else { return }
      let documentURL = params["documentURL"].string ?? ""
      state.withLock { state in
        state.requests[id] = (url, documentURL)
        state.networkQuietSince = nil
      }

    case "Network.responseReceived":
      guard let id = params["requestId"].string else { return }
      let response = params["response"]
      let status = response["status"].int ?? 0
      if params["type"].string == "Document", let loaderID = params["loaderId"].string {
        state.withLock { state in
          if params["frameId"].isNull || params["frameId"].string == state.mainFrameID {
            state.documentStatus[loaderID] = status
          }
        }
      }
      guard status >= 400 else { return }
      let url = response["url"].string ?? ""
      let documentURL = state.withLock { $0.requests[id]?.documentURL } ?? ""
      append(
        Diagnostic(
          kind: .httpError, message: "HTTP \(status) \(response["statusText"].string ?? "") for \(url)",
          url: url, status: status, documentURL: documentURL))

    case "Network.loadingFailed":
      guard let id = params["requestId"].string else { return }
      let now = ContinuousClock.now
      let request = state.withLock { state -> (url: String, documentURL: String)? in
        let removed = state.requests.removeValue(forKey: id)
        state.networkQuietSince = state.requests.isEmpty ? now : nil
        return removed
      }
      // A request the page itself dropped (a navigation away, an aborted
      // fetch) is not a failure of the server's.
      if params["canceled"].bool == true { return }
      let error = params["errorText"].string ?? "failed"
      let reason = params["blockedReason"].string.map { " (blocked: \($0))" } ?? ""
      append(
        Diagnostic(
          kind: .requestFailed, message: "\(error)\(reason) for \(request?.url ?? "a request")",
          url: request?.url, documentURL: request?.documentURL))

    case "Network.loadingFinished":
      guard let id = params["requestId"].string else { return }
      let now = ContinuousClock.now
      state.withLock { state in
        _ = state.requests.removeValue(forKey: id)
        state.networkQuietSince = state.requests.isEmpty ? now : nil
      }

    default:
      break
    }
  }

  private func append(_ diagnostic: Diagnostic) {
    state.withLock { state in
      var diagnostic = diagnostic
      if diagnostic.documentURL?.isEmpty != false { diagnostic.documentURL = state.documentURL }
      state.diagnostics.append(diagnostic)
    }
  }

  private static func describe(_ remote: JSONValue) -> String {
    if let text = remote["value"].string { return text }
    if !remote["value"].isNull { return remote["value"].jsonText }
    return remote["description"].string ?? remote["type"].string ?? ""
  }

  // MARK: - Navigation

  func navigate(to url: URL, waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult {
    let deadline = Deadline(timeout)
    let baselineSequence = state.withLock { $0.loaderSequence }
    let result = try await send("Page.navigate", ["url": .string(url.absoluteString)], timeout: max(.milliseconds(1), deadline.remaining))
    if let error = result["errorText"].string, !error.isEmpty {
      throw WebTestError("Navigating to \(url.absoluteString) failed: \(error)")
    }
    // A same-document navigation (a #fragment) has no loader and no load.
    guard let loaderID = result["loaderId"].string, !loaderID.isEmpty else { return NavigationResult(status: nil) }
    return try await waitFor(
      waitUntil, initialLoaderID: loaderID, baselineSequence: baselineSequence, deadline: deadline,
      what: "navigating to \(url.absoluteString)")
  }

  func reload(waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult {
    let deadline = Deadline(timeout)
    let (previous, baselineSequence) = state.withLock { ($0.currentLoaderID, $0.loaderSequence) }
    _ = try await send("Page.reload", timeout: max(.milliseconds(1), deadline.remaining))
    var loaderID = previous
    while true {
      let observed: (loaderID: String, sequence: UInt64, closed: Bool) = state.withLock { state in
        (state.currentLoaderID, state.loaderOrder[state.currentLoaderID] ?? 0, state.closed)
      }
      if observed.closed || !session.isHealthy {
        throw WebTestError("Chrome page or connection closed while reloading.")
      }
      if observed.loaderID != previous && observed.sequence > baselineSequence {
        loaderID = observed.loaderID
        break
      }
      if deadline.hasPassed {
        throw WebTestError("Reload did not start a new document within \(deadline.timeout.secondsText).")
      }
      try await Task.sleep(for: min(.milliseconds(20), max(.milliseconds(1), deadline.remaining)))
    }
    return try await waitFor(
      waitUntil, initialLoaderID: loaderID, baselineSequence: baselineSequence, deadline: deadline, what: "reloading")
  }

  func waitForLoadState(_ loadState: LoadState, timeout: Duration) async throws {
    let deadline = Deadline(timeout)
    let (loaderID, baselineSequence) = state.withLock { state in
      (state.currentLoaderID, state.loaderOrder[state.currentLoaderID] ?? state.loaderSequence)
    }
    _ = try await waitFor(
      loadState, initialLoaderID: loaderID, baselineSequence: baselineSequence, deadline: deadline,
      what: "waiting for \(loadState.rawValue)")
  }

  private enum PollOutcome {
    case closed
    case superseded(loaderID: String, sequence: UInt64)
    case completed(NavigationResult)
    case waiting
  }

  /// Resolves active loader supersession and completion atomically under one
  /// lock and one absolute `deadline`, ensuring a superseded document's `load`
  /// event or HTTP status is never accepted once a replacement loader has
  /// started.
  private func waitFor(
    _ loadState: LoadState, initialLoaderID: String, baselineSequence: UInt64, deadline: Deadline, what: String
  ) async throws -> NavigationResult {
    state.withLock { state in
      if !initialLoaderID.isEmpty && state.loaderOrder[initialLoaderID] == nil {
        if !state.currentLoaderID.isEmpty,
          state.currentLoaderID != initialLoaderID,
          (state.loaderOrder[state.currentLoaderID] ?? 0) > baselineSequence
        {
          state.loaderOrder[initialLoaderID] = baselineSequence
          state.supersededBy[initialLoaderID] = state.currentLoaderID
        } else {
          state.activateLoader(initialLoaderID)
        }
      }
    }
    var activeLoaderID = initialLoaderID
    var activeBaselineSequence = baselineSequence
    func timeoutMessage(for loaderID: String) -> String {
      if loadState == .load {
        return "Timed out after \(deadline.timeout.secondsText) \(what): no load event."
      }
      let (hasLoad, inFlight) = state.withLock { state in
        (state.lifecycle[loaderID]?.contains("load") == true, state.requests.count)
      }
      if !hasLoad {
        return "Timed out after \(deadline.timeout.secondsText) \(what): no load event."
      }
      if inFlight > 0 {
        return "Timed out after \(deadline.timeout.secondsText) \(what): \(inFlight) network request(s) still active."
      }
      return "Timed out after \(deadline.timeout.secondsText) \(what): network did not stay idle for \(networkIdleQuietWindow.secondsText)."
    }
    while true {
      let now = ContinuousClock.now
      let outcome: PollOutcome = state.withLock { state in
        if state.closed || !session.isHealthy {
          return .closed
        }
        // Check supersession BEFORE accepting load completion so a document
        // replaced between polls never returns its stale status.
        if let replacement = state.latestReplacement(for: activeLoaderID) {
          let seq = state.loaderOrder[replacement] ?? state.loaderSequence
          return .superseded(loaderID: replacement, sequence: seq)
        }
        if !state.currentLoaderID.isEmpty,
          state.currentLoaderID != activeLoaderID,
          (state.loaderOrder[state.currentLoaderID] ?? 0) > activeBaselineSequence
        {
          let replacement = state.currentLoaderID
          let seq = state.loaderOrder[replacement] ?? state.loaderSequence
          return .superseded(loaderID: replacement, sequence: seq)
        }
        guard state.lifecycle[activeLoaderID]?.contains("load") == true else {
          return .waiting
        }
        if loadState == .load {
          return .completed(NavigationResult(status: state.documentStatus[activeLoaderID]))
        }
        // `.networkIdle` requires document load, zero active network requests,
        // and a continuous quiet window (reset on every network event).
        if state.requests.isEmpty {
          let loadedAt = state.loadCompletedAt[activeLoaderID] ?? now
          let quietStart = max(loadedAt, state.networkQuietSince ?? loadedAt)
          if now - quietStart >= networkIdleQuietWindow {
            return .completed(NavigationResult(status: state.documentStatus[activeLoaderID]))
          }
        }
        return .waiting
      }
      switch outcome {
      case .closed:
        throw WebTestError("Chrome page or connection closed while \(what).")
      case .completed(let result):
        return result
      case .superseded(let nextLoaderID, let nextSequence):
        activeLoaderID = nextLoaderID
        activeBaselineSequence = nextSequence
        onWaitCheck?(activeLoaderID)
        if deadline.hasPassed {
          throw WebTestError(timeoutMessage(for: activeLoaderID))
        }
        continue
      case .waiting:
        onWaitCheck?(activeLoaderID)
        if deadline.hasPassed {
          throw WebTestError(timeoutMessage(for: activeLoaderID))
        }
        try await Task.sleep(for: min(.milliseconds(20), max(.milliseconds(1), deadline.remaining)))
      }
    }
  }

  // MARK: - Scripts

  func evaluate(_ expression: String) async throws -> JSONValue {
    try await evaluate(expression, timeout: .seconds(30))
  }

  func evaluate(_ expression: String, timeout: Duration) async throws -> JSONValue {
    try checkNotRetired(operation: "evaluating script")
    guard timeout > .zero else {
      throw WebTestError("Timed out while evaluating script: action deadline expired.")
    }
    let result: JSONValue
    do {
      result = try await send(
        "Runtime.evaluate",
        ["expression": .string(expression), "returnByValue": true, "awaitPromise": true, "userGesture": true],
        timeout: timeout)
    } catch let error as CDPError {
      let transient = ["Execution context was destroyed", "Cannot find context", "Inspected target navigated", "Promise was collected"]
      throw JavaScriptError(error.message, isTransient: transient.contains { error.message.contains($0) })
    }
    let exception = result["exceptionDetails"]
    if !exception.isNull {
      let message = exception["exception"]["description"].string ?? exception["text"].string ?? "exception"
      throw JavaScriptError(message)
    }
    return result["result"]["value"]
  }

  func evaluate(_ expression: String, deadline: ContinuousClock.Instant?) async throws -> JSONValue {
    let budget = try remainingBudget(until: deadline, operation: "evaluating script")
    let value = try await evaluate(expression, timeout: budget)
    if let deadline, ContinuousClock.now >= deadline {
      throw WebTestError("Timed out while evaluating script: action deadline expired.")
    }
    return value
  }

  /// The element as a remote object, then `DOM.setFileInputFiles` on it.
  func setInputFiles(_ expression: String, paths: [String]) async throws {
    try await setInputFiles(expression, paths: paths, deadline: nil)
  }

  func setInputFiles(_ expression: String, paths: [String], deadline: ContinuousClock.Instant?) async throws {
    try checkNotRetired(operation: "setting input files")
    let evalTimeout = try remainingBudget(until: deadline, operation: "setting input files")
    let result: JSONValue
    do {
      result = try await send(
        "Runtime.evaluate",
        ["expression": .string(expression), "returnByValue": false],
        timeout: evalTimeout)
    } catch let error as CDPError {
      throw JavaScriptError(error.message)
    }
    let exception = result["exceptionDetails"]
    if !exception.isNull {
      throw JavaScriptError(exception["exception"]["description"].string ?? exception["text"].string ?? "exception")
    }
    guard let objectId = result["result"]["objectId"].string else {
      throw JavaScriptError("The expression did not evaluate to an element.")
    }

    let releaseObject: @Sendable () async -> Void = { [session, sessionID, state] in
      let isOpen = state.withLock { !$0.closed }
      guard isOpen, session.isHealthy else { return }
      _ = try? await session.sendUncanceled(
        "Runtime.releaseObject",
        ["objectId": .string(objectId)],
        sessionID: sessionID,
        timeout: .seconds(2))
    }

    do {
      let domTimeout = try remainingBudget(until: deadline, operation: "setting input files")
      _ = try await send("DOM.enable", timeout: domTimeout)
      let setTimeout = try remainingBudget(until: deadline, operation: "setting input files")
      _ = try await send(
        "DOM.setFileInputFiles",
        ["files": .array(paths.map(JSONValue.string)), "objectId": .string(objectId)],
        timeout: setTimeout)
    } catch {
      await releaseObject()
      throw error
    }
    await releaseObject()
    if let deadline, ContinuousClock.now >= deadline {
      throw WebTestError("Timed out while setting input files: action deadline expired.")
    }
  }

  // MARK: - Emulation

  func setViewport(_ viewport: Viewport) async throws {
    _ = try await send(
      "Emulation.setDeviceMetricsOverride",
      [
        "width": JSONValue(viewport.width), "height": JSONValue(viewport.height),
        "deviceScaleFactor": JSONValue(viewport.deviceScaleFactor), "mobile": JSONValue(viewport.touch),
        "screenWidth": JSONValue(viewport.width), "screenHeight": JSONValue(viewport.height),
      ])
    _ = try await send("Emulation.setTouchEmulationEnabled", ["enabled": JSONValue(viewport.touch), "maxTouchPoints": 5])
    let agent = viewport.touch ? Self.phoneUserAgent : session.userAgent
    _ = try await send(
      "Emulation.setUserAgentOverride",
      ["userAgent": .string(agent), "platform": .string(viewport.touch ? "iPhone" : "MacIntel")])
  }

  func addInitScript(_ source: String) async throws {
    _ = try await send("Page.addScriptToEvaluateOnNewDocument", ["source": .string(source)])
  }

  func setTimeZone(_ identifier: String) async throws {
    _ = try await send("Emulation.setTimezoneOverride", ["timezoneId": .string(identifier)])
  }

  /// Safari on an iPhone, as a phone-sized page would be served to one.
  static let phoneUserAgent =
    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

  // MARK: - Input

  func dispatchMouse(_ actions: [MouseAction]) async throws {
    try await dispatchMouse(actions, deadline: nil)
  }

  func dispatchMouse(_ actions: [MouseAction], deadline: ContinuousClock.Instant?) async throws {
    try checkNotRetired(operation: "dispatching mouse input")
    struct PressedMouseEntry {
      let button: MouseButton
      let x: Double
      let y: Double
      let clickCount: Int
    }
    var newlyPressed: [PressedMouseEntry] = []
    var lastPosition: (x: Double, y: Double)?

    do {
      for action in actions {
        let budget = try remainingBudget(until: deadline, operation: "dispatching mouse input")
        let (modifiers, currentButtons) = state.withLock { ($0.modifiers.rawValue, $0.pressedButtons) }
        switch action {
        case .move(let x, let y):
          let activeButton = currentButtons.last
          let params: JSONValue = [
            "type": "mouseMoved", "x": JSONValue(x), "y": JSONValue(y),
            "button": .string(activeButton?.rawValue ?? "none"),
            "buttons": JSONValue(Self.buttonsMask(currentButtons)),
            "modifiers": JSONValue(modifiers),
          ]
          _ = try await send("Input.dispatchMouseEvent", params, timeout: budget)
          lastPosition = (x, y)

        case .down(let x, let y, let button, let clickCount):
          var nextButtons = currentButtons
          let wasAlreadyHeld = nextButtons.contains(button)
          if !wasAlreadyHeld { nextButtons.append(button) }
          let params: JSONValue = [
            "type": "mousePressed", "x": JSONValue(x), "y": JSONValue(y),
            "button": .string(button.rawValue),
            "buttons": JSONValue(Self.buttonsMask(nextButtons)),
            "clickCount": JSONValue(clickCount),
            "modifiers": JSONValue(modifiers),
          ]
          _ = try await send("Input.dispatchMouseEvent", params, timeout: budget)
          // Commit button state only after Chrome acknowledges dispatch.
          if !wasAlreadyHeld {
            state.withLock { state in
              if !state.pressedButtons.contains(button) { state.pressedButtons.append(button) }
            }
            newlyPressed.append(PressedMouseEntry(button: button, x: x, y: y, clickCount: clickCount))
          }
          lastPosition = (x, y)

        case .up(let x, let y, let button, let clickCount):
          let nextButtons = currentButtons.filter { $0 != button }
          let params: JSONValue = [
            "type": "mouseReleased", "x": JSONValue(x), "y": JSONValue(y),
            "button": .string(button.rawValue),
            "buttons": JSONValue(Self.buttonsMask(nextButtons)),
            "clickCount": JSONValue(clickCount),
            "modifiers": JSONValue(modifiers),
          ]
          _ = try await send("Input.dispatchMouseEvent", params, timeout: budget)
          // Commit button release only after Chrome acknowledges dispatch.
          state.withLock { state in
            state.pressedButtons.removeAll { $0 == button }
          }
          if let index = newlyPressed.lastIndex(where: { $0.button == button }) {
            newlyPressed.remove(at: index)
          }
          lastPosition = (x, y)

        case .wheel(let x, let y, let deltaX, let deltaY):
          let params: JSONValue = [
            "type": "mouseWheel", "x": JSONValue(x), "y": JSONValue(y),
            "deltaX": JSONValue(deltaX), "deltaY": JSONValue(deltaY),
            "modifiers": JSONValue(modifiers),
          ]
          _ = try await send("Input.dispatchMouseEvent", params, timeout: budget)
          lastPosition = (x, y)
        }
        if let deadline, ContinuousClock.now >= deadline {
          throw WebTestError("Timed out while dispatching mouse input: action deadline expired.")
        }
      }
    } catch {
      if !newlyPressed.isEmpty {
        var unwindFailed = false
        for entry in newlyPressed.reversed() {
          let (isOpen, modifiers, remainingButtons) = state.withLock { state -> (Bool, Int, [MouseButton]) in
            (!state.closed, state.modifiers.rawValue, state.pressedButtons.filter { $0 != entry.button })
          }
          guard isOpen, session.isHealthy else {
            retire(reason: "cannot release mouse button \(entry.button.rawValue) because page or session is closed.")
            unwindFailed = true
            break
          }
          let unwindX = lastPosition?.x ?? entry.x
          let unwindY = lastPosition?.y ?? entry.y
          do {
            _ = try await session.sendUncanceled(
              "Input.dispatchMouseEvent",
              [
                "type": "mouseReleased", "x": JSONValue(unwindX), "y": JSONValue(unwindY),
                "button": .string(entry.button.rawValue),
                "buttons": JSONValue(Self.buttonsMask(remainingButtons)),
                "clickCount": JSONValue(entry.clickCount),
                "modifiers": JSONValue(modifiers),
              ],
              sessionID: sessionID,
              timeout: .seconds(2))
            state.withLock { $0.pressedButtons.removeAll { $0 == entry.button } }
          } catch let unwindError {
            retire(reason: "failed to release mouse button \(entry.button.rawValue) after dispatch failure: \(unwindError)")
            unwindFailed = true
          }
        }
        if unwindFailed {
          retire(reason: "mouse input state could not be restored after dispatch failure.")
        }
      }
      throw error
    }
  }

  private static func buttons(_ button: MouseButton) -> Int {
    switch button {
    case .left: return 1
    case .right: return 2
    case .middle: return 4
    }
  }

  private static func buttonsMask(_ buttons: [MouseButton]) -> Int {
    buttons.reduce(0) { $0 | Self.buttons($1) }
  }

  func tap(x: Double, y: Double) async throws {
    try await tap(x: x, y: y, deadline: nil)
  }

  func tap(x: Double, y: Double, deadline: ContinuousClock.Instant?) async throws {
    try checkNotRetired(operation: "tapping")
    let modifiers = state.withLock { $0.modifiers.rawValue }
    let startBudget = try remainingBudget(until: deadline, operation: "tapping")
    _ = try await send(
      "Input.dispatchTouchEvent",
      ["type": "touchStart", "touchPoints": [["x": JSONValue(x), "y": JSONValue(y)]], "modifiers": JSONValue(modifiers)],
      timeout: startBudget)
    do {
      let endBudget = try remainingBudget(until: deadline, operation: "tapping")
      _ = try await send(
        "Input.dispatchTouchEvent",
        ["type": "touchEnd", "touchPoints": [], "modifiers": JSONValue(modifiers)],
        timeout: endBudget)
    } catch {
      let isOpen = state.withLock { !$0.closed }
      if isOpen, session.isHealthy {
        do {
          _ = try await session.sendUncanceled(
            "Input.dispatchTouchEvent",
            ["type": "touchCancel", "touchPoints": [], "modifiers": JSONValue(modifiers)],
            sessionID: sessionID,
            timeout: .seconds(2))
        } catch let unwindError {
          retire(reason: "failed to cancel touch gesture after tap failure: \(unwindError)")
        }
      } else {
        retire(reason: "cannot cancel touch gesture because page or session is closed.")
      }
      throw error
    }
    if let deadline, ContinuousClock.now >= deadline {
      throw WebTestError("Timed out while tapping: action deadline expired.")
    }
  }

  func dispatchKeys(_ actions: [KeyAction]) async throws {
    try await dispatchKeys(actions, deadline: nil)
  }

  func dispatchKeys(_ actions: [KeyAction], deadline: ContinuousClock.Instant?) async throws {
    try checkNotRetired(operation: "dispatching keys")
    struct PressedKeyEntry {
      let key: KeyDefinition
      let addedModifier: KeyModifiers?
    }
    var newlyPressed: [PressedKeyEntry] = []

    do {
      for action in actions {
        let budget = try remainingBudget(until: deadline, operation: "dispatching keys")
        switch action {
        case .down(let key):
          let (previousModifiers, nextModifiers) = state.withLock { state -> (KeyModifiers, KeyModifiers) in
            let current = state.modifiers
            var updated = current
            if let modifier = key.modifier { updated.insert(modifier) }
            return (current, updated)
          }
          // With a modifier other than Shift held, a key types nothing
          // (Control+a selects, it does not type "a").
          let typing = nextModifiers.subtracting(.shift).isEmpty ? key.text : nil
          var params: [String: JSONValue] = [
            "type": .string(typing == nil ? "rawKeyDown" : "keyDown"),
            "key": .string(key.key), "code": .string(key.code),
            // No nativeVirtualKeyCode: on a Mac it is read as a macOS key code
            // (27 is Minus there, not Escape), and the mismatch leaves Chrome
            // repeating a phantom key.
            "windowsVirtualKeyCode": JSONValue(key.keyCode),
            "modifiers": JSONValue(nextModifiers.rawValue), "location": JSONValue(key.location),
          ]
          if let typing {
            params["text"] = .string(typing)
            params["unmodifiedText"] = .string(typing)
          }
          _ = try await send("Input.dispatchKeyEvent", .object(params), timeout: budget)
          // Commit modifier state only after Chrome acknowledges dispatch.
          let addedModifier: KeyModifiers? = key.modifier.flatMap { previousModifiers.contains($0) ? nil : $0 }
          if let addedModifier {
            state.withLock { _ = $0.modifiers.insert(addedModifier) }
          }
          if key.modifier == nil || addedModifier != nil {
            newlyPressed.append(PressedKeyEntry(key: key, addedModifier: addedModifier))
          }

        case .up(let key):
          let nextModifiers = state.withLock { state -> KeyModifiers in
            var updated = state.modifiers
            if let modifier = key.modifier { updated.remove(modifier) }
            return updated
          }
          _ = try await send(
            "Input.dispatchKeyEvent",
            [
              "type": "keyUp", "key": .string(key.key), "code": .string(key.code),
              "windowsVirtualKeyCode": JSONValue(key.keyCode),
              "modifiers": JSONValue(nextModifiers.rawValue), "location": JSONValue(key.location),
            ],
            timeout: budget)
          // Commit modifier release only after Chrome acknowledges dispatch.
          if let modifier = key.modifier {
            state.withLock { _ = $0.modifiers.remove(modifier) }
          }
          if let index = newlyPressed.lastIndex(where: { $0.key == key }) {
            newlyPressed.remove(at: index)
          }
        }
        if let deadline, ContinuousClock.now >= deadline {
          throw WebTestError("Timed out while dispatching keys: action deadline expired.")
        }
      }
    } catch {
      if !newlyPressed.isEmpty {
        var unwindFailed = false
        for entry in newlyPressed.reversed() {
          let (isOpen, nextModifiers) = state.withLock { state -> (Bool, KeyModifiers) in
            var updated = state.modifiers
            if let addedModifier = entry.addedModifier { updated.remove(addedModifier) }
            return (!state.closed, updated)
          }
          guard isOpen, session.isHealthy else {
            retire(reason: "cannot release key \(entry.key.key) because page or session is closed.")
            unwindFailed = true
            break
          }
          do {
            _ = try await session.sendUncanceled(
              "Input.dispatchKeyEvent",
              [
                "type": "keyUp", "key": .string(entry.key.key), "code": .string(entry.key.code),
                "windowsVirtualKeyCode": JSONValue(entry.key.keyCode),
                "modifiers": JSONValue(nextModifiers.rawValue), "location": JSONValue(entry.key.location),
              ],
              sessionID: sessionID,
              timeout: .seconds(2))
            if let addedModifier = entry.addedModifier {
              state.withLock { _ = $0.modifiers.remove(addedModifier) }
            }
          } catch let unwindError {
            retire(reason: "failed to release key \(entry.key.key) after dispatch failure: \(unwindError)")
            unwindFailed = true
          }
        }
        if unwindFailed {
          retire(reason: "keyboard modifier state could not be restored after dispatch failure.")
        }
      }
      throw error
    }
  }

  func insertText(_ text: String) async throws {
    try await insertText(text, deadline: nil)
  }

  func insertText(_ text: String, deadline: ContinuousClock.Instant?) async throws {
    try checkNotRetired(operation: "inserting text")
    let budget = try remainingBudget(until: deadline, operation: "inserting text")
    _ = try await send("Input.insertText", ["text": .string(text)], timeout: budget)
    if let deadline, ContinuousClock.now >= deadline {
      throw WebTestError("Timed out while inserting text: action deadline expired.")
    }
  }

  // MARK: - Output

  func screenshot() async throws -> Data {
    let result = try await send("Page.captureScreenshot", ["format": "png"])
    guard let base64 = result["data"].string, let data = Data(base64Encoded: base64) else {
      throw WebTestError("Chrome returned no screenshot.")
    }
    return data
  }

  func drainDiagnostics() async throws -> [Diagnostic] {
    try state.withLock { state in
      guard state.diagnosticsEnabled else {
        throw WebTestError("Chrome cannot collect diagnostics: Runtime/Network instrumentation was not initialized.")
      }
      guard !state.closed, session.isHealthy else {
        throw WebTestError("Chrome cannot collect diagnostics: the page session or browser connection is closed.")
      }
      defer { state.diagnostics.removeAll() }
      return state.diagnostics
    }
  }

  func close() async {
    await close(timeout: .seconds(5))
  }

  /// Marks the page closed and removes its CDP session listeners after the
  /// owning browser context has been disposed (or the browser became unhealthy),
  /// ensuring listeners are never leaked when an earlier `Target.closeTarget`
  /// timed out or failed.
  func detachAfterContextDisposal() {
    state.withLock { $0.closed = true }
    session.removeListeners(sessionID: sessionID)
  }

  func close(timeout: Duration) async {
    let alreadyClosed = state.withLock { state in
      defer { state.closed = true }
      return state.closed
    }
    guard !alreadyClosed else { return }
    guard session.isHealthy else {
      session.removeListeners(sessionID: sessionID)
      return
    }
    do {
      _ = try await session.sendUncanceled(
        "Target.closeTarget", ["targetId": .string(targetID)], sessionID: nil, timeout: max(.milliseconds(100), timeout))
      session.removeListeners(sessionID: sessionID)
    } catch let error as CDPError where error.message.contains("No target with given id") {
      session.removeListeners(sessionID: sessionID)
      return
    } catch {
      guard session.isHealthy else {
        session.removeListeners(sessionID: sessionID)
        return
      }
      state.withLock { $0.closed = false }
      FileHandle.standardError.write(
        Data("web-tests: failed to close Chrome target \(targetID): \(error)\n".utf8))
    }
  }
}
