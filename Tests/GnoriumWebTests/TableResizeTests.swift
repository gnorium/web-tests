import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A table's column is resized by its heading's handle: a drag widens it, a
/// double-click fits it to its values (TableView). A column that fits its
/// heading (`fitsHeader`, the records lists' RecordStatus) can still be dragged
/// wider, and a double-click fits it back to its heading alone. With a mouse,
/// at desktop width.
@Suite("Table resize", .serialized)
struct TableResizeTests {
  struct Width: Decodable {
    let width: Double
  }

  /// The column heading's rendered width.
  static func width(_ page: Page, _ column: String) async throws -> Double {
    try await page.evaluate(
      "({ width: document.querySelector(\"main .table-table th[data-table-column-id='\(column)']\").getBoundingClientRect().width })",
      as: Width.self
    ).width
  }

  /// Drags `column`'s handle `by` pixels along the line, in steps.
  static func drag(_ page: Page, _ column: String, by distance: Double) async throws {
    let selector = "main .table-table th[data-table-column-id='\(column)'] .table-resizer"
    _ = try await page.evaluate(
      "(() => { document.querySelector(\"\(selector)\")?.scrollIntoView({ block: 'nearest', inline: 'nearest' }); return true; })()",
      as: Bool.self
    )
    let handle = page.locator(selector)
    guard let box = try await handle.boundingBox() else {
      Issue.record("\(column): its resize handle is not shown")
      return
    }
    let x = box.x + box.width / 2
    let y = box.y + box.height / 2
    try await page.mouse.down(x: x, y: y)
    for step in 1...4 {
      try await page.mouse.move(x: x + distance * Double(step) / 4, y: y)
    }
    try await page.mouse.up(x: x + distance, y: y)
  }

  static func fit(_ page: Page, _ column: String) async throws {
    try await page.locator("main .table-table th[data-table-column-id='\(column)'] .table-resizer").dblclick()
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func recordTitlesStartReadableAndKeepExplicitResizing(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      for path in ["/biblio-records", "/lexico-records"] {
        try await page.openHydrated(path)
        try await page.expectNoErrors()
        let initial = try await Self.width(page, "title")
        if layout == .desktop {
          #expect(initial >= 300, "\(path): default desktop Title is \(initial), expected readable 320px descriptor")
        } else {
          #expect(initial >= 140, "\(path): phone priority Title must remain readable (\(initial))")
        }
        _ = try await page.evaluate("(() => { document.querySelector('main th[data-table-column-id=\"title\"] .table-resizer').scrollIntoView({ block: 'center', inline: 'center' }); return true; })()", as: Bool.self)
        try await Self.drag(page, "title", by: 120)
        let resized = try await Self.width(page, "title")
        #expect(resized > initial + 100, "\(path): Title must respond to an actual handle drag")
        try await expect(page.locator("main .table-table")).toHaveAttribute("data-manually-resized", "true")
        // A viewport change must keep the explicitly pinned colgroup geometry.
        let pinned = try await page.evaluate("document.querySelector('main col[data-table-column-id=\"title\"]').getAttribute('width')", as: String.self)
        let alternate = layout == .desktop ? Layout.phone : Layout.desktop
        try await page.setViewport(alternate.viewport(for: engine))
        let retained = try await page.evaluate("document.querySelector('main col[data-table-column-id=\"title\"]').getAttribute('width')", as: String.self)
        #expect(retained == pinned, "\(path): viewport change must retain the explicitly resized colgroup width")
        try await expect(page.locator("main .table-table")).toHaveAttribute("data-manually-resized", "true")
        try await page.setViewport(layout.viewport(for: engine))
        try await page.openHydrated(path)
        let restored = try await Self.width(page, "title")
        #expect(abs(restored - initial) < 3, "\(path): reload should restore its readable default")
      }
    }
  }

