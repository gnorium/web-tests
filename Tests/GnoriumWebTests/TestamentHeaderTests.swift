import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A testament's Header and XML switches are radio toggles sharing the
/// markup's column (user, 2026-10-21): where there is a header, the footer's
/// Header switch stands right after the XML switch (or alone, where no page
/// is explicated and there is no XML switch), enabled, off by default.
/// Neither on, the rendering; XML on, the page's code; Header on, the
/// header's code alone in the column (no rendered side, no page's code, no
/// diff), read-only on the code's gray, numbered from 1. Turning one on turns
/// the other off; never stacked. The page's XML never holds the header nor
/// counts its lines on after it; a Revise editor's numbers start at 1. No
/// rendered header box anywhere. A
/// document with no header has no switch. A testament whose pages are
/// images alone shows its header in that column beside them while the switch
/// is on, the images the whole viewer while it is off. The header row's Image
/// and Search switches are drawn as the footer's are (subtle, gray).
/// A throwaway admin owns scratch works (dev has no model: rows made by SQL,
/// removed after).
@Suite("Testament header", .serialized)
struct TestamentHeaderTests {
  static let manifestPath = "/testament-header-manifest.json"
  /// The page's image service on the fixture server at `base`, which serves it.
  static func service(_ base: String) -> String { base + manifestPath + "/page-1" }
  /// Its header as Calibration writes one, laid out as the reader shows it
  /// (`XMLFormatter.prettified`, user 2026-10-26): an element-only container's
  /// children each on a line of its own, two spaces deeper; mixed content one
  /// line.
  static let header = """
    <teiHeader>
      <fileDesc>
        <titleStmt>
          <title>Web tests header</title>
        </titleStmt>
        <extent><measure unit="image" quantity="1"/></extent>
      </fileDesc>
      <encodingDesc>
        <tagsDecl>
          <rendition xml:id="size-1" scheme="css">font-size:0.8251rem</rendition>
          <rendition xml:id="size-2" scheme="css">font-size:1.0029rem</rendition>
          <rendition xml:id="leading-1" scheme="css">line-height:1.2857rem</rendition>
        </tagsDecl>
      </encodingDesc>
      <revisionDesc>
        <change when="2026-10-20" who="#gnorium">Calibrated.</change>
      </revisionDesc>
    </teiHeader>
    """
  static var headerLines: Int { header.split(separator: "\n", omittingEmptySubsequences: false).count }
  static func tei(_ base: String) -> String {
    """
    <TEI xmlns="http://www.tei-c.org/ns/1.0">\(header)<text><body><pb n="1" facs="\(service(base))/full/1300,/0/default.jpg"/>\
    <p><s><w>The</w> <w>first</w> <w>page</w><pc>.</pc></s></p></body></text></TEI>
    """
  }
  /// Calibrated, not yet explicated: the header, and no page read.
  static let calibrated = """
    <TEI xmlns="http://www.tei-c.org/ns/1.0">\(header)<text><body></body></text></TEI>
    """

  struct State: Decodable {
    let hasXML: Bool
    /// The Header switch stands right after the XML switch.
    let afterXML: Bool
    let title: String
    let label: String
    let disabled: Bool
    let pressed: String
    /// The artifact's `data-header` and `data-raw`.
    let header: String
    let raw: String
    /// The header's pane shown, alone in the column: the markup's pane
    /// (and a diff under it) put away.
    let shown: Bool
    let boxShown: Bool
    let underShown: Bool
    let headerCount: Int
    /// "from 1" where every line of the header's code carries its own
    /// number, 1, 2, 3… (`CodeLines.numberAttribute`); else the first few.
    let headerNumbers: String
    let headerGround: String
    let markupGround: String
    let headerEditable: Bool
    /// The page's code: its numbers (as `headerNumbers`), and whether it
    /// holds a header.
    let pageNumbers: String
    let pageHoldsHeader: Bool
    /// Headers drawn in a page's code, and rendered header boxes.
    let pageHeaders: Int
    let boxes: Int
    /// The images' pane and the viewer's body, wide.
    let objectWidth: Double
    let bodyWidth: Double
  }

