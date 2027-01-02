import Foundation

/// A way to find elements, resolved afresh each time it is used, so it never
/// holds a stale element.
///
/// Actions wait until the element can take them. Before a click, the
/// locator must match exactly one element, and that element must be:
/// - **attached**: in the document;
/// - **visible**: a non-empty box, not `visibility: hidden`;
/// - **stable**: the same box over two animation frames (scrolled into view
///   first when off screen);
/// - **enabled**: not `disabled`, not `aria-disabled="true"`;
/// - **the one hit**: `elementFromPoint` at the click point is the element
///   or inside it, not an overlay on top.
///
/// Each check is retried until the timeout (the page's `defaultTimeout`),
/// and a timeout says which one never held.
public struct Locator: Sendable, CustomStringConvertible {
  enum Step: Sendable {
    case css(String)
    case role(String, name: String?, exact: Bool)
    case text(String, exact: Bool)
    case label(String, exact: Bool)
    case hasText(String, exact: Bool)
    case visible(Bool)
    case nth(Int)

    var json: JSONValue {
      switch self {
      case .css(let selector): return ["kind": "css", "selector": .string(selector)]
      case .role(let role, let name, let exact):
        return ["kind": "role", "role": .string(role), "name": name.map(JSONValue.string) ?? .null, "exact": .bool(exact)]
      case .text(let text, let exact): return ["kind": "text", "text": .string(text), "exact": .bool(exact)]
      case .label(let text, let exact): return ["kind": "label", "text": .string(text), "exact": .bool(exact)]
      case .hasText(let text, let exact): return ["kind": "hasText", "text": .string(text), "exact": .bool(exact)]
      case .visible(let visible): return ["kind": "visible", "visible": .bool(visible)]
      case .nth(let index): return ["kind": "nth", "index": JSONValue(index)]
      }
    }

    var description: String {
      switch self {
      case .css(let selector): return "locator(\(JSONValue.quoted(selector)))"
      case .role(let role, let name, let exact):
        var text = "getByRole(.\(role)"
        if let name { text += ", name: \(JSONValue.quoted(name))" }
        if exact { text += ", exact: true" }
        return text + ")"
      case .text(let text, let exact): return "getByText(\(JSONValue.quoted(text))\(exact ? ", exact: true" : ""))"
      case .label(let text, let exact): return "getByLabel(\(JSONValue.quoted(text))\(exact ? ", exact: true" : ""))"
      case .hasText(let text, let exact): return "filter(hasText: \(JSONValue.quoted(text))\(exact ? ", exact: true" : ""))"
      case .visible(let visible): return "filter(visible: \(visible))"
      case .nth(let index):
        switch index {
        case 0: return "first"
        case -1: return "last"
        default: return "nth(\(index))"
        }
      }
    }
  }

  public let page: Page
  let steps: [Step]

  init(page: Page, steps: [Step]) {
    self.page = page
    self.steps = steps
  }

  public var description: String {
    steps.map(\.description).joined(separator: ".")
  }

  var stepsJSON: JSONValue { .array(steps.map(\.json)) }

  private func appending(_ step: Step) -> Locator {
    Locator(page: page, steps: steps + [step])
  }

  // MARK: - Refining

  /// Elements inside this locator's matching a CSS selector.
  public func locator(_ css: String) -> Locator { appending(.css(css)) }

  public func getByRole(_ role: AriaRole, name: String? = nil, exact: Bool = false) -> Locator {
    appending(.role(role.rawValue, name: name, exact: exact))
  }

  public func getByText(_ text: String, exact: Bool = false) -> Locator { appending(.text(text, exact: exact)) }

  public func getByLabel(_ text: String, exact: Bool = false) -> Locator { appending(.label(text, exact: exact)) }

  /// The matches whose text contains `text` (or equals it, with `exact`).
  public func filter(hasText text: String, exact: Bool = false) -> Locator { appending(.hasText(text, exact: exact)) }

  /// The matches that are (or are not) visible.
  public func filter(visible: Bool) -> Locator { appending(.visible(visible)) }