  @Test(arguments: gnorium.engines)
  func aColumnIsDraggedWiderAndFitsOnADoubleClick(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine)) { page in
      for (path, column) in [("/lexico-records", "language"), ("/biblio-records", "type"), ("/mission-control/overtures/bibliographic", nil)] {
        try await page.openHydrated(path)
        try await page.expectNoErrors()
        let id: String
        if let column {
          id = column
        } else {
          // The first column with a handle shown.
          id = try await page.evaluate(
            """
            [...document.querySelectorAll('main .table-table th[data-table-column-id]')]
              .find((th) => { const r = th.querySelector('.table-resizer'); return r && r.getBoundingClientRect().width > 0 })
              .getAttribute('data-table-column-id')
            """, as: String.self)
        }
        let before = try await Self.width(page, id)
        // Full UUID columns (like overtures `id`, ~346px) need a drag past their
        // content width so double-click fit demonstrably shrinks back to content.
        let delta: Double = id == "id" ? 300 : 120
        try await Self.drag(page, id, by: delta)
        let dragged = try await Self.width(page, id)
        #expect(dragged > before + delta - 20, "\(path) \(id): dragged \(delta) wider, \(before) became \(dragged)")
        try await Self.fit(page, id)
        let fitted = try await Self.width(page, id)
        #expect(fitted < dragged - 20, "\(path) \(id): a double-click left it \(fitted) (dragged to \(dragged))")
      }
    }
  }

  /// The records' Process column fits its heading. As the table's last column,
  /// its resize handle is transparent at rest (no trailing divider) yet still
  /// interactive so the last column can be dragged wider.
  @Test(arguments: gnorium.engines)
  func theLastColumnFitsItsHeadingAndCanResize(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine)) { page in
      for path in ["/biblio-records", "/lexico-records"] {
        try await page.openHydrated(path)
        try await page.expectNoErrors()
        let column = page.locator("main th[data-table-column-id='status']")
        try await expect(column).toHaveAttribute("data-fits-header", "true")
        let restColor = try await page.evaluate(
          "getComputedStyle(document.querySelector(\"main th[data-table-column-id='status'] .table-resizer\")).backgroundColor",
          as: String.self
        )
        #expect(restColor == "rgba(0, 0, 0, 0)" || restColor == "transparent", "\(path): expected transparent trailing handle, got \(restColor)")
        let width = try await Self.width(page, "status")
        let heading = try await page.evaluate(
          """
          (() => {
            const th = document.querySelector("main th[data-table-column-id='status']")
            const style = getComputedStyle(th)
            return { width: th.querySelector('.table-header-label, .table-sort-button').scrollWidth
              + parseFloat(style.paddingLeft) + parseFloat(style.paddingRight) }
          })()
          """, as: Width.self
        ).width
        #expect(abs(width - heading) < 4, "\(path): Process is \(width) wide, its heading \(heading)")
        try await Self.drag(page, "status", by: 80)
        let expanded = try await Self.width(page, "status")
        #expect(expanded > width + 60, "\(path): last column dragged 80 wider, \(width) became \(expanded)")
      }
    }
  }
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func dashboardTablesResizeAfterLiveUpdates(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/mission-control")
      // Count the live frames before the client starts, using the actual
      // public dashboard HTML on the same origin. A live region is morphed in
      // place (LiveRegionHydration), so its table node is kept, not replaced:
      // what the test needs is that a frame for each region has been written
      // in, and that the table still takes a drag afterward.
      let original = try await page.evaluate("fetch('/mission-control').then(response => response.text())", as: String.self)
      let observer = """
        <script>
        (() => {
          const Native = window.EventSource;
          window.__liveRegionFrames = new Set();
          window.EventSource = class extends Native {
            constructor(url, options) {
              super(url, options);
              this.addEventListener('chunk', event => {
                try { window.__liveRegionFrames.add(JSON.parse(event.data).region) } catch (error) {}
              });
            }
          };
        })();
        </script>
        """
      let name = "dashboard-live-resize-\(UUID().uuidString).html"
      let file = WebTestServer.publicDirectory.appendingPathComponent(name)
      // Strip the SSR digests on the fixture copy so the live stream actually
      // delivers fresh frames for both tables instead of skipping unchanged regions.
      let withoutDigests = original.replacingOccurrences(
        of: #" data-live-digest="[0-9a-f]+""#, with: "", options: .regularExpression)
      try withoutDigests.replacingOccurrences(of: "<head>", with: "<head>" + observer).write(to: file, atomically: true, encoding: .utf8)
      defer { try? FileManager.default.removeItem(at: file) }
      try await page.openHydrated("/\(name)")
      let liveTablesReady = try await page.evaluate("""
        new Promise(resolve => {
          const deadline = Date.now() + 15000;
          const check = () => {
            const frames = window.__liveRegionFrames;
            if (frames.has('workers-summary') && frames.has('recent-activity')) setTimeout(() => resolve(true), 500);
            else if (Date.now() >= deadline) resolve(false);
            else setTimeout(check, 50);
          };
          check();
        })
        """, as: Bool.self)
      #expect(liveTablesReady, "The live frames for both tables were written in")
      for selector in [".mission-control-workers-table", ".mission-control-dashboard-recent-activity-table"] {
        let headerSelector = "\(selector) th[data-table-column-id]:first-child"
        let before = try await page.evaluate("document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
        let handle = page.locator("\(headerSelector) .table-resizer")
        _ = try await page.evaluate("document.querySelector(\"\(headerSelector) .table-resizer\").scrollIntoView({block: 'center', inline: 'center'})")
        guard let box = try await handle.boundingBox() else { Issue.record("No resize handle for \(selector)"); continue }
        let x = box.x + box.width / 2, y = box.y + box.height / 2
        try await page.mouse.down(x: x, y: y)
        for step in 1...4 { try await page.mouse.move(x: x + 80 * Double(step) / 4, y: y) }
        try await page.mouse.up(x: x + 80, y: y)
        let after = try await page.evaluate("document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
        #expect(after > before + 60, "\(selector) drag must change its column width: \(before) -> \(after)")
        try await handle.dblclick()
      }
      // Each process links its prompt page and its vignettes: arbitration,
      // calibration, explication and translation, on both sides.
      try await expect(page.locator("main a[href*='/mission-control/prompts/']")).toHaveCount(8)
      try await page.expectNoErrors()
      try await page.expectNoHorizontalOverflow()
    }
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func sharedPoolAdminFieldsFillWidthAndActionsShareRow(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    guard let path = ProcessInfo.processInfo.environment["GNORIUM_WORKERS_FIXTURE_PATH"],
      FileManager.default.fileExists(atPath: path) else {
      try Test.cancel("Export the actual shared worker admin view first.")
    }
    let name = "workers-layout-\(UUID().uuidString).html"
    let file = WebTestServer.publicDirectory.appendingPathComponent(name)
    try Data(contentsOf: URL(fileURLWithPath: path)).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/\(name)")
      try await expect(page.locator("h1")).toHaveText("Workers")
      try await expect(page.locator("#worker-count")).toHaveAttribute("value", "4")
      let geometry = try await page.evaluate("""
        (() => {
          const content = document.querySelector('.workers-content');
          const count = document.querySelector('#worker-count');
          const buttons = [...content.querySelectorAll('.mission-control-worker-control-actions button')];
          const box = content.getBoundingClientRect();
          const input = count.getBoundingClientRect();
          const rects = buttons.map(button => button.getBoundingClientRect());
          const fields = [...content.querySelectorAll('.datum-view')];
          return Math.abs(input.width - box.width) < 4
            && fields.every(field => Math.abs(field.getBoundingClientRect().width - box.width) < 4)
            && rects.length === 2 && Math.abs(rects[0].top - rects[1].top) < 4
            && buttons[0].form?.getAttribute('action') === '/mission-control/workers/count'
            && buttons[1].form?.getAttribute('action') === '/mission-control/workers'
            && buttons[0].textContent.trim() === 'Save Worker Count'
            && buttons[1].textContent.trim() === 'Start';
        })()
        """, as: Bool.self)
      #expect(geometry, "Global fields fill available width and Save/Start share one row at supported widths")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func sharedComputoriumPoolIsPublicFromBothDashboardKinds(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      for kind in ["bibliographic", "lexicographic"] {
        try await page.openHydrated("/mission-control/\(kind)")
        // One row per worker of the shared pool, each to its own page.
        let link = page.locator(".mission-control-workers-table a[href='/mission-control/workers/1']")
        try await expect(link).toHaveCount(1)
        try await expect(link).toHaveText("Worker 1")
        try await expect(page.locator(".mission-control-workers-table th[data-table-column-id='process']")).toHaveCount(0)
        #expect(try await page.evaluate("""
          (() => {
            const sc = document.querySelector('.mission-control-workers-table .table-scroll');
            const wrap = document.querySelector('.mission-control-workers-table .table-inner-wrapper');
            if (!sc || !wrap) return false;
            const cs = getComputedStyle(sc), ws = getComputedStyle(wrap);
            return cs.overflowY === 'hidden' && cs.flexShrink === '0' && ws.flexShrink === '0' && sc.scrollHeight <= sc.clientHeight + 1;
          })()
          """, as: Bool.self), "TableView scroll wrapper never creates a spurious vertical scrollbar")
        if layout == .phone { try await link.tap() }
        else { try await link.click() }
        try await expect(page.locator("h1")).toHaveText("Worker 1")
        try await expect(page.locator(".mission-control-worker-data .datum-view")).toHaveCount(3)
        try await expect(page.locator("main input[name='count'], main input[name='enabled']")).toHaveCount(0)
        let breadcrumb = try await page.evaluate("document.querySelector('.breadcrumb-list')?.textContent || ''", as: String.self)
        #expect(breadcrumb.contains("Workers"))
        #expect(!breadcrumb.contains("Bibliographic") && !breadcrumb.contains("Lexicographic") && !breadcrumb.contains("Explication"))
        try await page.expectNoHorizontalOverflow()
      }
      try await page.expectNoErrors()
      try await page.expectNoHorizontalOverflow()
    }
  }

  /// Audit #21 #16: column resizer grips expose vertical separator ARIA
  /// semantics, draw a visible `:focus-visible` ring, resize via Arrow/Shift
  /// keys in both LTR and RTL directions while synchronizing `aria-valuenow` /
  /// `aria-valuemin`, and auto-fit on Enter, Space, and Home.
  @Test(arguments: [BrowserEngine.chrome])
  func resizerSeparatorsSupportKeyboardResizeShiftRTLAndAutoFit(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine)) { page in
      try await page.openHydrated("/biblio-records")
      try await page.expectNoErrors()

      let selector = "main .table-table th[data-table-column-id='type'] .table-resizer"
      let resizer = page.locator(selector)
      try await expect(resizer).toHaveAttribute("role", "separator")
      try await expect(resizer).toHaveAttribute("aria-orientation", "vertical")
      try await expect(resizer).toHaveAttribute("tabindex", "0")
      try await expect(resizer).toHaveAttribute("aria-label", "Resize Type column")
      try await expect(resizer).toHaveAttribute("aria-valuemin", "50")

      // Focus via keyboard so `:focus-visible` applies and draws a visible outline.
      _ = try await resizer.evaluate("(e) => { e.scrollIntoView({ block: 'center', inline: 'center' }); e.focus(); }")
      try await page.keyboard.press("Tab")
      try await page.keyboard.press("Shift+Tab")
      let focusInfo = try await resizer.evaluate(
        "(e) => ({ active: document.activeElement === e, visible: e.matches(':focus-visible'), outline: getComputedStyle(e).outlineStyle })"
      )
      #expect(focusInfo.object?["active"]?.bool == true, "Shift+Tab must return keyboard focus to the resizer separator")
      #expect(focusInfo.object?["visible"]?.bool == true, "Focused resizer must match :focus-visible")
      #expect(focusInfo.object?["outline"]?.string != "none", "Focused resizer must render a visible focus indicator")

      // LTR: ArrowRight widens by 16px, Shift+ArrowRight widens by 48px, ArrowLeft narrows by 16px.
      let initial = try await Self.width(page, "type")
      try await page.keyboard.press("ArrowRight")
      let afterRight = try await Self.width(page, "type")
      let nowAfterRight = Int(try await resizer.evaluate("(e) => e.getAttribute('aria-valuenow')").string ?? "") ?? 0
      #expect(afterRight >= initial + 10, "ArrowRight must widen column: \(initial) -> \(afterRight)")
      #expect(abs(Double(nowAfterRight) - afterRight) <= 4, "aria-valuenow (\(nowAfterRight)) must track rendered width (\(afterRight))")
      try await expect(page.locator("main .table-table")).toHaveAttribute("data-manually-resized", "true")

      try await page.keyboard.press("Shift+ArrowRight")
      let afterShiftRight = try await Self.width(page, "type")
      let nowAfterShiftRight = Int(try await resizer.evaluate("(e) => e.getAttribute('aria-valuenow')").string ?? "") ?? 0
      #expect(afterShiftRight >= afterRight + 40, "Shift+ArrowRight must widen column by ~48px: \(afterRight) -> \(afterShiftRight)")
      #expect(abs(Double(nowAfterShiftRight) - afterShiftRight) <= 4, "aria-valuenow must update on Shift+ArrowRight")

      try await page.keyboard.press("ArrowLeft")
      let afterLeft = try await Self.width(page, "type")
      #expect(afterLeft <= afterShiftRight - 10, "ArrowLeft must narrow column: \(afterShiftRight) -> \(afterLeft)")

      // Widen past content and confirm Enter, Space, and Home each invoke auto-fit.
      for _ in 0..<3 { try await page.keyboard.press("Shift+ArrowRight") }
      let wideForEnter = try await Self.width(page, "type")
      try await page.keyboard.press("Enter")
      let fitEnter = try await Self.width(page, "type")
      #expect(fitEnter < wideForEnter - 40, "Enter on separator must auto-fit column: \(wideForEnter) -> \(fitEnter)")

      for _ in 0..<3 { try await page.keyboard.press("Shift+ArrowRight") }
      let wideForSpace = try await Self.width(page, "type")
      try await page.keyboard.press("Space")
      let fitSpace = try await Self.width(page, "type")
      #expect(fitSpace < wideForSpace - 40, "Space on separator must auto-fit column: \(wideForSpace) -> \(fitSpace)")

      for _ in 0..<3 { try await page.keyboard.press("Shift+ArrowRight") }
      let wideForHome = try await Self.width(page, "type")
      try await page.keyboard.press("Home")
      let fitHome = try await Self.width(page, "type")
      #expect(fitHome < wideForHome - 40, "Home on separator must auto-fit column: \(wideForHome) -> \(fitHome)")

      // RTL: ArrowLeft widens and ArrowRight narrows.
      _ = try await page.evaluate("(() => { document.querySelector('main .table-view').setAttribute('dir', 'rtl'); return true; })()", as: Bool.self)
      let rtlBase = try await Self.width(page, "type")
      try await page.keyboard.press("ArrowLeft")
      let rtlAfterLeft = try await Self.width(page, "type")
      #expect(rtlAfterLeft >= rtlBase + 10, "In RTL, ArrowLeft must widen column: \(rtlBase) -> \(rtlAfterLeft)")
      try await page.keyboard.press("Shift+ArrowLeft")
      let rtlAfterShiftLeft = try await Self.width(page, "type")
      #expect(rtlAfterShiftLeft >= rtlAfterLeft + 40, "In RTL, Shift+ArrowLeft must widen column by ~48px: \(rtlAfterLeft) -> \(rtlAfterShiftLeft)")
      try await page.keyboard.press("ArrowRight")
      let rtlAfterRight = try await Self.width(page, "type")
      #expect(rtlAfterRight <= rtlAfterShiftLeft - 10, "In RTL, ArrowRight must narrow column: \(rtlAfterShiftLeft) -> \(rtlAfterRight)")
      _ = try await page.evaluate("(() => { document.querySelector('main .table-view')?.removeAttribute('dir'); return true; })()", as: Bool.self)

      try await page.expectNoErrors()
    }
  }

  /// Audit #21 #11: delivering a live-region SSE morph mid-drag must preserve
  /// the active `.table-resizer` node, its `.resizing` class, `data-resizing="true"`,
  /// and live `aria-valuenow`/`aria-valuemin`, allow the active drag to finish,
  /// and keep both subsequent drags and keyboard resizes live (even if a resizer
  /// node is freshly replaced by a morph).
  @Test(arguments: [BrowserEngine.chrome])
  func liveRegionMorphMidDragPreservesActiveResizeAndKeepsHandleLive(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine)) { page in
      let mockScript = """
        if (location.hash === '#live-region-mid-drag-test') {
          const RealEventSource = window.EventSource;
          window.__sseSources = [];
          window.EventSource = class MockDashboardEventSource {
            constructor(url, options) {
              if (!String(url).includes('/mission-control/')) {
                return new RealEventSource(url, options);
              }
              this.url = String(url);
              this.handlers = {};
              window.__sseSources.push(this);
            }
            addEventListener(name, fn) {
              (this.handlers[name] ??= []).push(fn);
            }
            emit(name, data) {
              for (const fn of (this.handlers[name] ?? []).slice()) {
                fn({ data });
              }
            }
            close() {}
          };
        }
        """
      try await page.addInitScript(mockScript)
      try await page.openHydrated("/mission-control/bibliographic#live-region-mid-drag-test")
      try await page.expectNoErrors()

      let regionID = "today-tribunal"
      let headerSelector = "#live-region-\(regionID) th[data-table-column-id='by']"
      let resizerSelector = "\(headerSelector) .table-resizer"

      // Snapshot clean SSR HTML for the live region before starting a drag.
      let ready = try await page.evaluate(
        """
        (() => {
          const region = document.getElementById('live-region-\(regionID)');
          const resizer = document.querySelector("\(resizerSelector)");
          if (!region || !resizer || !window.__sseSources.length) return false;
          window.__cleanTribunalHTML = region.innerHTML;
          window.__resizerBefore = resizer;
          resizer.scrollIntoView({ block: 'center', inline: 'center' });
          return true;
        })()
        """, as: Bool.self)
      try #require(ready, "Expected #live-region-today-tribunal table and mocked EventSource")

      let handle = page.locator(resizerSelector)
      let beforeWidth = try await page.evaluate(
        "document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
      let box = try #require(try await handle.boundingBox())
      let x = box.x + box.width / 2
      let y = box.y + box.height / 2

      // Begin dragging and move partway while holding mouse button down.
      try await page.mouse.down(x: x, y: y)
      try await expect(handle).toHaveAttribute("data-resizing", "true")
      try await page.mouse.move(x: x + 60, y: y)
      let midWidth = try await page.evaluate(
        "document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
      #expect(midWidth > beforeWidth + 40, "Initial drag portion must widen column: \(beforeWidth) -> \(midWidth)")

      // Deliver a live-region SSE chunk MID-DRAG with server HTML lacking `.resizing`
      // and `data-resizing` (plus a caption/attribute tweak so morph runs in full).
      struct MidMorphSnapshot: Decodable {
        let sameNode: Bool
        let hasResizingClass: Bool
        let dataResizing: String?
        let ariaValueNow: Int
        let widthAfterMorph: Double
      }
      let midMorph = try await page.evaluate(
        """
        (() => {
          const html = window.__cleanTribunalHTML.replace('Submit locution', 'Submit locution now');
          const payload = JSON.stringify({ type: 'region', region: '\(regionID)', text: html });
          window.__sseSources[0].emit('start', '{}');
          window.__sseSources[0].emit('chunk', payload);
          const live = document.querySelector("\(resizerSelector)");
          const th = document.querySelector("\(headerSelector)");
          return {
            sameNode: live === window.__resizerBefore,
            hasResizingClass: !!live && live.classList.contains('resizing'),
            dataResizing: live ? live.getAttribute('data-resizing') : null,
            ariaValueNow: parseInt(live?.getAttribute('aria-valuenow') || '0', 10),
            widthAfterMorph: th ? th.getBoundingClientRect().width : 0,
          };
        })()
        """, as: MidMorphSnapshot.self)
      #expect(midMorph.sameNode, "Live-region morph mid-drag must match and keep the active .table-resizer node in place")
      #expect(midMorph.hasResizingClass, "Active .resizing class must survive live-region morph mid-drag")
      #expect(midMorph.dataResizing == "true", "Active data-resizing='true' must survive live-region morph mid-drag")
      #expect(midMorph.widthAfterMorph > beforeWidth + 40, "Resized column width must survive mid-drag morph")
      #expect(abs(Double(midMorph.ariaValueNow) - midMorph.widthAfterMorph) <= 6, "Live aria-valuenow must survive mid-drag morph")

      // Continue dragging after the morph and release.
      try await page.mouse.move(x: x + 120, y: y)
      try await page.mouse.up(x: x + 120, y: y)
      let afterFirstDrag = try await page.evaluate(
        "document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
      #expect(afterFirstDrag > midWidth + 40, "Active drag must keep resizing after mid-drag morph: \(midWidth) -> \(afterFirstDrag)")
      try await expect(handle).not.toHaveAttribute("data-resizing")

      // Second drag + keyboard resize after the live-region update must still work.
      let box2 = try #require(try await handle.boundingBox())
      let x2 = box2.x + box2.width / 2
      let y2 = box2.y + box2.height / 2
      try await page.mouse.down(x: x2, y: y2)
      try await page.mouse.move(x: x2 + 40, y: y2)
      try await page.mouse.up(x: x2 + 40, y: y2)
      let afterSecondDrag = try await page.evaluate(
        "document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
      #expect(afterSecondDrag > afterFirstDrag + 25, "Subsequent drag after live-region morph must remain live")

      // Even if a resizer element is replaced outright, delegated table-root
      // listeners keep keyboard and pointer resizing active.
      _ = try await page.evaluate(
        """
        (() => {
          const oldResizer = document.querySelector("\(resizerSelector)");
          const clone = oldResizer.cloneNode(true);
          oldResizer.replaceWith(clone);
          clone.focus();
          return true;
        })()
        """, as: Bool.self)
      try await page.keyboard.press("ArrowRight")
      let afterDelegatedKey = try await page.evaluate(
        "document.querySelector(\"\(headerSelector)\").getBoundingClientRect().width", as: Double.self)
      #expect(afterDelegatedKey >= afterSecondDrag + 10, "Delegated keydown on replaced resizer must resize the column")

      try await page.expectNoErrors()
    }
  }

}