  static func state(_ page: Page) async throws -> State {
    try await page.evaluate(
      """
      (() => {
        const view = document.querySelector('.artifact-view')
        const toggle = view.querySelector('.artifact-header-toggle')
        const button = toggle.querySelector('button')
        const xml = view.querySelector('.artifact-xml-toggle')
        const head = view.querySelector('.artifact-document-header')
        const box = view.querySelector('.artifact-markup-box')
        const markup = view.querySelector('.artifact-markup')
        const pane = view.querySelector(".tei-page[data-active='true'] .tei-page-raw[data-layer='markup']")
        const own = pane ? pane.querySelector(':scope > .code-view, :scope > form .code-view') : null
        const visible = (e) => !!e && getComputedStyle(e).display !== 'none' && e.getBoundingClientRect().height > 0
        const numbers = (code) => {
          const lines = [...code.querySelectorAll('.code-line')]
          const marks = lines.map((line) => line.getAttribute('data-code-number') || '')
          return lines.length > 0 && marks.every((n, i) => n === String(i + 1)) ? 'from 1' : marks.slice(0, 5).join(',')
        }
        const shown = visible(head)
        const under = view.querySelector('.artifact-compare-header')
        const object = view.querySelector('.artifact-object')
        const body = view.querySelector('.artifact-viewer-container')
        return {
          hasXML: !!xml,
          afterXML: toggle.previousElementSibling?.classList.contains('artifact-xml-toggle') === true,
          title: toggle.getAttribute('title') || button.getAttribute('title') || '',
          label: button.getAttribute('aria-label') || '',
          disabled: button.disabled,
          pressed: button.getAttribute('aria-pressed') || '',
          header: view.getAttribute('data-header') || '',
          raw: view.getAttribute('data-raw') || '',
          shown,
          boxShown: visible(box),
          underShown: visible(under),
          headerCount: head ? head.querySelectorAll('.code-line').length : 0,
          headerNumbers: head ? numbers(head) : '',
          headerGround: (() => { const code = head?.querySelector('.code-view'); return code ? getComputedStyle(code).backgroundColor : ''; })(),
          markupGround: markup ? getComputedStyle(markup).backgroundColor : '',
          headerEditable: !!head?.querySelector('[contenteditable], textarea, input'),
          pageNumbers: own ? numbers(own) : '',
          pageHoldsHeader: !!own && own.textContent.includes('teiHeader'),
          pageHeaders: document.querySelectorAll('.tei-page-header').length,
          boxes: document.querySelectorAll('.header-view, .header-entry-view').length,
          objectWidth: object ? object.getBoundingClientRect().width : 0,
          bodyWidth: body ? body.getBoundingClientRect().width : 0,
        }
      })()
      """, as: State.self)
  }

  /// The state once `done` holds, read again every 100 ms for up to 5 s;
  /// the last read where it never does.
  static func settled(_ page: Page, _ done: (State) -> Bool) async throws -> State {
    var state = try await Self.state(page)
    for _ in 0..<50 where !done(state) {
      try await Task.sleep(for: .milliseconds(100))
      state = try await Self.state(page)
    }
    return state
  }

  static func openFooterMenuIfCollapsed(_ view: Locator) async throws {
    let footer = view.locator(".artifact-footer").first
    try await expect(footer, timeout: .seconds(10)).toBeAttached()
    let open = try await footer.getAttribute("data-footer-menu-open")
    if open == "false" {
      let overflow = view.locator(".artifact-footer-overflow-btn").first
      try await expect(view.locator(".artifact-footer-layout").first, timeout: .seconds(10)).toBeVisible()
      let needsOpen = try await overflow.evaluate("(el) => getComputedStyle(el).display !== 'none'")
      if needsOpen.bool == true {
        _ = try await overflow.evaluate("(el) => { el.click(); return true; }")
        try await expect(footer).toHaveAttribute("data-footer-menu-open", "true")
      }
    }
  }

