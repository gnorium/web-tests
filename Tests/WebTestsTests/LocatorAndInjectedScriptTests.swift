import Foundation
import Testing
@testable import WebTests
@testable import WebTestsTesting

/// Locator deadline, page input state, and `InjectedScript` verification suite.
/// Runs Chrome headless and deterministic in-process `PageDriver` mocks only (never Safari).
@Suite("Locator deadlines, page input state and InjectedScript semantics")
struct LocatorAndInjectedScriptTests {
  private static let chromeConfiguration = BrowserTestConfiguration(
    baseURL: URL(string: "about:blank")!,
    engines: [.chrome])

  // MARK: - Deterministic Driver Test Doubles

  private final class RecordingDeadlinePageDriver: DeadlineBoundedPageDriver, @unchecked Sendable {
    private struct State {
      var evaluateDeadlines: [ContinuousClock.Instant?] = []
      var mouseDeadlines: [ContinuousClock.Instant?] = []
      var mouseBatches: [[MouseAction]] = []
      var tapDeadlines: [ContinuousClock.Instant?] = []
      var keyDeadlines: [ContinuousClock.Instant?] = []
      var keyBatches: [[KeyAction]] = []
      var insertTextDeadlines: [ContinuousClock.Instant?] = []
      var setInputFilesDeadlines: [ContinuousClock.Instant?] = []
      var evaluateHandler: @Sendable (String, ContinuousClock.Instant?) async throws -> JSONValue
      var mouseHandler: @Sendable ([MouseAction], ContinuousClock.Instant?) async throws -> Void
      var tapHandler: @Sendable (Double, Double, ContinuousClock.Instant?) async throws -> Void
      var keyHandler: @Sendable ([KeyAction], ContinuousClock.Instant?) async throws -> Void
      var insertTextHandler: @Sendable (String, ContinuousClock.Instant?) async throws -> Void
      var setInputFilesHandler: @Sendable (String, [String], ContinuousClock.Instant?) async throws -> Void
    }

    private let state: Locked<State>

    init(
      evaluateHandler: @escaping @Sendable (String, ContinuousClock.Instant?) async throws -> JSONValue = { expr, _ in
        if expr.contains("WT.actionPoint(") {
          return ["status": "ok", "x": 12, "y": 24]
        }
        if expr.contains("WT.selectContents(") {
          return ["status": "ok", "ok": true, "empty": true]
        }
        if expr.contains("WT.focus(") || expr.contains("WT.verifyFocus(") {
          return ["status": "ok", "ok": true]
        }
        if expr.contains("WT.inspect(") {
          return [
            "count": 1,
            "description": "<input>",
            "visible": true,
            "enabled": true,
            "editable": true,
            "checked": ["kind": "ok", "value": false],
            "value": ["kind": "ok", "value": ""],
            "focused": true,
          ]
        }
        return .null
      },
      mouseHandler: @escaping @Sendable ([MouseAction], ContinuousClock.Instant?) async throws -> Void = { _, _ in },
      tapHandler: @escaping @Sendable (Double, Double, ContinuousClock.Instant?) async throws -> Void = { _, _, _ in },
      keyHandler: @escaping @Sendable ([KeyAction], ContinuousClock.Instant?) async throws -> Void = { _, _ in },
      insertTextHandler: @escaping @Sendable (String, ContinuousClock.Instant?) async throws -> Void = { _, _ in },
      setInputFilesHandler: @escaping @Sendable (String, [String], ContinuousClock.Instant?) async throws -> Void = { _, _, _ in }
    ) {
      self.state = Locked(
        State(
          evaluateHandler: evaluateHandler,
          mouseHandler: mouseHandler,
          tapHandler: tapHandler,
          keyHandler: keyHandler,
          insertTextHandler: insertTextHandler,
          setInputFilesHandler: setInputFilesHandler))
    }