  /// The match at `index`, counting from the end when negative.
  public func nth(_ index: Int) -> Locator { appending(.nth(index)) }

  public var first: Locator { nth(0) }
  public var last: Locator { nth(-1) }

  // MARK: - Actions

  struct ActionOptions {
    var enabled = true
    var editable = false
    var hitTest = true
    var json: JSONValue { ["enabled": .bool(enabled), "editable": .bool(editable), "hitTest": .bool(hitTest)] }
  }

  private func location(_ fileID: String, _ filePath: String, _ line: Int, _ column: Int) -> CodeLocation {
    CodeLocation(fileID: fileID, filePath: filePath, line: line, column: column)
  }

  /// Retries `operation` until it reports "ok" or the monotonic `deadline`
  /// passes. One remaining-time budget bounds every evaluation and retry.
  private func waitUntilOK(
    _ action: String, deadline: Deadline, location: CodeLocation?,
    operation: (Deadline) async throws -> JSONValue
  ) async throws -> JSONValue {
    var backoff = Backoff()
    var last = "it was never checked"
    while true {
      if deadline.hasPassed {
        let suffix = last.hasSuffix(".") ? "" : "."
        throw WebTestError(
          "\(action) on \(self) timed out after \(deadline.timeout.secondsText): \(last)\(suffix)", location: location)
      }
      var outcome: JSONValue?
      do {
        outcome = try await operation(deadline)
      } catch let error as JavaScriptError where error.isTransient {
        last = "the page was navigating (\(error.message))"
      } catch let error as WebTestError where deadline.hasPassed || deadline.remaining <= .milliseconds(25) {
        if last == "it was never checked" {
          last = error.message
        }
      }
      if let result = outcome {
        if result["status"].string == "ok" {
          if deadline.hasPassed {
            throw WebTestError(
              "\(action) on \(self) timed out after \(deadline.timeout.secondsText): completed after deadline.", location: location)
          }
          return result
        }
        if result["status"].string == "notFillable" {
          let detail = Self.explain(result)
          let suffix = detail.hasSuffix(".") ? "" : "."
          throw WebTestError("\(action) on \(self) failed: \(detail)\(suffix)", location: location)
        }
        last = Self.explain(result)
      }
      let sleepBudget = deadline.remaining
      if sleepBudget <= .zero {
        let suffix = last.hasSuffix(".") ? "" : "."
        throw WebTestError(
          "\(action) on \(self) timed out after \(deadline.timeout.secondsText): \(last)\(suffix)", location: location)
      }
      let delay = min(backoff.next(), sleepBudget)
      if delay > .zero {
        try await Task.sleep(for: delay)
      }
    }
  }

  static func explain(_ result: JSONValue) -> String {
    let detail = result["detail"].string ?? ""
    switch result["status"].string {
    case "notAttached": return "no element matches"
    case "notUnique": return "strict mode: \(detail)"
    default:
      if !detail.isEmpty { return detail }
      if let reason = result["reason"].string, !reason.isEmpty { return reason }
      return result["status"].string ?? "not ready"
    }
  }

  private func ensureNotExpired(
    _ action: String, deadline: Deadline, location: CodeLocation?, stage: String
  ) throws {
    if deadline.hasPassed {
      throw WebTestError(
        "\(action) on \(self) timed out after \(deadline.timeout.secondsText): \(stage).",
        location: location)
    }
  }

  private func actionPoint(
    _ action: String, options: ActionOptions, deadline: Deadline, location: CodeLocation
  ) async throws -> (x: Double, y: Double) {
    let result = try await waitUntilOK(action, deadline: deadline, location: location) { deadline in
      try await page.evaluate(
        InjectedScript.call("actionPoint", stepsJSON, options.json),
        deadline: deadline, action: "\(action) on \(self)", location: location)
    }
    return (result["x"].double ?? 0, result["y"].double ?? 0)
  }

