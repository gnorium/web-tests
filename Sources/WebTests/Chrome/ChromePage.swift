import Foundation

/// One tab in a Chrome context, attached in flat mode.
final class ChromePage: PageDriver, @unchecked Sendable {
  private struct State {
    var mainFrameID = ""
    var documentURL = ""
    /// The lifecycle events seen for each document load, by loader id.
    var lifecycle: [String: Set<String>] = [:]
    var currentLoaderID = ""
    /// Monotonic activation order for main-frame loaders so supersession is
    /// resolved atomically without ever rolling back to an older loader.
    var loaderSequence: UInt64 = 0
    var loaderOrder: [String: UInt64] = [:]
    /// Direct supersession links (`oldLoaderID -> newerLoaderID`).
    var supersededBy: [String: String] = [:]
    var documentStatus: [String: Int] = [:]
    var requests: [String: (url: String, documentURL: String)] = [:]
    var diagnostics: [Diagnostic] = []
    var diagnosticsEnabled = false
    var modifiers: KeyModifiers = []
    /// The mouse button held down, if any: a move while it is held is a
    /// drag, as a person's is (a selection extends, a scrollport autoscrolls).
    var pressed: MouseButton?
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

  convenience init(browser: ChromeBrowser, targetID: String, sessionID: String) {
    self.init(session: browser, targetID: targetID, sessionID: sessionID)
  }

  init(session: any ChromeSession, targetID: String, sessionID: String) {
    self.session = session
    self.targetID = targetID
    self.sessionID = sessionID
  }

  private func send(_ method: String, _ params: JSONValue = [:], timeout: Duration = .seconds(30)) async throws -> JSONValue {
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
    _ = try await send("Page.setLifecycleEventsEnabled", ["enabled": true])
    _ = try await send("Runtime.enable")
    _ = try await send("Network.enable")
    // Focus follows the page even when the window is not the key window,
    // so focus rings, :focus-visible and focus events behave as for a user.
    _ = try await send("Emulation.setFocusEmulationEnabled", ["enabled": true])
    _ = try await send("Page.bringToFront")
    let tree = try await send("Page.getFrameTree")
    let frame = tree["frameTree"]["frame"]
    state.withLock { state in
      state.diagnosticsEnabled = true
      state.mainFrameID = frame["id"].string ?? ""
      state.documentURL = frame["url"].string ?? ""
      if let loaderID = frame["loaderId"].string, !loaderID.isEmpty {
        state.activateLoader(loaderID)
      }
    }
  }

  // MARK: - Events