    var evaluateDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.evaluateDeadlines } }
    var mouseDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.mouseDeadlines } }
    var mouseBatches: [[MouseAction]] { state.withLock { $0.mouseBatches } }
    var tapDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.tapDeadlines } }
    var keyDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.keyDeadlines } }
    var keyBatches: [[KeyAction]] { state.withLock { $0.keyBatches } }
    var insertTextDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.insertTextDeadlines } }
    var setInputFilesDeadlines: [ContinuousClock.Instant?] { state.withLock { $0.setInputFilesDeadlines } }

    func setKeyHandler(_ handler: @escaping @Sendable ([KeyAction], ContinuousClock.Instant?) async throws -> Void) {
      state.withLock { $0.keyHandler = handler }
    }

    func setMouseHandler(_ handler: @escaping @Sendable ([MouseAction], ContinuousClock.Instant?) async throws -> Void) {
      state.withLock { $0.mouseHandler = handler }
    }

    func navigate(to url: URL, waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
    func reload(waitUntil: LoadState, timeout: Duration) async throws -> NavigationResult { .init(status: 200) }
    func waitForLoadState(_ state: LoadState, timeout: Duration) async throws {}

    func evaluate(_ expression: String) async throws -> JSONValue {
      try await evaluate(expression, deadline: nil)
    }

    func evaluate(_ expression: String, timeout: Duration) async throws -> JSONValue {
      try await evaluate(expression, deadline: .now + timeout)
    }

    func evaluate(_ expression: String, deadline: ContinuousClock.Instant?) async throws -> JSONValue {
      let handler = state.withLock { state -> @Sendable (String, ContinuousClock.Instant?) async throws -> JSONValue in
        state.evaluateDeadlines.append(deadline)
        return state.evaluateHandler
      }
      return try await handler(expression, deadline)
    }

    func setViewport(_ viewport: Viewport) async throws {}
    func setTimeZone(_ identifier: String) async throws {}
    func addInitScript(_ source: String) async throws {}

    func dispatchMouse(_ actions: [MouseAction]) async throws {
      try await dispatchMouse(actions, deadline: nil)
    }

    func dispatchMouse(_ actions: [MouseAction], deadline: ContinuousClock.Instant?) async throws {
      let handler = state.withLock { state -> @Sendable ([MouseAction], ContinuousClock.Instant?) async throws -> Void in
        state.mouseDeadlines.append(deadline)
        state.mouseBatches.append(actions)
        return state.mouseHandler
      }
      try await handler(actions, deadline)
    }

    func tap(x: Double, y: Double) async throws {
      try await tap(x: x, y: y, deadline: nil)
    }

    func tap(x: Double, y: Double, deadline: ContinuousClock.Instant?) async throws {
      let handler = state.withLock { state -> @Sendable (Double, Double, ContinuousClock.Instant?) async throws -> Void in
        state.tapDeadlines.append(deadline)
        return state.tapHandler
      }
      try await handler(x, y, deadline)
    }

    func dispatchKeys(_ actions: [KeyAction]) async throws {
      try await dispatchKeys(actions, deadline: nil)
    }

    func dispatchKeys(_ actions: [KeyAction], deadline: ContinuousClock.Instant?) async throws {
      let handler = state.withLock { state -> @Sendable ([KeyAction], ContinuousClock.Instant?) async throws -> Void in
        state.keyDeadlines.append(deadline)
        state.keyBatches.append(actions)
        return state.keyHandler
      }
      try await handler(actions, deadline)
    }

    func insertText(_ text: String) async throws {
      try await insertText(text, deadline: nil)
    }

    func insertText(_ text: String, deadline: ContinuousClock.Instant?) async throws {
      let handler = state.withLock { state -> @Sendable (String, ContinuousClock.Instant?) async throws -> Void in
        state.insertTextDeadlines.append(deadline)
        return state.insertTextHandler
      }
      try await handler(text, deadline)
    }

    func setInputFiles(_ expression: String, paths: [String]) async throws {
      try await setInputFiles(expression, paths: paths, deadline: nil)
    }

    func setInputFiles(_ expression: String, paths: [String], deadline: ContinuousClock.Instant?) async throws {
      let handler = state.withLock { state -> @Sendable (String, [String], ContinuousClock.Instant?) async throws -> Void in
        state.setInputFilesDeadlines.append(deadline)
        return state.setInputFilesHandler
      }
      try await handler(expression, paths, deadline)
    }

    func screenshot() async throws -> Data { Data() }
    func drainDiagnostics() async throws -> [Diagnostic] { [] }
    func close() async {}
  }

  private final class StubContextDriver: ContextDriver, @unchecked Sendable {
    private let pageDriver: any PageDriver
    init(pageDriver: any PageDriver) { self.pageDriver = pageDriver }
    func newPage() async throws -> any PageDriver { pageDriver }
    func addCookies(_ cookies: [Cookie]) async throws {}
    func close() async {}
  }

  private final class StubBrowserDriver: BrowserDriver, @unchecked Sendable {
    let engine: BrowserEngine = .chrome
    let capabilities = DriverCapabilities(
      touchEmulation: true, earlyErrorCapture: true, responseStatuses: true, parallelContexts: true)
    private let pageDriver: any PageDriver
    init(pageDriver: any PageDriver) { self.pageDriver = pageDriver }
    func newContext() async throws -> any ContextDriver { StubContextDriver(pageDriver: pageDriver) }
    func close() async {}
  }

  private static func makeMockPage(_ driver: any PageDriver) async throws -> Page {
    let browser = Browser(driver: StubBrowserDriver(pageDriver: driver))
    let context = try await browser.newContext()
    return try await context.newPage()
  }

  // MARK: - Monotonic Deadlines Across Resolution & Dispatch

  @Test
  func locatorActionsCarryOneMonotonicDeadlineThroughResolutionAndDispatch() async throws {
    let driver = RecordingDeadlinePageDriver()
    let page = try await Self.makeMockPage(driver)

    try await page.locator("#btn").click(timeout: .seconds(2))
    let clickEvalDeadline = try #require(driver.evaluateDeadlines.last ?? nil)
    let clickMouseDeadline = try #require(driver.mouseDeadlines.last ?? nil)
    #expect(clickEvalDeadline == clickMouseDeadline)

    let evalCountBeforeFill = driver.evaluateDeadlines.count
    try await page.locator("#field").fill("hello", timeout: .seconds(2))
    let fillEvalDeadlines = Array(driver.evaluateDeadlines.dropFirst(evalCountBeforeFill))
    #expect(fillEvalDeadlines.count == 3) // actionPoint, selectContents, verifyFocus
    let fillInsertDeadline = try #require(driver.insertTextDeadlines.last ?? nil)
    for recorded in fillEvalDeadlines {
      #expect(recorded == fillInsertDeadline)
    }

    let evalCountBeforeUpload = driver.evaluateDeadlines.count
    try await page.locator("#upload").setInputFiles(["/tmp/file.txt"], timeout: .seconds(2))
    let uploadEvalDeadline = try #require(driver.evaluateDeadlines.dropFirst(evalCountBeforeUpload).first ?? nil)
    let uploadDispatchDeadline = try #require(driver.setInputFilesDeadlines.last ?? nil)
    #expect(uploadEvalDeadline == uploadDispatchDeadline)

    let evalCountBeforeType = driver.evaluateDeadlines.count
    try await page.locator("#field").type("ab", timeout: .seconds(2))
    let typeEvalDeadlines = Array(driver.evaluateDeadlines.dropFirst(evalCountBeforeType))
    let typeKeyDeadlines = driver.keyDeadlines
    #expect(typeKeyDeadlines.count == 2)
    let firstTypeDeadline = try #require(typeEvalDeadlines.first ?? nil)
    for recorded in typeEvalDeadlines + typeKeyDeadlines {
      #expect(recorded == firstTypeDeadline)
    }
  }

  @Test
  func tightTimeoutRejectsExpiredDispatchWithoutGrantingFreshDriverBudget() async throws {
    let driver = RecordingDeadlinePageDriver(
      evaluateHandler: { expr, _ in
        if expr.contains("WT.actionPoint(") {
          try await Task.sleep(for: .milliseconds(70))
          return ["status": "ok", "x": 10, "y": 10]
        }
        return .null
      },
      mouseHandler: { _, deadline in
        // Simulate a slow mouse dispatch that finishes just after the locator deadline.
        if let deadline {
          let wait = max(.zero, deadline - .now) + .milliseconds(40)
          try await Task.sleep(for: wait)
        }
      })
    let page = try await Self.makeMockPage(driver)

    let start = ContinuousClock.now
    do {
      try await page.locator("#slow").click(timeout: .milliseconds(120))
      Issue.record("click succeeded after its monotonic deadline expired")
    } catch let error as WebTestError {
      let elapsed = ContinuousClock.now - start
      #expect(elapsed < .seconds(1))
      #expect(error.message.contains("timed out"))
    }
  }

  @Test
  func expiredResolutionSkipsInputDispatchEntirely() async throws {
    let driver = RecordingDeadlinePageDriver(
      evaluateHandler: { expr, _ in
        if expr.contains("WT.actionPoint(") {
          try await Task.sleep(for: .milliseconds(120))
          return ["status": "ok", "x": 10, "y": 10]
        }
        return .null
      })
    let page = try await Self.makeMockPage(driver)

    do {
      try await page.locator("#late").click(timeout: .milliseconds(80))
      Issue.record("click succeeded after actionPoint exceeded deadline")
    } catch let error as WebTestError {
      #expect(error.message.contains("timed out"))
    }
    #expect(driver.mouseDeadlines.isEmpty)
  }

  // MARK: - Page Keyboard/Mouse Stateless Dispatch & Error Propagation

  @Test
  func pageKeyboardAndMousePropagateDriverErrorsWithoutLocalStateLeak() async throws {
    let driver = RecordingDeadlinePageDriver()
    let page = try await Self.makeMockPage(driver)

    driver.setKeyHandler { _, _ in
      throw WebTestError("Chrome page retired after failed modifier unwind.")
    }
    do {
      try await page.keyboard.press("Control+a")
      Issue.record("keyboard.press swallowed driver retirement error")
    } catch let error as WebTestError {
      #expect(error.message.contains("retired"))
    }

    // Multi-character type stops immediately on first character failure and does not send later keys.
    let keyBatchCountBeforeType = driver.keyBatches.count
    do {
      try await page.keyboard.type("xyz")
      Issue.record("keyboard.type continued after driver error")
    } catch let error as WebTestError {
      #expect(error.message.contains("retired"))
    }
    #expect(driver.keyBatches.count == keyBatchCountBeforeType + 1)

    // Mouse.click sends move+down+up atomically in one dispatchMouse call and propagates errors.
    driver.setMouseHandler { _, _ in
      throw WebTestError("Chrome page retired after failed mouse unwind.")
    }
    do {
      try await page.mouse.click(x: 15, y: 25)
      Issue.record("mouse.click swallowed driver retirement error")
    } catch let error as WebTestError {
      #expect(error.message.contains("retired"))
    }
    let lastBatch = try #require(driver.mouseBatches.last)
    #expect(lastBatch.count == 3)
  }

  // MARK: - Effective :disabled, First-Legend Exception & Focus Verification

  @Test
  func disabledFieldsetFirstLegendExceptionAndFocusVerification() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <fieldset disabled>
          <legend>
            <input id="legend-input" type="text" value="init">
            <button id="legend-btn" onclick="this.textContent='clicked'">Legend Go</button>
          </legend>
          <legend>
            <input id="second-legend-input" type="text" value="blocked">
          </legend>
          <input id="body-input" type="text" value="locked">
          <button id="body-btn" onclick="this.textContent='wrong'">Body Go</button>
          <select id="body-select"><option value="a">A</option></select>
        </fieldset>
        <div aria-disabled="true">
          <button id="aria-btn">Aria Disabled</button>
        </div>
        <input id="prev" type="text" value="keep">
        <div id="plain">Not focusable</div>
        <input id="bouncing" type="text" value="stay" onfocus="document.getElementById('prev').focus()">
        """)

      // Descendants of a disabled fieldset (and a second legend, and aria-disabled) are disabled.
      try await expect(page.locator("#body-input")).toBeDisabled()
      try await expect(page.locator("#body-btn")).toBeDisabled()
      try await expect(page.locator("#body-select")).toBeDisabled()
      try await expect(page.locator("#second-legend-input")).toBeDisabled()
      try await expect(page.locator("#aria-btn")).toBeDisabled()

      // HTML first-legend exception: controls in the first direct <legend> remain enabled.
      try await expect(page.locator("#legend-input")).toBeEnabled()
      try await expect(page.locator("#legend-btn")).toBeEnabled()
      try await page.locator("#legend-input").fill("allowed")
      try await expect(page.locator("#legend-input")).toHaveValue("allowed")
      try await page.locator("#legend-btn").click()
      try await expect(page.locator("#legend-btn")).toHaveText("clicked")

      // Disabled fieldset controls reject focus, fill, and click.
      do {
        try await page.locator("#body-input").fill("nope", timeout: .milliseconds(250))
        Issue.record("fill succeeded on input inside disabled fieldset")
      } catch let error as WebTestError {
        #expect(error.message.contains("disabled"))
      }
      try await expect(page.locator("#body-input")).toHaveValue("locked")

      do {
        try await page.locator("#body-btn").click(timeout: .milliseconds(250))
        Issue.record("click succeeded on button inside disabled fieldset")
      } catch let error as WebTestError {
        #expect(error.message.contains("disabled"))
      }
      try await expect(page.locator("#body-btn")).toHaveText("Body Go")

      // Tagged focus envelopes.
      let disabledFocus = try await page.evaluate(
        InjectedScript.call("focus", page.locator("#body-input").stepsJSON))
      #expect(disabledFocus["ok"].bool == false)
      #expect(disabledFocus["reason"].string == "disabled")

      let plainFocus = try await page.evaluate(
        InjectedScript.call("focus", page.locator("#plain").stepsJSON))
      #expect(plainFocus["ok"].bool == false)
      #expect(plainFocus["reason"].string == "not-focusable")

      let rejectedFocus = try await page.evaluate(
        InjectedScript.call("focus", page.locator("#bouncing").stepsJSON))
      #expect(rejectedFocus["ok"].bool == false)
      #expect(rejectedFocus["reason"].string == "focus-rejected")

      // Non-focusable and focus-rejecting targets fail without typing into the previously focused control.
      try await page.locator("#prev").focus()
      try await expect(page.locator("#prev")).toBeFocused()

      do {
        try await page.locator("#plain").type("bad", timeout: .milliseconds(250))
        Issue.record("type succeeded on a non-focusable div")
      } catch let error as WebTestError {
        #expect(error.message.contains("not focusable"))
      }
      try await expect(page.locator("#prev")).toHaveValue("keep")

      do {
        try await page.locator("#bouncing").fill("bad", timeout: .milliseconds(250))
        Issue.record("fill succeeded when focus was redirected away")
      } catch let error as WebTestError {
        #expect(error.message.contains("did not receive focus"))
      }
      try await expect(page.locator("#prev")).toHaveValue("keep")
    }
  }

  // MARK: - Tagged Checked & Value State Envelopes

  @Test
  func unsupportedTargetsFailCheckedAndValueOperationsEvenWhenNegated() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <div id="plain">Plain div</div>
        <button id="btn">Plain button</button>
        <input id="cb" type="checkbox">
        <div id="sw" role="switch" aria-checked="false" tabindex="0"
             onclick="this.setAttribute('aria-checked', this.getAttribute('aria-checked') === 'true' ? 'false' : 'true')">
          Toggle
        </div>
        <input id="txt" type="text" value="">
        <textarea id="area">notes</textarea>
        <select id="sel"><option value="one" selected>One</option><option value="two">Two</option></select>
        """)

      let plain = page.locator("#plain")

      // Tagged envelopes from inspect().
      let inspectedPlain = try await plain.inspect()
      #expect(inspectedPlain["checked"]["kind"].string == "unsupported")
      #expect(inspectedPlain["value"]["kind"].string == "unsupported")

      // Plain <div> fails positive, false, empty, and negated checked/value assertions.
      do {
        try await expect(plain, timeout: .milliseconds(250)).toBeChecked(false)
        Issue.record("div satisfied toBeChecked(false)")
      } catch is WebTestError {}

      do {
        try await expect(plain, timeout: .milliseconds(250)).not.toBeChecked()
        Issue.record("div satisfied not.toBeChecked()")
      } catch is WebTestError {}

      do {
        try await expect(plain, timeout: .milliseconds(250)).toHaveValue("")
        Issue.record("div satisfied toHaveValue(\"\")")
      } catch is WebTestError {}

      do {
        try await expect(plain, timeout: .milliseconds(250)).not.toHaveValue("x")
        Issue.record("div satisfied not.toHaveValue(\"x\")")
      } catch is WebTestError {}

      do {
        try await plain.uncheck(timeout: .milliseconds(250))
        Issue.record("div satisfied uncheck()")
      } catch let error as WebTestError {
        #expect(error.message.contains("does not support checked state"))
      }

      do {
        _ = try await plain.inputValue(timeout: .milliseconds(250))
        Issue.record("div satisfied inputValue()")
      } catch let error as WebTestError {
        #expect(error.message.contains("does not support input value"))
      }

      // <button> also is not a value-bearing form control for toHaveValue.
      do {
        try await expect(page.locator("#btn"), timeout: .milliseconds(250)).toHaveValue("")
        Issue.record("button satisfied toHaveValue(\"\")")
      } catch is WebTestError {}

      // Native checkable/value controls and ARIA checked roles continue to pass.
      try await expect(page.locator("#cb")).toBeChecked(false)
      try await page.locator("#cb").check()
      try await expect(page.locator("#cb")).toBeChecked()
      try await page.locator("#cb").uncheck()
      try await expect(page.locator("#cb")).toBeChecked(false)

      try await expect(page.locator("#sw")).toBeChecked(false)
      try await page.locator("#sw").check()
      try await expect(page.locator("#sw")).toBeChecked()

      try await expect(page.locator("#txt")).toHaveValue("")
      let txtValue = try await page.locator("#txt").inputValue()
      #expect(txtValue == "")
      try await expect(page.locator("#area")).toHaveValue("notes")
      try await expect(page.locator("#sel")).toHaveValue("one")
    }
  }

  // MARK: - HTML-ARIA Input Roles, Datalist & Inert / Modal Exclusion

  @Test
  func htmlAriaInputRoleMappingAndInertModalExclusion() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <main>
          <input id="t-text" type="text">
          <input id="t-tel" type="tel">
          <input id="t-url" type="url">
          <input id="t-email" type="email">
          <input id="t-broken-list" type="text" list="does-not-exist">
          <input id="t-datalist" type="text" list="cities">
          <input id="t-search" type="search">
          <input id="t-search-list" type="search" list="cities">
          <datalist id="cities"><option value="Pune"></datalist>
          <input id="t-number" type="number">
          <input id="t-range" type="range">
          <label for="t-password">Secret</label>
          <input id="t-password" type="password">
          <input id="t-file" type="file">
          <input id="t-color" type="color">
          <input id="t-date" type="date">
          <input id="t-datetime" type="datetime-local">
          <input id="t-month" type="month">
          <input id="t-time" type="time">
          <input id="t-week" type="week">
          <input id="t-hidden" type="hidden">
          <button id="bg-save">Save</button>
          <label for="bg-field">Bg Field</label>
          <input id="bg-field" type="text">
        </main>
        <div inert>
          <button id="inert-save">Save</button>
          <label for="inert-field">Bg Field</label>
          <input id="inert-field" type="text">
        </div>
        <dialog id="modal">
          <button id="modal-save">Save</button>
          <label for="modal-field">Bg Field</label>
          <input id="modal-field" type="text">
        </dialog>
        """)

      // Only text/tel/url/email (without a valid datalist) + bg-field are textboxes (6 total).
      try await expect(page.getByRole(.textbox)).toHaveCount(6)
      try await expect(page.getByRole(.combobox)).toHaveCount(2)
      try await expect(page.getByRole(.searchbox)).toHaveCount(1)
      try await expect(page.getByRole(.spinbutton)).toHaveCount(1)
      try await expect(page.getByRole(.slider)).toHaveCount(1)

      // Special inputs have no ARIA textbox role, while password remains findable by label.
      for id in ["t-password", "t-file", "t-color", "t-date", "t-datetime", "t-month", "t-time", "t-week", "t-hidden"] {
        let inspected = try await page.locator("#\(id)").inspect(["role": true])
        #expect(inspected["role"].isNull, "Expected null ARIA role for #\(id), got \(inspected["role"])")
      }
      try await expect(page.getByLabel("Secret")).toHaveAttribute("id", "t-password")

      // Explicit [inert] subtree is excluded from getByRole and getByLabel.
      try await expect(page.getByRole(.button, name: "Save")).toHaveCount(1)
      try await expect(page.getByRole(.button, name: "Save")).toHaveAttribute("id", "bg-save")
      try await expect(page.getByLabel("Bg Field")).toHaveCount(1)
      try await expect(page.getByLabel("Bg Field")).toHaveAttribute("id", "bg-field")

      // Active top-layer modal <dialog> renders background controls inert for role and label queries.
      _ = try await page.evaluate("document.getElementById('modal').showModal()")
      try await expect(page.getByRole(.dialog)).toHaveCount(1)
      try await expect(page.getByRole(.button, name: "Save")).toHaveCount(1)
      try await expect(page.getByRole(.button, name: "Save")).toHaveAttribute("id", "modal-save")
      try await expect(page.getByRole(.textbox)).toHaveCount(1)
      try await expect(page.getByRole(.textbox)).toHaveAttribute("id", "modal-field")
      try await expect(page.getByLabel("Bg Field")).toHaveCount(1)
      try await expect(page.getByLabel("Bg Field")).toHaveAttribute("id", "modal-field")

      _ = try await page.evaluate("document.getElementById('modal').close()")
      try await expect(page.getByRole(.button, name: "Save")).toHaveAttribute("id", "bg-save")
    }
  }

  // MARK: - Fieldset Legend & Table Caption Accessible Names

  @Test
  func accessibleNameResolvesDirectFieldsetLegendAndClippedTableCaption() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <style>
          .sr-only {
            position: absolute; width: 1px; height: 1px; margin: -1px; padding: 0;
            overflow: hidden; clip: rect(0, 0, 0, 0); white-space: nowrap; border: 0;
          }
        </style>
        <fieldset id="fs-basic">
          <legend>Disputorium</legend>
          <legend>Ignored second legend</legend>
          <input type="text">
        </fieldset>
        <fieldset id="fs-outer" title="Outer fallback">
          <fieldset id="fs-inner">
            <legend>Inner Group</legend>
          </fieldset>
        </fieldset>
        <fieldset id="fs-wrapped">
          <div><legend>Wrapped legend</legend></div>
        </fieldset>
        <fieldset id="fs-aria" aria-label="ARIA Label Wins">
          <legend>Legend Loses</legend>
        </fieldset>
        <table id="tbl-clipped">
          <caption class="sr-only">Gold dataset</caption>
          <tbody><tr><td>
            <table id="tbl-nested">
              <caption>Nested table</caption>
              <tbody><tr><td>Cell</td></tr></tbody>
            </table>
          </td></tr></tbody>
        </table>
        <table id="tbl-outer-fallback" title="Outer table title">
          <tbody><tr><td>
            <table id="tbl-inner-only">
              <caption>Inner Caption Only</caption>
              <tbody><tr><td>X</td></tr></tbody>
            </table>
          </td></tr></tbody>
        </table>
        """)

      try await expect(page.getByRole(.group, name: "Disputorium", exact: true)).toHaveAttribute("id", "fs-basic")
      try await expect(page.locator("#fs-basic")).toHaveAccessibleName("Disputorium")
      try await expect(page.locator("#fs-outer")).toHaveAccessibleName("Outer fallback")
      try await expect(page.getByRole(.group, name: "Inner Group", exact: true)).toHaveAttribute("id", "fs-inner")
      try await expect(page.locator("#fs-wrapped")).toHaveAccessibleName("")
      try await expect(page.locator("#fs-aria")).toHaveAccessibleName("ARIA Label Wins")

      try await expect(page.getByRole(.table, name: "Gold dataset", exact: true)).toHaveAttribute("id", "tbl-clipped")
      try await expect(page.locator("#tbl-clipped")).toHaveAccessibleName("Gold dataset")
      try await expect(page.locator("#tbl-outer-fallback")).toHaveAccessibleName("Outer table title")
    }
  }

  // MARK: - Nested Scrollport Clipping in toBeInViewport

  @Test
  func toBeInViewportExcludesElementsClippedByNestedScrollport() async throws {
    try await withPage(.chrome, Self.chromeConfiguration, viewport: Viewport(width: 800, height: 600)) { page in
      try await page.setContent(
        """
        <div id="scroller" style="height: 120px; width: 240px; overflow: auto; border: 1px solid #888;">
          <div id="top-item" style="height: 40px;">Top item</div>
          <div style="height: 260px;">Spacer</div>
          <div id="below-item" style="height: 40px;">Clipped item</div>
        </div>
        """)

      // Confirm #below-item sits geometrically inside the 600px browser window, yet outside #scroller's visible box.
      let rawBox = try await page.locator("#below-item").boundingBox()
      let box = try #require(rawBox)
      #expect(box.minY >= 0 && box.maxY < 600)

      try await expect(page.locator("#top-item")).toBeInViewport()
      try await expect(page.locator("#below-item")).not.toBeInViewport()
      do {
        try await expect(page.locator("#below-item"), timeout: .milliseconds(250)).toBeInViewport()
        Issue.record("element clipped outside nested scrollport passed toBeInViewport()")
      } catch is WebTestError {}

      // Scrolling the nested scrollport brings #below-item into view and clips #top-item out.
      _ = try await page.evaluate("document.getElementById('scroller').scrollTop = 260")
      try await expect(page.locator("#below-item")).toBeInViewport()
      try await expect(page.locator("#top-item")).not.toBeInViewport()
    }
  }

  // MARK: - Non-Empty Client Rects, Select Fillability & Single Topmost Modal

  @Test
  func actionPointSkipsZeroSizedLeadingClientRectOnWrappedInlineElement() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <div style="width: 240px; font: 16px/1.4 sans-serif;">
          <span>Intro</span><a id="wrapped" href="#hit" onclick="this.dataset.hit='yes'; return false;"><br>Clickable wrapped link</a>
        </div>
        """)

      let firstRectWidth = try await page.evaluate(
        "document.getElementById('wrapped').getClientRects()[0].width", as: Double.self)
      #expect(firstRectWidth == 0)

      try await page.locator("#wrapped").click()
      try await expect(page.locator("#wrapped")).toHaveAttribute("data-hit", "yes")
    }
  }

  @Test
  func fillRejectsSelectWithSelectOptionGuidanceAndSelectIsNotEditable() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <select id="fruit">
          <option value="apple" selected>Apple</option>
          <option value="pear">Pear</option>
        </select>
        """)

      let select = page.locator("#fruit")
      let inspected = try await select.inspect()
      #expect(inspected["editable"].bool == false)

      let selectContents = try await page.evaluate(
        InjectedScript.call("selectContents", select.stepsJSON))
      #expect(selectContents["status"].string == "notFillable")
      #expect(selectContents["detail"].string?.contains("selectOption") == true)

      let start = ContinuousClock.now
      do {
        try await select.fill("pear", timeout: .seconds(2))
        Issue.record("fill succeeded on a <select> element")
      } catch let error as WebTestError {
        let elapsed = ContinuousClock.now - start
        #expect(elapsed < .seconds(1), "notFillable should fail immediately without waiting out timeout: \(elapsed)")
        #expect(error.message.contains("selectOption"))
        #expect(error.message.contains("cannot be filled"))
      }
      try await expect(select).toHaveValue("apple")
    }
  }

  @Test
  func siblingModalDialogsTreatOnlyTopmostModalAsActive() async throws {
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <main>
          <button id="bg-btn">Action</button>
        </main>
        <dialog id="modal-first">
          <button id="first-btn" onclick="this.textContent='First Clicked'">Action</button>
        </dialog>
        <dialog id="modal-second">
          <button id="second-btn" onclick="this.textContent='Second Clicked'">Action</button>
        </dialog>
        """)

      // Open modal-first, then sibling modal-second: only modal-second is active.
      _ = try await page.evaluate("document.getElementById('modal-first').showModal()")
      _ = try await page.evaluate("document.getElementById('modal-second').showModal()")

      try await expect(page.getByRole(.dialog)).toHaveCount(1)
      try await expect(page.getByRole(.dialog)).toHaveAttribute("id", "modal-second")
      try await expect(page.getByRole(.button, name: "Action")).toHaveCount(1)
      try await expect(page.getByRole(.button, name: "Action")).toHaveAttribute("id", "second-btn")

      do {
        try await page.locator("#first-btn").click(timeout: .milliseconds(250))
        Issue.record("click succeeded on button inside background sibling modal")
      } catch let error as WebTestError {
        #expect(error.message.contains("inert"))
      }

      // Closing modal-second restores modal-first as active.
      _ = try await page.evaluate("document.getElementById('modal-second').close()")
      try await expect(page.getByRole(.dialog)).toHaveCount(1)
      try await expect(page.getByRole(.dialog)).toHaveAttribute("id", "modal-first")
      try await expect(page.getByRole(.button, name: "Action")).toHaveAttribute("id", "first-btn")

      // Reverse DOM order: open modal-second first, then modal-first on top.
      _ = try await page.evaluate("document.getElementById('modal-first').close()")
      _ = try await page.evaluate("document.getElementById('modal-second').showModal()")
      _ = try await page.evaluate("document.getElementById('modal-first').showModal()")

      try await expect(page.getByRole(.dialog)).toHaveCount(1)
      try await expect(page.getByRole(.dialog)).toHaveAttribute("id", "modal-first")
      try await expect(page.getByRole(.button, name: "Action")).toHaveCount(1)
      try await expect(page.getByRole(.button, name: "Action")).toHaveAttribute("id", "first-btn")
    }
  }

  // MARK: - Atomic Locator.evaluate Uniqueness & Pre-Invocation Retry

  @Test
  func locatorEvaluateResolvesEnforcesUniquenessAndInvokesAtomically() async throws {
    // 1. Mock driver: single evaluation per attempt, retries only pre-invocation resolution failures.
    let attempts = Locked(0)
    let driver = RecordingDeadlinePageDriver(
      evaluateHandler: { _, _ in
        let n = attempts.withLock { count -> Int in
          count += 1
          return count
        }
        switch n {
        case 1:
          return ["status": "notAttached", "detail": "no element matches"]
        case 2:
          return ["status": "notUnique", "detail": "it matches 2 elements: <div>, <div>"]
        default:
          return ["status": "ok", "value": "resolved-once"]
        }
      })
    let mockPage = try await Self.makeMockPage(driver)
    let mockValue = try await mockPage.locator(".item").evaluate("el => el.textContent", timeout: .seconds(2))
    #expect(mockValue.string == "resolved-once")
    #expect(attempts.current == 3)
    #expect(driver.evaluateDeadlines.count == 3)

    // User error propagates immediately on first invocation without retry.
    let errorAttempts = Locked(0)
    let throwingDriver = RecordingDeadlinePageDriver(
      evaluateHandler: { _, _ in
        errorAttempts.withLock { $0 += 1 }
        return ["status": "userError", "message": "ReferenceError: nope"]
      })
    let throwingPage = try await Self.makeMockPage(throwingDriver)
    do {
      _ = try await throwingPage.locator(".item").evaluate("el => nope()", timeout: .seconds(2))
      Issue.record("Expected Locator.evaluate user error to throw JavaScriptError")
    } catch let error as JavaScriptError {
      #expect(error.message.contains("nope"))
    }
    #expect(errorAttempts.current == 1)

    // 2. Real Chrome headless: ambiguous/vanished locators never invoke the user function,
    //    and a throwing user function runs once without retry.
    try await withPage(.chrome, Self.chromeConfiguration) { page in
      try await page.setContent(
        """
        <div class="dup">one</div>
        <div class="dup">two</div>
        <div id="only">solo</div>
        <script>window.__evalCalls = 0;</script>
        """)

      do {
        _ = try await page.locator(".dup").evaluate("el => { window.__evalCalls++; return el.textContent; }", timeout: .milliseconds(250))
        Issue.record("Expected ambiguous locator.evaluate to fail strict mode")
      } catch let error as WebTestError {
        #expect(error.message.contains("strict mode"))
        #expect(error.message.contains("2 elements"))
      }
      let callsAfterAmbiguous = try await page.evaluate("window.__evalCalls", as: Int.self)
      #expect(callsAfterAmbiguous == 0)

      do {
        _ = try await page.locator(".missing").evaluate("el => { window.__evalCalls++; return el.textContent; }", timeout: .milliseconds(200))
        Issue.record("Expected missing locator.evaluate to time out")
      } catch let error as WebTestError {
        #expect(error.message.contains("no element matches"))
      }
      let callsAfterMissing = try await page.evaluate("window.__evalCalls", as: Int.self)
      #expect(callsAfterMissing == 0)

      do {
        _ = try await page.locator("#only").evaluate("el => { window.__evalCalls++; throw new Error('boom-once'); }", timeout: .seconds(2))
        Issue.record("Expected throwing function in locator.evaluate to throw JavaScriptError")
      } catch let error as JavaScriptError {
        #expect(error.message.contains("boom-once"))
      }
      let callsAfterUserError = try await page.evaluate("window.__evalCalls", as: Int.self)
      #expect(callsAfterUserError == 1)

      let text = try await page.locator("#only").evaluate("el => el.textContent", timeout: .seconds(2))
      #expect(text.string == "solo")
    }
  }
}