  private func verifyFocusedBeforeInput(
    _ action: String, requireEditable: Bool, deadline: Deadline, location: CodeLocation
  ) async throws {
    try ensureNotExpired(action, deadline: deadline, location: location, stage: "deadline expired before focus check")
    let check = try await page.evaluate(
      InjectedScript.call("verifyFocus", stepsJSON, .bool(requireEditable)),
      deadline: deadline, action: "\(action) on \(self)", location: location)
    if check["ok"].bool != true {
      throw WebTestError("\(action) on \(self) failed: \(Self.explain(check)).", location: location)
    }
  }

  /// Clicks the element's center with the mouse, once it is actionable.
  ///
  /// - Parameter force: Skip the checks that the element is enabled and not
  ///   covered (it must still be visible and stable).
  public func click(
    button: MouseButton = .left, clickCount: Int = 1, force: Bool = false, timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let point = try await actionPoint(
      "click", options: ActionOptions(enabled: !force, hitTest: !force), deadline: deadline, location: here)
    try ensureNotExpired("click", deadline: deadline, location: here, stage: "deadline expired before mouse dispatch")
    try await page.mouse.click(
      x: point.x, y: point.y, button: button, clickCount: clickCount,
      deadline: deadline, action: "click on \(self)", location: here)
    try ensureNotExpired("click", deadline: deadline, location: here, stage: "completed after deadline")
  }

  public func dblclick(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    try await click(clickCount: 2, timeout: timeout, fileID: fileID, filePath: filePath, line: line, column: column)
  }

  /// Taps the element's center with a touch, where the engine emulates touch.
  public func tap(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let point = try await actionPoint("tap", options: ActionOptions(), deadline: deadline, location: here)
    try ensureNotExpired("tap", deadline: deadline, location: here, stage: "deadline expired before touch dispatch")
    try await page.tap(x: point.x, y: point.y, deadline: deadline, action: "tap on \(self)", location: here)
    try ensureNotExpired("tap", deadline: deadline, location: here, stage: "completed after deadline")
  }

  /// Moves the mouse over the element's center.
  public func hover(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let point = try await actionPoint(
      "hover", options: ActionOptions(enabled: false), deadline: deadline, location: here)
    try ensureNotExpired("hover", deadline: deadline, location: here, stage: "deadline expired before mouse move")
    try await page.mouse.move(x: point.x, y: point.y, deadline: deadline, action: "hover on \(self)", location: here)
    try ensureNotExpired("hover", deadline: deadline, location: here, stage: "completed after deadline")
  }

  /// Replaces the field's contents with `text`: focus, select all, then the
  /// text committed as one input, as a paste would. The field must be
  /// visible, enabled and editable.
  public func fill(
    _ text: String, timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    _ = try await actionPoint(
      "fill", options: ActionOptions(editable: true, hitTest: false), deadline: deadline, location: here)
    let selected = try await waitUntilOK("fill", deadline: deadline, location: here) { deadline in
      try await page.evaluate(
        InjectedScript.call("selectContents", stepsJSON),
        deadline: deadline, action: "fill on \(self)", location: here)
    }
    try await verifyFocusedBeforeInput("fill", requireEditable: true, deadline: deadline, location: here)
    if text.isEmpty {
      if selected["empty"].bool != true {
        try await page.keyboard.press("Delete", deadline: deadline, action: "fill on \(self)", location: here)
      }
    } else {
      try await page.keyboard.insertText(text, deadline: deadline, action: "fill on \(self)", location: here)
    }
    try ensureNotExpired("fill", deadline: deadline, location: here, stage: "completed after deadline")
  }

  /// Chooses `paths` (files on the browser's machine) in the file input, as
  /// its chooser would: the input fires `input` and `change`. The input
  /// must be attached; `[]` clears it.
  public func setInputFiles(
    _ paths: [String], timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    _ = try await attached(deadline: deadline, location: here)
    try ensureNotExpired(
      "setInputFiles", deadline: deadline, location: here, stage: "deadline expired before uploading files")
    let expression = """
      (() => {
        const WT = (\(InjectedScript.source))();
        const els = WT.resolve(\(stepsJSON.jsonText));
        if (els.length !== 1) throw new Error('setInputFiles expected 1 element, found ' + els.length);
        return els[0];
      })()
      """
    try await page.setInputFiles(
      expression, paths: paths, deadline: deadline, action: "setInputFiles on \(self)", location: here)
    try ensureNotExpired("setInputFiles", deadline: deadline, location: here, stage: "completed after deadline")
  }