  /// The first reader's XML switched to `on` once it is hydrated (it wears
  /// `data-raw` then), whatever the session left it at.
  static func setXML(_ page: Page, _ on: Bool) async throws {
    let view = page.locator(".artifact-view").first
    var raw = ""
    for _ in 0..<50 {
      let read = try await page.evaluate("(() => document.querySelector('.artifact-view')?.getAttribute('data-raw') ?? '')()")
      raw = read.string ?? ""
      if !raw.isEmpty { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    if (raw == "true") != on {
      // The button's own click: a pointer click at a reader's bottom edge
      // landed on its code while the page scrolled under the pointer.
      _ = try await page.evaluate(
        "(() => { document.querySelector('.artifact-view .artifact-xml-toggle button').click(); return true })()")
    }
    try await expect(view).toHaveAttribute("data-raw", on ? "true" : "false")
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func theHeaderHasItsOwnSwitchAndPane(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let fixture = try await FixtureServer.imagedManifest(at: Self.manifestPath)
    defer { fixture.stop() }
    let sourceURL = fixture.baseURL + Self.manifestPath
    var testament: ScratchTestament?
    var bare: ScratchTestament?
    var calibrated: ScratchTestament?
    var commit: ScratchCommit?
    func clean() async throws {
      commit?.remove()
      calibrated?.remove()
      bare?.remove()
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.tei(fixture.baseURL), sourceURL: sourceURL)
      testament = scratch
      let work = scratch.reading.work
      _ = try TestAdmin.query(
        """
        UPDATE biblio_record_vignettes SET metadata_json = jsonb_set(metadata_json::jsonb, '{sourceUrl}', '"\(sourceURL)"')::text
          WHERE biblio_record_id = '\(work.recordID)';
        """)
      // A pending madrigal holding the same document, for its Revise page.
      let revising = try ScratchCommit(owner: admin, sourceURL: sourceURL)
      commit = revising
      let content = try String(
        decoding: JSONSerialization.data(withJSONObject: ["teiXml": Self.tei(fixture.baseURL)]),
        as: UTF8.self
      ).replacingOccurrences(of: "'", with: "''")
      _ = try TestAdmin.query(
        "UPDATE bibliographic_madrigals SET proposed_content_json = '\(content)' WHERE id = '\(revising.madrigalID)'")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        // The record page's reader, fetched into its row.
        try await page.openHydrated(work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        let view = page.locator(".artifact-view").first
        try await Self.openFooterMenuIfCollapsed(view)
        let toggle = view.locator(".artifact-header-toggle button")
        try await expect(toggle).toBeVisible()
        try await Self.setXML(page, false)

        // Off, enabled though the XML is off; right after the XML switch;
        // no box, nothing in a page's code.
        var state = try await Self.state(page)
        #expect(state.hasXML && state.afterXML, "the Header switch is not right after the XML switch")
        #expect(state.title == "Header")
        #expect(state.label == "Show the header")
        #expect(!state.disabled, "disabled while the XML is off")
        #expect(state.pressed == "false" && state.header == "false" && !state.shown)
        #expect(state.boxes == 0, "a rendered header box is drawn")
        #expect(state.pageHeaders == 0, "a header drawn in a page's code")

        // The header row's Image and Search switches drawn as the footer's.
        for name in [".testament-find-button", ".artifact-xml-toggle", ".artifact-header-toggle"] {
          try await expect(view.locator("\(name) .button-view").first).toHaveAttribute("data-weight", "subtle")
          try await expect(view.locator("\(name) .button-view").first).toHaveAttribute("data-color", "gray")
        }
        let canvas = view.locator(".artifact-canvas-toggle .button-view")
        if try await canvas.count() > 0 {
          try await expect(canvas.first).toHaveAttribute("data-weight", "subtle")
        }

        // Header on, XML off: the header's code alone in the column, the
        // rendered page put away; on the gray, read-only, numbered from 1.
        try await toggle.click()
        try await expect(view.locator(".artifact-document-header .code-line").first, timeout: .seconds(10)).toBeVisible()
        state = try await Self.state(page)
        #expect(state.header == "true" && state.pressed == "true" && state.raw == "false", "header on: \(state)")
        #expect(state.shown && !state.boxShown && !state.underShown, "the header is not alone in the column: \(state)")
        #expect(state.headerCount == Self.headerLines, "the header has \(state.headerCount) lines")
        #expect(state.headerNumbers == "from 1", "the header is numbered \(state.headerNumbers)")
        #expect(state.headerGround != state.markupGround, "the header is on the page's ground")
        #expect(!state.headerEditable)
        try await page.expectNoHorizontalOverflow()

        // XML on: the header off, the page's code alone, numbered from 1,
        // holding no header.
        try await Self.setXML(page, true)
        try await expect(view).toHaveAttribute("data-header", "false")
        try await expect(view.locator(".artifact-markup .tei-page[data-active='true'] .tei-page-raw .code-line").first, timeout: .seconds(10)).toBeVisible()
        state = try await Self.state(page)
        #expect(state.pressed == "false" && !state.shown && state.boxShown, "XML on kept the header: \(state)")
        #expect(state.pageNumbers == "from 1", "the page is numbered \(state.pageNumbers)")
        #expect(!state.pageHoldsHeader, "the page's code holds the header")

        // Header on again: the XML off, the header alone.
        try await toggle.click()
        try await expect(view).toHaveAttribute("data-raw", "false")
        try await expect(view).toHaveAttribute("data-header", "true")
        state = try await Self.state(page)
        #expect(state.shown && !state.boxShown && !state.disabled, "header on over XML: \(state)")
        try await expect(view.locator(".artifact-xml-toggle button")).toHaveAttribute("aria-pressed", "false")

        // Header off: neither on, the rendering.
        try await toggle.click()
        try await expect(view).toHaveAttribute("data-header", "false")
        state = try await Self.state(page)
        #expect(!state.shown && state.boxShown && state.raw == "false", "header off: \(state)")

        // Find switches layers live when toggling XML or Header while the bar
        // stays open (toggle-button-update bubbles to TestamentFindHydration).
        try await view.locator(".testament-find-button button").click()
        try await view.locator(".testament-find-input input").fill("first")
        try await expect(view.locator(".testament-find-count"), timeout: .seconds(10)).toHaveText("1 of 1")
        try await Self.setXML(page, true)
        try await expect(view.locator(".testament-find-count"), timeout: .seconds(10)).toHaveText("1 of 1")
        let inMarkup = try await page.evaluate(
          """
          (() => {
            const h = CSS.highlights?.get('find-current')
            const first = h ? [...h][0] : null
            const raw = document.querySelector(".artifact-view .tei-page[data-active='true'] [data-layer='markup'] .code-code")
            return !!first && !!raw && raw.contains(first.startContainer)
          })()
          """, as: Bool.self)
        #expect(inMarkup, "toggling XML on while Find is open must re-highlight inside [data-layer='markup']")
        // Header on while Find is open searches the document header pane.
        try await toggle.click()
        try await expect(view).toHaveAttribute("data-header", "true")
        try await view.locator(".testament-find-input input").fill("Web tests header")
        try await expect(view.locator(".testament-find-count"), timeout: .seconds(10)).toHaveText("1 of 1")
        let inHeader = try await page.evaluate(
          """
          (() => {
            const h = CSS.highlights?.get('find-current')
            const first = h ? [...h][0] : null
            const hdr = document.querySelector(".artifact-view .artifact-document-header .code-code")
            return !!first && !!hdr && hdr.contains(first.startContainer)
          })()
          """, as: Bool.self)
        #expect(inHeader, "Header XML mode must search inside .artifact-document-header")
        try await toggle.click()
        try await view.locator(".testament-find-button button").click()
        try await page.expectNoErrors()

        // Revise: the editor never holds the header and is numbered from 1;
        // the header on puts the editor away (the XML off), read-only; the
        // XML on again puts the header away.
        try await page.openHydrated("\(revising.madrigalPath)/revise")
        let reviseView = page.locator(".artifact-view").first
        try await Self.openFooterMenuIfCollapsed(reviseView)
        try await Self.setXML(page, true)
        let value = try await page.evaluate(
          "(() => document.querySelector(\".tei-page[data-active='true'] .tei-page-edit textarea\").value)()",
          as: String.self)
        #expect(!value.contains("teiHeader"), "the editor holds the header: \(value.prefix(80))")
        // The editor numbers its lines once hydrated: its first is 1.
        try await expect(page.locator(".tei-page[data-active='true'] .tei-page-edit .code-gutter-lines > span").first)
          .toHaveText("1")
        try await reviseView.locator(".artifact-header-toggle button").click()
        try await expect(reviseView).toHaveAttribute("data-raw", "false")
        state = try await Self.state(page)
        #expect(state.shown && !state.boxShown && !state.headerEditable, "revise: \(state)")
        try await Self.setXML(page, true)
        try await expect(reviseView).toHaveAttribute("data-header", "false")
        state = try await Self.state(page)
        #expect(!state.shown && state.boxShown, "revise, XML on again: \(state)")
        // Editable XML (CodeEditorView) must not double-count matches in its hidden textarea.
        try await reviseView.locator(".testament-find-button button").click()
        try await reviseView.locator(".testament-find-input input").fill("first")
        try await expect(reviseView.locator(".testament-find-count"), timeout: .seconds(10)).toHaveText("1 of 1")
        try await reviseView.locator(".testament-find-button button").click()
      }

      // A document that declares no header: no switch.
      let plain = try ScratchTestament(
        owner: admin,
        tei: #"<TEI><text><body><pb n="1" facs="\#(Self.service(fixture.baseURL))/full/1300,/0/default.jpg"/><p>No header.</p></body></text></TEI>"#,
        sourceURL: sourceURL)
      bare = plain
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(plain.reading.path)
        try await Self.openFooterMenuIfCollapsed(page.locator(".artifact-view").first)
        try await expect(page.locator(".artifact-view .artifact-xml-toggle").first).toBeVisible()
        try await expect(page.locator(".artifact-header-toggle")).toHaveCount(0)
        try await expect(page.locator(".artifact-document-header")).toHaveCount(0)
      }

      // Calibrated, not yet explicated: no XML switch (there is no XML), the
      // Header switch alone; on, the header's column beside the images; off,
      // the images the whole viewer.
      let headerOnly = try ScratchTestament(owner: admin, tei: Self.calibrated, sourceURL: sourceURL)
      calibrated = headerOnly
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(headerOnly.reading.path)
        let view = page.locator(".artifact-view").first
        try await Self.openFooterMenuIfCollapsed(view)
        let toggle = view.locator(".artifact-header-toggle button")
        try await expect(toggle).toBeVisible()
        try await expect(view.locator(".artifact-xml-toggle")).toHaveCount(0)
        try await expect(view.locator(".artifact-markup")).toHaveCount(0)
        let viewport = view.locator(".artifact-markup-viewport[data-header-only='true']")
        try await expect(viewport).toBeHidden()
        var state = try await Self.state(page)
        #expect(!state.hasXML && !state.disabled && state.pressed == "false" && !state.shown, "calibrated: \(state)")
        #expect(state.objectWidth >= state.bodyWidth - 1, "the images are not the whole viewer: \(state)")

        try await toggle.click()
        try await expect(view).toHaveAttribute("data-header", "true")
        try await expect(viewport).toBeVisible()
        state = try await Self.state(page)
        #expect(state.shown && state.headerCount == Self.headerLines && !state.headerEditable, "calibrated, on: \(state)")
        #expect(state.headerNumbers == "from 1", "the header is numbered \(state.headerNumbers)")
        try await page.expectNoHorizontalOverflow()

        try await toggle.click()
        try await expect(view).toHaveAttribute("data-header", "false")
        try await expect(viewport).toBeHidden()
        // The images widen back once the viewer has laid itself out again.
        state = try await Self.settled(page) { $0.objectWidth >= $0.bodyWidth - 1 }
        #expect(state.objectWidth >= state.bodyWidth - 1, "the images are not the whole viewer again: \(state)")
        try await page.expectNoErrors()
      }
      try await clean()
    } catch {
      try? await clean()
      throw error
    }
  }
}