  private func handle(_ event: CDPEvent) {
    let params = event.params
    switch event.method {
    case "Page.lifecycleEvent":
      guard let loaderID = params["loaderId"].string, !loaderID.isEmpty, let name = params["name"].string else { return }
      state.withLock { state in
        guard params["frameId"].string == state.mainFrameID else { return }
        if name == "init" || state.loaderOrder[loaderID] == nil {
          state.activateLoader(loaderID)
        }
        state.lifecycle[loaderID, default: []].insert(name)
      }

    case "Page.frameNavigated":
      let frame = params["frame"]
      state.withLock { state in
        guard frame["parentId"].isNull, let url = frame["url"].string else { return }
        if let frameID = frame["id"].string, !frameID.isEmpty {
          state.mainFrameID = frameID
        }
        state.documentURL = url
        if let loaderID = frame["loaderId"].string, !loaderID.isEmpty {
          state.activateLoader(loaderID)
        }
      }

    case "Page.loadEventFired":
      state.withLock { state in
        let loaderID = params["loaderId"].string ?? state.currentLoaderID
        guard !loaderID.isEmpty else { return }
        guard state.latestReplacement(for: loaderID) == nil, state.currentLoaderID == loaderID else { return }
        state.lifecycle[loaderID, default: []].insert("load")
      }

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
      state.withLock { $0.requests[id] = (url, documentURL) }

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
      let request = state.withLock { $0.requests.removeValue(forKey: id) }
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
      _ = state.withLock { $0.requests.removeValue(forKey: id) }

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
    let event = loadState == .load ? "load" : "networkIdle"
    var activeLoaderID = initialLoaderID
    var activeBaselineSequence = baselineSequence
    while true {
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
        if state.lifecycle[activeLoaderID]?.contains(event) == true {
          return .completed(NavigationResult(status: state.documentStatus[activeLoaderID]))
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
        if deadline.hasPassed {
          throw WebTestError("Timed out after \(deadline.timeout.secondsText) \(what): no \(event) event.")
        }
        continue
      case .waiting:
        if deadline.hasPassed {
          throw WebTestError("Timed out after \(deadline.timeout.secondsText) \(what): no \(event) event.")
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

  /// The element as a remote object, then `DOM.setFileInputFiles` on it.
  func setInputFiles(_ expression: String, paths: [String]) async throws {
    let result: JSONValue
    do {
      result = try await send("Runtime.evaluate", ["expression": .string(expression), "returnByValue": false])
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
    _ = try await send("DOM.enable")
    _ = try await send("DOM.setFileInputFiles", ["files": .array(paths.map(JSONValue.string)), "objectId": .string(objectId)])
    _ = try await send("Runtime.releaseObject", ["objectId": .string(objectId)])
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
    let modifiers = state.withLock { $0.modifiers.rawValue }
    for action in actions {
      let params: JSONValue
      switch action {
      case .move(let x, let y):
        let pressed = state.withLock { $0.pressed }
        params = [
          "type": "mouseMoved", "x": JSONValue(x), "y": JSONValue(y), "button": .string(pressed?.rawValue ?? "none"),
          "buttons": JSONValue(pressed.map(Self.buttons) ?? 0), "modifiers": JSONValue(modifiers),
        ]
      case .down(let x, let y, let button, let clickCount):
        state.withLock { $0.pressed = button }
        params = [
          "type": "mousePressed", "x": JSONValue(x), "y": JSONValue(y), "button": .string(button.rawValue),
          "buttons": JSONValue(Self.buttons(button)), "clickCount": JSONValue(clickCount), "modifiers": JSONValue(modifiers),
        ]
      case .up(let x, let y, let button, let clickCount):
        state.withLock { $0.pressed = nil }
        params = [
          "type": "mouseReleased", "x": JSONValue(x), "y": JSONValue(y), "button": .string(button.rawValue),
          "buttons": 0, "clickCount": JSONValue(clickCount), "modifiers": JSONValue(modifiers),
        ]
      case .wheel(let x, let y, let deltaX, let deltaY):
        params = [
          "type": "mouseWheel", "x": JSONValue(x), "y": JSONValue(y), "deltaX": JSONValue(deltaX),
          "deltaY": JSONValue(deltaY), "modifiers": JSONValue(modifiers),
        ]
      }
      _ = try await send("Input.dispatchMouseEvent", params)
    }
  }

  private static func buttons(_ button: MouseButton) -> Int {
    switch button {
    case .left: return 1
    case .right: return 2
    case .middle: return 4
    }
  }

  func tap(x: Double, y: Double) async throws {
    let modifiers = state.withLock { $0.modifiers.rawValue }
    _ = try await send(
      "Input.dispatchTouchEvent",
      ["type": "touchStart", "touchPoints": [["x": JSONValue(x), "y": JSONValue(y)]], "modifiers": JSONValue(modifiers)])
    _ = try await send("Input.dispatchTouchEvent", ["type": "touchEnd", "touchPoints": [], "modifiers": JSONValue(modifiers)])
  }

  func dispatchKeys(_ actions: [KeyAction]) async throws {
    for action in actions {
      switch action {
      case .down(let key):
        let modifiers = state.withLock { state -> KeyModifiers in
          if let modifier = key.modifier { state.modifiers.insert(modifier) }
          return state.modifiers
        }
        // With a modifier other than Shift held, a key types nothing
        // (Control+a selects, it does not type "a").
        let typing = modifiers.subtracting(.shift).isEmpty ? key.text : nil
        var params: [String: JSONValue] = [
          "type": .string(typing == nil ? "rawKeyDown" : "keyDown"),
          "key": .string(key.key), "code": .string(key.code),
          // No nativeVirtualKeyCode: on a Mac it is read as a macOS key code
          // (27 is Minus there, not Escape), and the mismatch leaves Chrome
          // repeating a phantom key.
          "windowsVirtualKeyCode": JSONValue(key.keyCode),
          "modifiers": JSONValue(modifiers.rawValue), "location": JSONValue(key.location),
        ]
        if let typing {
          params["text"] = .string(typing)
          params["unmodifiedText"] = .string(typing)
        }
        _ = try await send("Input.dispatchKeyEvent", .object(params))
      case .up(let key):
        let modifiers = state.withLock { state -> KeyModifiers in
          if let modifier = key.modifier { state.modifiers.remove(modifier) }
          return state.modifiers
        }
        _ = try await send(
          "Input.dispatchKeyEvent",
          [
            "type": "keyUp", "key": .string(key.key), "code": .string(key.code),
            "windowsVirtualKeyCode": JSONValue(key.keyCode),
            "modifiers": JSONValue(modifiers.rawValue), "location": JSONValue(key.location),
          ])
      }
    }
  }

  func insertText(_ text: String) async throws {
    _ = try await send("Input.insertText", ["text": .string(text)])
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

  func close(timeout: Duration) async {
    let alreadyClosed = state.withLock { state in
      defer { state.closed = true }
      return state.closed
    }
    guard !alreadyClosed else { return }
    session.removeListeners(sessionID: sessionID)
    guard session.isHealthy else { return }
    do {
      _ = try await session.sendUncanceled(
        "Target.closeTarget", ["targetId": .string(targetID)], sessionID: nil, timeout: max(.milliseconds(100), timeout))
    } catch let error as CDPError where error.message.contains("No target with given id") {
      return
    } catch {
      guard session.isHealthy else { return }
      state.withLock { $0.closed = false }
      FileHandle.standardError.write(
        Data("web-tests: failed to close Chrome target \(targetID): \(error)\n".utf8))
    }
  }
}