  /// Focuses the element and types `text` a key at a time.
  public func type(
    _ text: String, timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    try await focus(deadline: deadline, location: here)
    try await verifyFocusedBeforeInput("type", requireEditable: false, deadline: deadline, location: here)
    try await page.keyboard.type(text, deadline: deadline, action: "type on \(self)", location: here)
    try ensureNotExpired("type", deadline: deadline, location: here, stage: "completed after deadline")
  }

  /// Focuses the element and presses a key or chord ("Enter",
  /// "Shift+PageDown").
  public func press(
    _ key: String, timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    try await focus(deadline: deadline, location: here)
    try await verifyFocusedBeforeInput("press", requireEditable: false, deadline: deadline, location: here)
    try await page.keyboard.press(key, deadline: deadline, action: "press on \(self)", location: here)
    try ensureNotExpired("press", deadline: deadline, location: here, stage: "completed after deadline")
  }

  public func focus(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    try await focus(deadline: deadline, location: here)
  }

  private func focus(deadline: Deadline, location: CodeLocation) async throws {
    _ = try await waitUntilOK("focus", deadline: deadline, location: location) { deadline in
      try await page.evaluate(
        InjectedScript.call("focus", stepsJSON),
        deadline: deadline, action: "focus on \(self)", location: location)
    }
  }

  /// Clicks a checkbox or radio if it is not checked, then waits until it
  /// is.
  public func check(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    try await setChecked(true, timeout: timeout, location: location(fileID, filePath, line, column))
  }

  public func uncheck(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    try await setChecked(false, timeout: timeout, location: location(fileID, filePath, line, column))
  }

  private func setChecked(_ checked: Bool, timeout: Duration?, location: CodeLocation) async throws {
    let action = checked ? "check" : "uncheck"
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let current = try await waitUntilOK(action, deadline: deadline, location: location) { deadline in
      let result = try await inspect(deadline: deadline, action: "\(action) on \(self)", location: location)
      switch result["count"].int ?? 0 {
      case 0: return ["status": "notAttached"]
      case 1:
        let envelope = result["checked"]
        guard envelope["kind"].string == "ok", envelope["value"].bool != nil else {
          let reason = envelope["reason"].string
            ?? "\(result["description"].string ?? "the element") does not support checked state"
          return ["status": "unsupported", "detail": .string(reason)]
        }
        var object = result.object ?? [:]
        object["status"] = "ok"
        return .object(object)
      default:
        return ["status": "notUnique", "detail": .string("it matches \(result["count"].int ?? 0) elements: \(result["detail"].string ?? "")")]
      }
    }
    if current["checked"]["value"].bool == checked {
      try ensureNotExpired(action, deadline: deadline, location: location, stage: "completed after deadline")
      return
    }
    let point = try await actionPoint(action, options: ActionOptions(), deadline: deadline, location: location)
    try ensureNotExpired(action, deadline: deadline, location: location, stage: "deadline expired before click")
    try await page.mouse.click(x: point.x, y: point.y, deadline: deadline, action: "\(action) on \(self)", location: location)
    while true {
      if deadline.hasPassed {
        throw WebTestError("\(action) on \(self): clicking did not change its state.", location: location)
      }
      do {
        let after = try await inspect(deadline: deadline, action: "\(action) on \(self)", location: location)
        let envelope = after["checked"]
        if envelope["kind"].string == "ok", envelope["value"].bool == checked {
          if deadline.hasPassed {
            throw WebTestError("\(action) on \(self): clicking did not change its state.", location: location)
          }
          return
        }
      } catch let error as JavaScriptError where error.isTransient {
        // Retry until the page settles or the monotonic deadline passes.
      } catch is WebTestError where deadline.hasPassed || deadline.remaining <= .milliseconds(25) {
        throw WebTestError("\(action) on \(self): clicking did not change its state.", location: location)
      }
      let sleepBudget = deadline.remaining
      if sleepBudget <= .zero {
        throw WebTestError("\(action) on \(self): clicking did not change its state.", location: location)
      }
      try await Task.sleep(for: min(.milliseconds(50), sleepBudget))
    }
  }

