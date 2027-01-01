import Foundation

/// The window of a Safari session.
final class SafariPage: PageDriver, @unchecked Sendable {
  private struct State {
    var pending: [Diagnostic] = []
    var viewportSize: Viewport?
    var hasNavigated = false
    var captureInstalled = false
  }

  private let session: any SafariSessionTransport
  private let state = Locked(State())

  convenience init(context: SafariContext) {
    self.init(session: context)
  }

  init(session: any SafariSessionTransport) {
    self.session = session
  }

  /// Whether the post-navigation diagnostic capture script has been installed
  /// on the current document.
  var hasInstalledCapture: Bool {
    state.withLock { $0.captureInstalled }
  }

  // MARK: - Navigation

  func navigate(to url: URL, waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult {
    if state.withLock({ $0.hasNavigated }) {
      try await collect()
    }
    // A page loaded in a window that is not in front gets no animation
    // frames, and whatever it defers to one (hydration, say) never runs.
    try? await ensureFrontmost()
    // Navigate To returns once the document has loaded (page load strategy
    // "normal").
    _ = try await session.command("POST", "url", ["url": .string(url.absoluteString)], timeout: timeout.milliseconds / 1000 + 5)
    state.withLock { state in
      state.hasNavigated = true
      state.captureInstalled = false
    }
    return try await afterLoad(waitUntil, timeout: timeout)
  }

  func reload(waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult {
    if state.withLock({ $0.hasNavigated }) {
      try await collect()
    }
    try? await ensureFrontmost()
    _ = try await session.command("POST", "refresh", timeout: timeout.milliseconds / 1000 + 5)
    state.withLock { state in
      state.hasNavigated = true
      state.captureInstalled = false
    }
    return try await afterLoad(waitUntil, timeout: timeout)
  }

  func waitForLoadState(_ state: LoadState, timeout: Duration) async throws {
    let deadline = Deadline(timeout)
    while try await evaluate("document.readyState").string != "complete" {
      if deadline.hasPassed { throw WebTestError("Timed out after \(timeout.secondsText) waiting for load.") }
      try await Task.sleep(for: .milliseconds(50))
    }
    _ = try await afterLoad(state, timeout: deadline.remaining)
  }

  private func afterLoad(_ state: LoadState, timeout: Duration) async throws -> NavigationResult {
    _ = try await evaluate(Self.captureScript)
    self.state.withLock { $0.captureInstalled = true }
    if state == .networkIdle {
      // No network events in WebDriver: idle is the resource timeline
      // standing still for half a second.
      let deadline = Deadline(timeout)
      var count = -1
      var stableSince = ContinuousClock.now
      while true {
        let now = try await evaluate("performance.getEntriesByType('resource').length").int ?? 0
        if now != count {
          count = now
          stableSince = .now
        } else if ContinuousClock.now - stableSince >= .milliseconds(500) {
          break
        }
        if deadline.hasPassed { throw WebTestError("Timed out after \(timeout.secondsText) waiting for the network to go idle.") }
        try await Task.sleep(for: .milliseconds(100))
      }
    }
    let status = try? await evaluate(
      "(performance.getEntriesByType('navigation')[0] || {}).responseStatus ?? null"
    ).int
    return NavigationResult(status: status)
  }

  /// Hooks console.error, uncaught errors, unhandled rejections, failed
  /// subresources and fetch responses into a buffer the driver drains.
  static let captureScript = """
    (() => {
      if (window.__webTestsCapture) return true;
      const store = window.__webTestsCapture = [];
      const push = (kind, message, extra) => store.push(Object.assign({ kind, message: String(message), documentURL: location.href }, extra || {}));
      const text = (value) => {
        if (typeof value === 'string') return value;
        // Safari's stack leaves out the message: give both.
        if (value instanceof Error) return value.name + ': ' + value.message + (value.stack ? '\\n' + value.stack : '');
        try { return JSON.stringify(value); } catch (e) { return String(value); }
      };
      const consoleError = console.error;
      console.error = function (...args) { push('consoleError', args.map(text).join(' ')); return consoleError.apply(this, args); };
      addEventListener('error', (event) => {
        const target = event.target;
        if (target && target !== window && (target.src || target.href)) {
          const url = target.src || target.href;
          push('requestFailed', 'failed to load ' + url, { url });
        } else {
          push('pageError', event.error ? text(event.error) : event.message, { url: event.filename || null });
        }
      }, true);
      addEventListener('unhandledrejection', (event) => push('pageError', 'Unhandled rejection: ' + text(event.reason)));
      const fetch = window.fetch;
      if (fetch) {
        window.fetch = function (...args) {
          return fetch.apply(this, args).then((response) => {
            if (response.status >= 400) push('httpError', 'HTTP ' + response.status + ' for ' + response.url, { url: response.url, status: response.status });
            return response;
          }, (error) => {
            const url = String(args[0] && args[0].url || args[0]);
            if (!(error && error.name === 'AbortError')) push('requestFailed', text(error) + ' for ' + url, { url: new URL(url, location.href).href });
            throw error;
          });
        };
      }
      const status = (performance.getEntriesByType('navigation')[0] || {}).responseStatus;
      if (status >= 400) push('httpError', 'HTTP ' + status + ' for ' + location.href, { url: location.href, status });
      return true;
    })()
    """

  // MARK: - Scripts

  func evaluate(_ expression: String) async throws -> JSONValue {
    try await evaluate(expression, timeout: .seconds(60))
  }

  func evaluate(_ expression: String, timeout: Duration) async throws -> JSONValue {
    let script = """
      const done = arguments[arguments.length - 1];
      Promise.resolve().then(() => (\(expression)))
        .then((value) => done({ __webTestsValue: value === undefined ? null : value }),
              (error) => done({ __webTestsError: String(error && error.stack || error) }));
      """
    let clamped = max(.milliseconds(1), timeout)
    let result: JSONValue = try await withTimeout(
      clamped,
      error: { WebTestError("Safari did not finish script evaluation within \(clamped.secondsText).") }
    ) { [session] in
      do {
        return try await session.command(
          "POST", "execute/async", ["script": .string(script), "args": []],
          timeout: max(0.2, clamped.milliseconds / 1000))
      } catch let error as WebDriverError {
        let transient =
          ["no such window", "script timeout", "unknown error"].contains(error.error)
          || (error.error == "javascript error"
            && [
              "Execution context was destroyed",
              "Inspected target navigated",
              "document was unloaded",
              "Document was unloaded",
            ].contains { error.message.contains($0) })
        throw JavaScriptError(error.message, isTransient: transient)
      }
    }
    if let message = result["__webTestsError"].string {
      throw JavaScriptError(message)
    }
    return result["__webTestsValue"]
  }

  /// WebDriver: the element the script returns, then its value set to the
  /// path (Element Send Keys on a file input).
  func setInputFiles(_ expression: String, paths: [String]) async throws {
    let result: JSONValue
    do {
      result = try await session.command("POST", "execute/sync", ["script": .string("return (\(expression));"), "args": []])
    } catch let error as WebDriverError {
      throw JavaScriptError(error.message)
    }
    guard let element = result["element-6066-11e4-a52e-4f735466cecf"].string else {
      throw JavaScriptError("The expression did not evaluate to an element.")
    }
    _ = try await session.command("POST", "element/\(element)/value", ["text": .string(paths.joined(separator: "\n"))])
  }

  // MARK: - Emulation

  func addInitScript(_ source: String) async throws {
    throw EngineLimitation(engine: .safari, reason: "no script before a document's own over WebDriver.")
  }

  func setTimeZone(_ identifier: String) async throws {
    throw EngineLimitation(engine: .safari, reason: "no time zone emulation over WebDriver.")
  }

  func setViewport(_ viewport: Viewport) async throws {
    if viewport.touch {
      throw EngineLimitation(
        engine: .safari,
        reason: "no touch emulation over WebDriver; use Viewport.narrow for the 375-wide layout, or the iOS Simulator for a real phone.")
    }
    // The window's outer size includes the toolbar: size it, measure the
    // difference, and size it again.
    var width = viewport.width
    var height = viewport.height
    for _ in 0..<3 {
      _ = try await session.command("POST", "window/rect", ["width": JSONValue(width), "height": JSONValue(height)])
      let inner = try await evaluate("[innerWidth, innerHeight]")
      let innerWidth = inner[0].int ?? 0
      let innerHeight = inner[1].int ?? 0
      if innerWidth == viewport.width && innerHeight == viewport.height { break }
      width += viewport.width - innerWidth
      height += viewport.height - innerHeight
    }
    let inner = try await evaluate("[innerWidth, innerHeight]")
    if inner[0].int != viewport.width {
      throw EngineLimitation(
        engine: .safari,
        reason: "Safari's window could not be made \(viewport.width) CSS pixels wide (it is \(inner[0].int ?? 0)).")
    }
    state.withLock { $0.viewportSize = viewport }
  }

  // MARK: - Input

  /// Safari delivers simulated pointer events only to its key window: with
  /// another app in front, a click is silently dropped (keys still arrive).
  /// So bring Safari forward first when its page has lost focus.
  private func ensureFrontmost() async throws {
    if try await hasFocus() { return }
    // macOS may turn an activation down while the user is busy in another
    // app, so ask again each second.
    let deadline = Deadline(.seconds(6))
    while !deadline.hasPassed {
      let open = Process()
      open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      open.arguments = ["-b", "com.apple.Safari"]
      open.standardOutput = FileHandle.nullDevice
      open.standardError = FileHandle.nullDevice
      try open.run()
      open.waitUntilExit()
      for _ in 0..<20 {
        if try await hasFocus() { return }
        try await Task.sleep(for: .milliseconds(50))
      }
    }
    throw WebTestError(
      "Safari's automation window is not in front and could not be brought there; Safari drops pointer input to a window that is not the key window. Leave the Mac to the test while Safari runs.")
  }

  private func hasFocus() async throws -> Bool {
    try await evaluate("document.hasFocus()").bool == true
  }

  func dispatchMouse(_ actions: [MouseAction]) async throws {
    let batches = try Self.mouseActionBatches(for: actions)
    guard !batches.isEmpty else { return }
    try await ensureFrontmost()
    try await sendActionBatches(batches)
    // Focus lost while the actions ran means they were most likely dropped:
    // bring Safari back and send them once more.
    if try await !hasFocus() {
      try await ensureFrontmost()
      try await sendActionBatches(batches)
    }
  }

  private func sendActionBatches(_ batches: [JSONValue]) async throws {
    for batch in batches {
      _ = try await session.command("POST", "actions", batch)
    }
  }

  private static func mouseActionBatches(for actions: [MouseAction]) throws -> [JSONValue] {
    var batches: [JSONValue] = []
    var steps: [JSONValue] = []

    func flushPointerSteps() {
      guard !steps.isEmpty else { return }
      batches.append([
        "actions": [[
          "type": "pointer",
          "id": "mouse",
          "parameters": ["pointerType": "mouse"],
          "actions": .array(steps),
        ]]
      ])
      steps.removeAll(keepingCapacity: true)
    }

    for action in actions {
      switch action {
      case .wheel(let x, let y, let deltaX, let deltaY):
        flushPointerSteps()
        let ix = try roundedInt(x, name: "x")
        let iy = try roundedInt(y, name: "y")
        let idx = try roundedInt(deltaX, name: "deltaX")
        let idy = try roundedInt(deltaY, name: "deltaY")
        // A wheel is its own input source in WebDriver.
        batches.append([
          "actions": [[
            "type": "wheel",
            "id": "wheel",
            "actions": [[
              "type": "scroll", "x": JSONValue(ix), "y": JSONValue(iy), "origin": "viewport",
              "deltaX": JSONValue(idx), "deltaY": JSONValue(idy), "duration": 0,
            ]],
          ]]
        ])
      case .move(let x, let y):
        steps.append(try pointerMove(x, y))
      case .down(let x, let y, let button, _):
        steps.append(try pointerMove(x, y))
        steps.append(["type": "pointerDown", "button": JSONValue(buttonIndex(button))])
      case .up(let x, let y, let button, _):
        steps.append(try pointerMove(x, y))
        steps.append(["type": "pointerUp", "button": JSONValue(buttonIndex(button))])
      }
    }
    flushPointerSteps()
    return batches
  }

  private static func roundedInt(_ value: Double, name: String) throws -> Int {
    guard value.isFinite else {
      throw WebTestError("Safari mouse action received non-finite \(name) value: \(value).")
    }
    let rounded = value.rounded()
    guard let integer = Int(exactly: rounded) else {
      throw WebTestError("Safari mouse action \(name) value is out of integer range: \(value).")
    }
    return integer
  }

  private static func pointerMove(_ x: Double, _ y: Double) throws -> JSONValue {
    let ix = try roundedInt(x, name: "x")
    let iy = try roundedInt(y, name: "y")
    return ["type": "pointerMove", "x": JSONValue(ix), "y": JSONValue(iy), "origin": "viewport", "duration": 0]
  }

  private static func buttonIndex(_ button: MouseButton) -> Int {
    switch button {
    case .left: return 0
    case .middle: return 1
    case .right: return 2
    }
  }

  func tap(x: Double, y: Double) async throws {
    throw EngineLimitation(engine: .safari, reason: "no touch input over WebDriver on macOS.")
  }

  func dispatchKeys(_ actions: [KeyAction]) async throws {
    guard !actions.isEmpty else { return }
    let steps: [JSONValue] = actions.map { action in
      switch action {
      case .down(let key): return ["type": "keyDown", "value": .string(key.webDriverValue)]
      case .up(let key): return ["type": "keyUp", "value": .string(key.webDriverValue)]
      }
    }
    _ = try await session.command("POST", "actions", ["actions": [["type": "key", "id": "keyboard", "actions": .array(steps)]]])
  }

  func insertText(_ text: String) async throws {
    // WebDriver has no input-method commit; type the characters.
    var actions: [KeyAction] = []
    for character in text {
      let key = KeyDefinition(key: String(character), code: "", keyCode: 0, text: String(character), webDriverValue: String(character))
      actions.append(.down(key))
      actions.append(.up(key))
    }
    try await dispatchKeys(actions)
  }

  // MARK: - Output

  func screenshot() async throws -> Data {
    guard let base64 = try await session.command("GET", "screenshot").string, let data = Data(base64Encoded: base64) else {
      throw WebTestError("Safari returned no screenshot.")
    }
    return data
  }

  /// Moves what the page's capture script has buffered into `pending`, and
  /// installs the script if this document has none yet (after a click
  /// navigated, say). Throws `WebTestError` whenever collection fails so
  /// callers never mistake a broken collector for a clean page.
  private func collect() async throws {
    let payload: JSONValue
    do {
      payload = try await evaluate(
        """
        (() => {
          const store = window.__webTestsCapture;
          if (store === undefined) { \(Self.captureScript); return { installed: false, invalid: false, entries: [] }; }
          if (!Array.isArray(store)) return { installed: false, invalid: true, entries: [] };
          return { installed: true, invalid: false, entries: store.splice(0) };
        })()
        """)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as WebTestError {
      throw error
    } catch {
      throw WebTestError("Safari failed to collect page diagnostics: \(error)")
    }
    if payload["invalid"].bool == true {
      throw WebTestError("Safari diagnostic capture buffer was overwritten with a non-array value.")
    }
    guard let items = payload["entries"].array ?? payload.array else {
      throw WebTestError("Safari diagnostic collector returned an unexpected payload: \(payload.jsonText)")
    }
    let diagnostics: [Diagnostic] = items.compactMap { entry in
      guard let kind = entry["kind"].string.flatMap(Diagnostic.Kind.init(rawValue:)) else { return nil }
      return Diagnostic(
        kind: kind, message: entry["message"].string ?? "", url: entry["url"].string, status: entry["status"].int,
        documentURL: entry["documentURL"].string)
    }
    state.withLock { state in
      state.captureInstalled = true
      state.pending.append(contentsOf: diagnostics)
    }
  }

  func drainDiagnostics() async throws -> [Diagnostic] {
    try await collect()
    return state.withLock { state in
      defer { state.pending.removeAll() }
      return state.pending
    }
  }

  func close() async {}
}