  // MARK: - Reading (no waiting)

  func inspect(_ options: JSONValue = [:], timeout: Duration? = nil) async throws -> JSONValue {
    let script = InjectedScript.call("inspect", stepsJSON, options)
    if let timeout {
      return try await page.evaluate(script, timeout: timeout)
    }
    return try await page.evaluate(script)
  }

  func inspect(
    _ options: JSONValue = [:], deadline: Deadline, action: String = "inspect", location: CodeLocation? = nil
  ) async throws -> JSONValue {
    let script = InjectedScript.call("inspect", stepsJSON, options)
    return try await page.evaluate(script, deadline: deadline, action: action, location: location)
  }

  /// How many elements match now.
  public func count() async throws -> Int {
    try await inspect()["count"].int ?? 0
  }

  /// Whether exactly one element matches and it is visible, now.
  public func isVisible() async throws -> Bool {
    try await inspect()["visible"].bool ?? false
  }

  /// The text of every match, whitespace collapsed.
  public func allTextContents() async throws -> [String] {
    (try await inspect(["all": true])["texts"].array ?? []).compactMap(\.string)
  }

  /// The visible text of every match (`innerText`), whitespace collapsed.
  public func allInnerTexts() async throws -> [String] {
    (try await inspect(["all": true, "innerText": true])["texts"].array ?? []).compactMap(\.string)
  }

  /// A locator for each current match.
  public func all() async throws -> [Locator] {
    (0..<(try await count())).map { nth($0) }
  }

  /// The one match's text content, whitespace collapsed; waits for it to be
  /// attached.
  public func textContent(timeout: Duration? = nil) async throws -> String {
    try await attached(timeout: timeout)["text"].string ?? ""
  }

  public func innerText(timeout: Duration? = nil) async throws -> String {
    try await attached(timeout: timeout)["innerText"].string ?? ""
  }

  public func getAttribute(_ name: String, timeout: Duration? = nil) async throws -> String? {
    try await attached(options: ["attribute": .string(name)], timeout: timeout)["attribute"].string
  }

  public func inputValue(
    timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws -> String {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let result = try await waitUntilOK("inputValue", deadline: deadline, location: here) { deadline in
      let inspected = try await inspect(deadline: deadline, action: "inputValue on \(self)", location: here)
      switch inspected["count"].int ?? 0 {
      case 0: return ["status": "notAttached"]
      case 1:
        let envelope = inspected["value"]
        guard envelope["kind"].string == "ok", let value = envelope["value"].string else {
          let reason = envelope["reason"].string
            ?? "\(inspected["description"].string ?? "the element") does not support input value"
          return ["status": "unsupported", "detail": .string(reason)]
        }
        return ["status": "ok", "value": .string(value)]
      default:
        return ["status": "notUnique", "detail": .string("it matches \(inspected["count"].int ?? 0) elements: \(inspected["detail"].string ?? "")")]
      }
    }
    return result["value"].string ?? ""
  }

  /// The element's box in viewport CSS pixels, or nil when it is not
  /// visible.
  public func boundingBox(timeout: Duration? = nil) async throws -> BoundingBox? {
    let result = try await attached(timeout: timeout)
    guard result["visible"].bool == true else { return nil }
    return try result["box"].decode(as: BoundingBox.self)
  }

  /// Evaluates `function` (a JavaScript function source taking the element)
  /// on the one match: `"el => el.scrollHeight"`.
  ///
  /// Resolves matches, enforces uniqueness (`length === 1`), and invokes
  /// `function` within the same JavaScript evaluation. Only pre-invocation
  /// resolution failures are retried; errors thrown by `function` propagate
  /// immediately without retry.
  public func evaluate(_ function: String, timeout: Duration? = nil) async throws -> JSONValue {
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    let expression = """
      (async () => {
        const WT = (\(InjectedScript.source))();
        const elements = WT.resolve(\(stepsJSON.jsonText));
        if (elements.length === 0) return { status: 'notAttached', detail: 'no element matches' };
        if (elements.length > 1) {
          return {
            status: 'notUnique',
            detail: 'it matches ' + elements.length + ' elements: '
              + elements.slice(0, 5).map(WT.describe).join(', ')
              + (elements.length > 5 ? ', …' : '')
          };
        }
        try {
          const fn = (\(function));
          const value = await fn(elements[0]);
          return { status: 'ok', value: value === undefined ? null : value };
        } catch (error) {
          return { status: 'userError', message: String(error && error.stack || error) };
        }
      })()
      """
    let result = try await waitUntilOK("evaluate", deadline: deadline, location: nil) { deadline in
      let outcome = try await page.evaluate(expression, deadline: deadline, action: "evaluate on \(self)")
      if outcome["status"].string == "userError" {
        throw JavaScriptError(outcome["message"].string ?? "Locator evaluation threw an exception.")
      }
      return outcome
    }
    return result["value"]
  }

  /// Waits until exactly one element matches and returns what `inspect`
  /// read of it.
  private func attached(options: JSONValue = [:], timeout: Duration?) async throws -> JSONValue {
    try await attached(options: options, deadline: Deadline(timeout ?? page.defaultTimeout), location: nil)
  }

  private func attached(
    options: JSONValue = [:], deadline: Deadline, location: CodeLocation?
  ) async throws -> JSONValue {
    try await waitUntilOK("read", deadline: deadline, location: location) { deadline in
      let result = try await inspect(options, deadline: deadline, action: "read on \(self)", location: location)
      switch result["count"].int ?? 0 {
      case 0: return ["status": "notAttached"]
      case 1:
        var object = result.object ?? [:]
        object["status"] = "ok"
        return .object(object)
      default: return ["status": "notUnique", "detail": .string("it matches \(result["count"].int ?? 0) elements: \(result["detail"].string ?? "")")]
      }
    }
  }

  /// Waits for the element to reach `state`.
  public func waitFor(
    _ state: ElementState = .visible, timeout: Duration? = nil,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column
  ) async throws {
    let here = location(fileID, filePath, line, column)
    let deadline = Deadline(timeout ?? page.defaultTimeout)
    _ = try await waitUntilOK("waitFor(.\(state))", deadline: deadline, location: here) { deadline in
      let result = try await inspect(deadline: deadline, action: "waitFor(.\(state)) on \(self)", location: here)
      let count = result["count"].int ?? 0
      let visible = result["visible"].bool ?? false
      let ok: Bool
      switch state {
      case .attached: ok = count >= 1
      case .detached: ok = count == 0
      case .visible: ok = count == 1 && visible
      case .hidden: ok = count == 0 || (count == 1 && !visible)
      }
      return ok ? ["status": "ok"] : ["status": "waiting", "detail": .string(Self.stateText(result))]
    }
  }

  /// What `inspect` found, in words.
  static func stateText(_ result: JSONValue) -> String {
    let count = result["count"].int ?? 0
    switch count {
    case 0: return "no element matches"
    case 1:
      let description = result["description"].string ?? "the element"
      if result["visible"].bool == true { return "\(description) is visible" }
      return "\(description) is not visible (\(result["hiddenReason"].string ?? "hidden"))"
    default: return "it matches \(count) elements: \(result["detail"].string ?? "")"
    }
  }
}

/// The states `Locator.waitFor` can wait for.
public enum ElementState: String, Sendable {
  case attached, detached, visible, hidden
}

/// A box in viewport CSS pixels.
public struct BoundingBox: Sendable, Hashable, Decodable, CustomStringConvertible {
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double

  public var minX: Double { x }
  public var maxX: Double { x + width }
  public var minY: Double { y }
  public var maxY: Double { y + height }

  public var description: String {
    "(x: \(Self.format(x)), y: \(Self.format(y)), width: \(Self.format(width)), height: \(Self.format(height)))"
  }

  private static func format(_ value: Double) -> String {
    value.rounded() == value ? "\(Int(value))" : String(format: "%.1f", value)
  }
}
