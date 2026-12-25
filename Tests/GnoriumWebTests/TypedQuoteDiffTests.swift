import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A stored typed quote's reader in a diff (user, 2026-11-05; unified
/// right-pane `[±]` compare/diff, 2026-12-22), as `PendingQuoteView` draws
/// one: a quote by a Source URL whose frames are "1"…"3", the quote on
/// frame 2 (`data-markup-frames`), added (its Quote card's `data-quote-state`).
///
/// - Entering XML with Frame OFF auto-opens `[±]` with the added diff in the
///   right compare pane at full height; leaving XML auto-closes `[±]`.
/// - Entering XML with Frame ON keeps `XML | Frame` without hijacking Frame;
///   clicking `[±]` swaps to `XML | Diff` mutually exclusively.
/// - Paged to another frame, its pane is empty, with no ring and no diff, and
///   `[±]` disabled; paged back, all three again.
///
/// The client against the markup the server draws (artifact-core
/// `ArtifactView`, gnorium-web `TestamentView`, `QuoteSourceView`), its
/// built style sheets, a three-frame manifest. Chrome.
@Suite("Typed quote in a diff", .serialized)
struct TypedQuoteDiffTests {
  static let quote = "For Tragedy, his Richard the 2, Richard the 3, Henry the 4, King Iohn, Titus Andronicus and his Romeo and Iuliet."

  static func server(withScan: Bool = true) async throws -> FixtureServer {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try [
      "layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css", "code-view.css", "diff-view.css",
      "frame-diff-view.css", "testament-view.css", "quote-source-view.css",
    ].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let code = "&lt;p&gt;" + quote + "&lt;/p&gt;"
    let source = withScan
      ? #"data-manifest-url="/manifest" data-start-canvas="1" data-start-service="" data-canvas-shown="true" data-canvas-confirmed="false" data-markup-follows-canvas="true" data-markup-frames="2""#
      : #"data-canvas-shown="false""#
    let html =
      "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>"
      + css + #"""
      body{margin:0}</style><link rel="icon" href="data:,"></head><body>
      <div class="quote-source-box"><fieldset class="quote-source-quote" data-quote-state="added"><div class="quote-source-artifact">
      <div class="testament-view" data-amendment-preview="" data-pages-url="" data-page-viewed-url=""><div class="testament-reader">
      <div class="artifact-view" \#(source) data-markup-shown="true" data-typed-text="true" data-header="false" data-compare-shown="false" data-compare-auto="true" data-split-switch="true" data-diff-split="false">
      <header class="artifact-header"><div class="artifact-header-row"><span class="artifact-canvas-label"></span><div class="artifact-header-actions"><div class="artifact-split-toggle" data-pressed="false"><button type="button" aria-label="Split" aria-pressed="false" disabled aria-disabled="true">Split</button></div><div class="artifact-compare-toggle" data-pressed="false"><button type="button" aria-label="Diff" aria-pressed="false">±</button></div>\#(withScan ? #"<div class="artifact-canvas-toggle" data-pressed="true"><button type="button" aria-label="Frame" aria-pressed="true">Frame</button></div>"# : "")</div></div></header>
      <div class="artifact-viewer-container"><div class="artifact-markup-viewport" data-header-only="false" data-sheet-host="true">
      <div class="artifact-markup-box"><div class="artifact-markup" id="artifact-markup"><div class="tei-view" data-editable="false">
      <div class="tei-page" id="tei-page-0" data-service-id="#page" data-active="true" data-has-markup="true">
      <div class="tei-page-text" data-layer="rendering"><div class="tei-text-block"><div class="tei-section"><div class="tei-block"><span class="tei-line"><span class="tei-highlight" data-highlight="sentence">
      """# + quote + #"""
      </span></span></div></div></div></div>
      <div class="tei-page-raw" data-layer="markup"><div class="code-view" data-lined="true"><code class="code-code"><span class="code-line" data-code-number="1">
      """# + code + #"""
      </span></code></div></div></div></div></div><div class="artifact-split-pane artifact-split-previous" role="region" aria-label="Previous diff"></div></div></div>
      <div class="artifact-compare-viewport" data-sheet-host="true">\#(withScan ? #"<div class="artifact-compare-object"></div>"# : "")<div class="artifact-compare-box"><div class="artifact-compare">
      <div class="artifact-compare-parse" tabindex="0"><div class="tei-view" data-editable="false"><div class="tei-page" id="tei-compare-page-0" data-service-id="#page" data-active="true" data-has-markup="false" data-page-index="0"><div class="tei-page-text" data-layer="rendering"></div></div></div></div>
      <div class="artifact-compare-diff"><div class="testament-diffs"><div class="testament-diff" data-service-id="#page" data-active="false" data-edited="true" data-translation-edited="false" data-page-state="added" data-translation-state="" data-kept="false">
      <div class="frame-diff-view" data-changed="true" data-well-formed="true"><div class="diff-view" data-shape="box" data-diff-mode="code"><div class="diff-box"><div class="diff-lines">
      <div class="diff-row" data-diff-line="inserted" data-diff-at="1"><span class="diff-sign">+</span><span class="diff-content">
      """# + code + #"""
      </span></div></div></div></div></div></div></div></div><div class="artifact-split-pane artifact-split-proposed" role="region" aria-label="Proposed diff"></div></div></div></div>
      \#(withScan ? #"<div class="artifact-object"></div>"# : "")</div>
      <footer class="artifact-footer" data-footer-menu-open="false" data-edge-fade-view="true"><div class="artifact-footer-layout"><div class="artifact-footer-menu"><div class="artifact-footer-start"><div class="artifact-footer-start-inner"><div class="artifact-xml-toggle"><button>XML</button></div><div class="artifact-reflow-toggle"><button>Reflow</button></div></div></div></div><div class="artifact-footer-end"></div></div></footer>
      </div></div></div></div></fieldset></div><script src="/loader.js"></script></body></html>
      """#
    let canvases = (1...3).map { #"{"id":"/scan\#($0)","w":1200,"h":2000,"imgs":["/scan.svg"]}"# }.joined(separator: ",")
    var files: [String: FixtureServer.File] = [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(
        contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(
        contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[\#(canvases)]}"#.utf8)),
      "/scan.svg": .init(
        contentType: "image/svg+xml",
        body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="2000"/>"#.utf8)),
    ]
    // The faces its style sheets draw it in: the page's serif, the code's
    // mono, the controls' sans (including latin subsets referenced by CSS).
    for font in [
      "noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-italic.woff2",
      "noto-sans-mono.woff2", "noto-sans-mono-latin.woff2",
      "noto-serif.woff2", "noto-serif-italic.woff2",
    ] {
      let url = assets.appendingPathComponent("fonts/" + font)
      if FileManager.default.fileExists(atPath: url.path) {
        files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: url))
      }
    }
    let sheets = assets.appendingPathComponent("style-sheets")
    for name in try FileManager.default.contentsOfDirectory(atPath: sheets.path)
    where name.hasSuffix(".css") || name.hasSuffix(".json") {
      files["/style-sheets/\(name)"] = .init(
        contentType: name.hasSuffix(".css") ? "text/css" : "application/json",
        body: try Data(contentsOf: sheets.appendingPathComponent(name)))
    }
    return try await FixtureServer(files: files)
  }

  /// What the reader shows: its page on screen (the frame it reads), the
  /// quote's text drawn (its page's layer on screen: its code under Raw,
  /// which puts its rendered text away, else that text), the pane's ring,
  /// its diff's zone and its rows.
  struct Shown: Decodable {
    let service: String
    let active: Int
    let markupShown: String
    let textShown: Bool
    let ring: String
    let zone: String
    let rows: Int
  }

  static let shown = """
    (() => {
      const view = document.querySelector('.artifact-view'), page = view.querySelector('.artifact-markup .tei-page');
      const isSplit = view.dataset.diffSplit === 'true';
      const box = view.querySelector(isSplit ? '.artifact-compare-box' : '.artifact-markup-box'), s = getComputedStyle(box);
      const raw = view.querySelector(".artifact-xml-toggle[data-pressed='true']");
      const text = page.querySelector(raw ? "[data-layer='markup']" : "[data-layer='rendering']");
      const rows = [...view.querySelectorAll(".testament-diff .diff-row")].filter((r) => r.getClientRects().length && r.getBoundingClientRect().height > 0);
      return { service: page.dataset.serviceId || '', active: view.querySelectorAll(".artifact-markup .tei-page[data-active='true']").length,
        markupShown: view.dataset.markupShown || '', textShown: !!text && text.getClientRects().length > 0 && text.getBoundingClientRect().height > 0,
        ring: s.outlineStyle === 'none' || s.outlineWidth === '0px' ? '' : s.outlineColor + ' ' + s.borderTopColor,
        zone: view.dataset.compareShown || '', rows: rows.length };
    })()
    """

  static func toggle(_ page: Page, _ selector: String, _ on: Bool) async throws {
    _ = try await page.evaluate(
      """
      (() => { const w = document.querySelector('.artifact-view \(selector)'), b = w.querySelector('button'), v = '\(on)';
        w.setAttribute('data-pressed', v); b.setAttribute('aria-pressed', v);
        w.dispatchEvent(new CustomEvent('toggle-button-update', { detail: v })); return true })()
      """)
  }

  private static func waitForAnimationSettlement(
    _ page: Page,
    selector: String,
    timeoutMs: Int = 2000,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let encodedSelector = String(data: try JSONEncoder().encode(selector), encoding: .utf8)!
    let result = try await page.evaluate(
      """
      (async () => {
        const selector = \(encodedSelector);
        const el = document.querySelector(selector);
        if (!el) return 'missing:' + selector;
        const deadline = performance.now() + \(timeoutMs);
        while (performance.now() < deadline) {
          const t1 = getComputedStyle(el).transform;
          if (!t1 || t1 === 'none') {
            const r1 = el.getBoundingClientRect();
            await new Promise((r) => requestAnimationFrame(r));
            const t2 = getComputedStyle(el).transform;
            const r2 = el.getBoundingClientRect();
            if (
              (!t2 || t2 === 'none') &&
              Math.abs(r1.left - r2.left) < 0.5 &&
              Math.abs(r1.top - r2.top) < 0.5 &&
              Math.abs(r1.width - r2.width) < 0.5 &&
              Math.abs(r1.height - r2.height) < 0.5
            ) {
              return 'ok';
            }
          } else {
            await new Promise((r) => requestAnimationFrame(r));
          }
        }
        return 'timeout:' + selector + ':transform=' + getComputedStyle(el).transform;
      })()
      """, as: String.self)
    #expect(result == "ok", Comment(rawValue: result), sourceLocation: sourceLocation)
  }

  /// A reader keeps the regular Artifact height even for a short text
  /// with no image pane. Use the UI fixture without filing a citation.
  @Test(arguments: [375, 1440])
  func textAloneKeepsTheStandardReaderHeight(width: Int) async throws {
    let server = try await Self.server(withScan: false)
    defer { server.stop() }
    let config = BrowserTestConfiguration(
      baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    let viewport = Viewport(width: width, height: width < 500 ? 700 : 960)
    try await withPage(.chrome, config, viewport: viewport) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      let reader = page.locator(".artifact-view")
      try await expect(reader).toBeVisible()
      try await expect(reader.locator(".artifact-markup")).toContainText("For Tragedy")
      for (index, raw) in [false, true, false].enumerated() {
        if index > 0 {
          try await Self.toggle(page, ".artifact-xml-toggle", raw)
          try await expect(reader).toHaveAttribute("data-raw", raw ? "true" : "false")
        }
        let regular = try await reader.evaluate(
          """
          (el) => {
            const h = el.getBoundingClientRect().height;
            const target = Math.max(window.innerHeight * .64, 480);
            const hdr = el.querySelector('.artifact-header')?.getBoundingClientRect().height ?? 0;
            const ctr = el.querySelector('.artifact-viewer-container')?.getBoundingClientRect().height ?? 0;
            const ftr = el.querySelector('.artifact-footer')?.getBoundingClientRect().height ?? 0;
            const rowH = getComputedStyle(el).getPropertyValue('--artifact-row-height');
            return Math.abs(h - target) < 1 ? 'ok' : `h=${h} target=${target} hdr=${hdr} ctr=${ctr} ftr=${ftr} rowH=${rowH} w=${el.getBoundingClientRect().width} vw=${window.innerWidth} vh=${window.innerHeight}`;
          }
          """)
        #expect(regular.string == "ok", "reader height mismatch: \(regular.string ?? "nil")")
      }
      try await page.expectNoErrors()
    }
  }

  /// With Frame on, entering XML preserves `XML | Frame`; clicking `[±]`
  /// swaps mutually exclusively to full-height `XML | Diff` in the right pane.
  /// With Frame off (`withScan: false`), entering XML auto-opens `[±]` and
  /// leaving XML auto-closes it.
  @Test(arguments: [1440, 440])
  func anAddedTypedQuoteShowsItsDiffInRightPane(width: Int) async throws {
    let server = try await Self.server()
    defer { server.stop() }
    let config = BrowserTestConfiguration(
      baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 800)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      // On its own frame (2, the reader's start), the page reads it.
      try await expect(page.locator(".artifact-markup .tei-page")).toHaveAttribute("data-service-id", "/scan2")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "true")
      // Split toggle sits in the header left of `[±]`, always visible and disabled in Parse mode.
      // Verify Split button carries the concise 1-word label & no content-visibility blanking on diff rows or code lines.
      let perfAndLabel = try await page.evaluate(
        """
        (() => {
          const splitBtn = document.querySelector('.artifact-split-toggle button');
          const codeLine = document.querySelector('.artifact-markup .code-line');
          const diffRow = document.querySelector('.artifact-compare .diff-row');
          const lineCV = codeLine ? getComputedStyle(codeLine).contentVisibility : '';
          const diffCV = diffRow ? getComputedStyle(diffRow).contentVisibility : '';
          return {
            splitAria: splitBtn?.getAttribute('aria-label') ?? '',
            lineCV,
            diffCV,
          };
        })()
        """)
      #expect(perfAndLabel.object?["splitAria"]?.string == "Split")
      #expect(perfAndLabel.object?["lineCV"]?.string != "auto")
      #expect(perfAndLabel.object?["diffCV"]?.string != "auto")
      let splitBtn = page.locator(".artifact-split-toggle button")
      try await expect(splitBtn).toBeVisible()
      try await expect(splitBtn).toHaveAttribute("aria-disabled", "true")
      // Turning XML ON auto-opens `[±]` even over Frame (hijacking Frame cleanly).
      try await Self.toggle(page, ".artifact-xml-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-raw", "true")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "false")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-diff-split", "false")
      try await expect(splitBtn).not.toHaveAttribute("aria-disabled", "true")
      let rows = page.locator(".testament-diff[data-active='true'] .diff-row[data-diff-line='inserted']")
      try await expect(rows).toHaveCount(1)
      try await expect(rows.first).toBeVisible()
      try await expect(rows.first).toContainText("For Tragedy")
      let shown = try await page.evaluate(Self.shown, as: Shown.self)
      #expect(!shown.ring.isEmpty, "at \(width), the added quote's Proposed pane wears no ring: \(shown)")
      // Unified mode is Proposed XML (left/top, ringed) | Unified Diff (right/bottom, unringed).
      let unified = try await page.evaluate(
        """
        (() => {
          const leftBox = document.querySelector('.artifact-markup-box').getBoundingClientRect();
          const leftStyle = getComputedStyle(document.querySelector('.artifact-markup-box'));
          const rightStyle = getComputedStyle(document.querySelector('.artifact-compare-box'));
          const diffBox = document.querySelector(".testament-diff[data-active='true'] .diff-box").getBoundingClientRect();
          const leftRing = leftStyle.outlineStyle !== 'none' && leftStyle.outlineWidth !== '0px';
          const rightRing = rightStyle.outlineStyle !== 'none' && rightStyle.outlineWidth !== '0px';
          const placed = \(width) > 720
            ? (diffBox.left >= leftBox.right - 2 && Math.abs(diffBox.height - leftBox.height) <= 6)
            : (diffBox.top >= leftBox.bottom - 2);
          return (placed && leftRing && !rightRing) ? 'ok' : `placed=${placed} leftRing=${leftRing} rightRing=${rightRing} left(${Math.round(leftBox.left)},${Math.round(leftBox.top)},${Math.round(leftBox.width)}x${Math.round(leftBox.height)}) diff(${Math.round(diffBox.left)},${Math.round(diffBox.top)},${Math.round(diffBox.width)}x${Math.round(diffBox.height)})`;
        })()
        """, as: String.self)
      #expect(unified == "ok", "at \(width), Unified mode should be Proposed (ringed) | Unified Diff (unringed): \(unified)")
      // Turning Split ON shows Previous (left/top, spacer) | Proposed (right/bottom, ringed).
      try await Self.toggle(page, ".artifact-split-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-diff-split", "true")
      // Wait for the 400ms Hard FLIP transition on `.artifact-compare-viewport` to settle.
      try await Self.waitForAnimationSettlement(page, selector: ".artifact-compare-viewport")
      let splitPlaced = try await page.evaluate(
        """
        (() => {
          const prev = document.querySelector('.artifact-split-previous').getBoundingClientRect();
          const prop = document.querySelector('.artifact-split-proposed').getBoundingClientRect();
          const ok = \(width) > 720
            ? (prop.left >= prev.right - 2 && Math.abs(prop.height - prev.height) <= 4)
            : (prop.top >= prev.bottom - 2);
          return ok ? 'ok' : `prev(${Math.round(prev.left)},${Math.round(prev.top)},${Math.round(prev.width)}x${Math.round(prev.height)}) prop(${Math.round(prop.left)},${Math.round(prop.top)},${Math.round(prop.width)}x${Math.round(prop.height)})`;
        })()
        """, as: String.self)
      #expect(splitPlaced == "ok", "at \(width), Split panes are misaligned: \(splitPlaced)")
      try await expect(page.locator(".artifact-split-previous .diff-row[data-diff-line='spacer']")).toHaveCount(1)
      try await expect(page.locator(".artifact-split-proposed .diff-row[data-diff-line='inserted']")).toHaveCount(1)
      let splitRing = try await page.evaluate(
        """
        (() => {
          const leftBox = getComputedStyle(document.querySelector('.artifact-markup-box'));
          const rightBox = getComputedStyle(document.querySelector('.artifact-compare-box'));
          const leftHas = leftBox.outlineStyle !== 'none' && leftBox.outlineWidth !== '0px';
          const rightHas = rightBox.outlineStyle !== 'none' && rightBox.outlineWidth !== '0px';
          return !leftHas && rightHas ? 'ok' : `left=${leftBox.outlineStyle}/${leftBox.outlineWidth} right=${rightBox.outlineStyle}/${rightBox.outlineWidth}`;
        })()
        """, as: String.self)
      #expect(splitRing == "ok", "at \(width), only the right Proposed box should wear the ring in Split mode: \(splitRing)")
      // Turning Split OFF restores Proposed (ringed) | Unified Diff (unringed).
      try await Self.toggle(page, ".artifact-split-toggle", false)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-diff-split", "false")
      // Leaving XML auto-closes `[±]` and restores Frame.
      try await Self.toggle(page, ".artifact-xml-toggle", false)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "false")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "true")
      try await expect(splitBtn).toHaveAttribute("aria-disabled", "true")
      // Manual `[±]` in Parse shows Previous Parse (left/top) | Proposed Parse (right/bottom, ringed).
      try await Self.toggle(page, ".artifact-compare-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      try await expect(splitBtn).toHaveAttribute("aria-disabled", "true")
      try await expect(page.locator(".artifact-compare-parse")).toBeVisible()
      // Wait for the 400ms Hard FLIP transition on `.artifact-markup-viewport` to settle.
      try await Self.waitForAnimationSettlement(page, selector: ".artifact-markup-viewport")
      let parseOrder = try await page.evaluate(
        """
        (() => {
          const prev = document.querySelector('.artifact-compare-viewport').getBoundingClientRect();
          const prop = document.querySelector('.artifact-markup-viewport').getBoundingClientRect();
          const ok = \(width) > 720
            ? (prev.right <= prop.left + 2)
            : (prev.bottom <= prop.top + 2);
          return ok ? 'ok' : `prev(${Math.round(prev.left)},${Math.round(prev.top)},${Math.round(prev.width)}x${Math.round(prev.height)}) prop(${Math.round(prop.left)},${Math.round(prop.top)},${Math.round(prop.width)}x${Math.round(prop.height)})`;
        })()
        """, as: String.self)
      #expect(parseOrder == "ok", "at \(width), Parse diff should show Previous left/top and Proposed right/bottom: \(parseOrder)")
      try await expect(rows.first).toBeHidden()
      try await page.expectNoErrors()
    }
    // With no scan (Frame off), XML auto-opens and auto-closes `[±]`.
    let noScanServer = try await Self.server(withScan: false)
    defer { noScanServer.stop() }
    let noScanConfig = BrowserTestConfiguration(
      baseURL: URL(string: noScanServer.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, noScanConfig, viewport: .init(width: width, height: 800)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await Self.toggle(page, ".artifact-xml-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      try await Self.toggle(page, ".artifact-xml-toggle", false)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "false")
      try await page.expectNoErrors()
    }
  }

  /// Paged to a frame that is not the quote's, its text pane is empty: no
  /// page active, no ring, no diff; paged back to its own, all three again.
  @Test(arguments: [1440, 440])
  func pagingAwayPutsTheQuoteItsRingAndItsDiffAway(width: Int) async throws {
    let server = try await Self.server()
    defer { server.stop() }
    let config = BrowserTestConfiguration(
      baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 800)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".artifact-markup .tei-page")).toHaveAttribute("data-service-id", "/scan2")
      try await Self.toggle(page, ".artifact-xml-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      func turn(to service: String) async throws -> Shown {
        _ = try await page.evaluate(
          "(() => { document.querySelector('.artifact-view').dispatchEvent(new CustomEvent('artifact-show-service', { detail: '\(service)' })); return true })()")
        try await expect(page.locator(".artifact-markup .tei-page")).toHaveAttribute("data-service-id", service)
        try await Task.sleep(for: .milliseconds(300))
        return try await page.evaluate(Self.shown, as: Shown.self)
      }
      let own = try await page.evaluate(Self.shown, as: Shown.self)
      #expect(own.active == 1 && own.textShown && !own.ring.isEmpty && own.zone == "true" && own.rows == 1, "at \(width), on its frame: \(own)")
      for other in ["/scan3", "/scan1"] {
        let away = try await turn(to: other)
        #expect(away.active == 0, "at \(width), on \(other) a page is active: \(away)")
        #expect(away.markupShown == "false", "at \(width), on \(other) the reader says its markup shows: \(away)")
        #expect(!away.textShown, "at \(width), on \(other) the quote's text shows: \(away)")
        #expect(away.ring.isEmpty, "at \(width), on \(other) the pane is ringed: \(away)")
        #expect(away.zone == "false" && away.rows == 0, "at \(width), on \(other) its diff shows: \(away)")
        let back = try await turn(to: "/scan2")
        #expect(back.active == 1 && back.markupShown == "true" && back.textShown, "at \(width), back on its frame from \(other): \(back)")
        #expect(!back.ring.isEmpty, "at \(width), back on its frame from \(other), no ring: \(back)")
        #expect(back.zone == "true" && back.rows == 1, "at \(width), back on its frame from \(other), no diff: \(back)")
      }
      // Raw off, its text itself: on its frame alone.
      try await Self.toggle(page, ".artifact-compare-toggle", false)
      try await Self.toggle(page, ".artifact-xml-toggle", false)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "false")
      let read = try await page.evaluate(Self.shown, as: Shown.self)
      #expect(read.active == 1 && read.textShown, "at \(width), Raw off, on its frame: \(read)")
      let elsewhere = try await turn(to: "/scan3")
      #expect(elsewhere.active == 0 && !elsewhere.textShown, "at \(width), Raw off, on /scan3: \(elsewhere)")
      let again = try await turn(to: "/scan2")
      #expect(again.active == 1 && again.textShown, "at \(width), Raw off, back on its frame: \(again)")
      try await page.expectNoErrors()
    }
  }

  /// The same on a page the server draws: a scratch overture whose origin
  /// cites a quote typed on frame 2 of a three-frame source served here
  /// (`FixtureServer.threePageManifest`). Its reader opens on frame 2, its
  /// text there; turned to frame 3 its pane is empty; turned back, the
  /// quote again.
  @Test(arguments: [BrowserEngine.chrome])
  func aStoredTypedQuoteReadsOnItsOwnFrameAlone(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var holder: ScratchOverture?
    do {
      let overture = try ScratchOverture(owner: admin, sealed: false)
      holder = overture
      let source = fixture.baseURL + "/manifest.json"
      let step = UUID().uuidString
      let origins =
        #"[{"id":"\#(step)","relations":["based_on"],"typed":{"title":"Web tests source","voices":[]},"origins":[],"#
        + #""supports":[{"id":"\#(UUID().uuidString)","claims":[{"field":"origin","row":"\#(step)"}],"#
        + #""quotes":[{"id":"\#(UUID().uuidString)","anchors":[],"#
        + #""pending":{"sourceURL":"\#(source)","images":[2],"text":"The typedword stood on its frame","title":"Typed frames","language":"eng","class":"play"}}]}]}]"#
      _ = try TestAdmin.query(
        "UPDATE bibliographic_overtures SET origins_json = '\(origins)' WHERE id = '\(overture.overtureID)';")
      try await withPage(engine, gnorium, viewport: Viewport(width: 770, height: 923, deviceScaleFactor: 2), cookies: [admin.cookie]) { page in
        try await page.openHydrated(overture.path)
        // An Origin's readers load only after its dialog and their containing
        // accordions open. Scrolling a hidden reader never loads its manifest.
        try await page.locator(".graph-dag-node").filter(hasText: "Web tests source").first.click()
        let dialog = page.locator("dialog[open]:has(.pending-quote-view)").first
        let reader = dialog.locator(".pending-quote-view .artifact-view").first
        try await expect(reader, timeout: .seconds(15)).toBeAttached()
        let closed = dialog.locator("details:not([open]):has(.pending-quote-view .artifact-view) > summary")
        for _ in 0..<6 {
          if try await closed.count() == 0 { break }
          try await closed.first.click()
        }
        try await expect(reader).toBeVisible()
        _ = try await reader.evaluate("(e) => { e.scrollIntoView({ block: 'center' }); return true }")
        let regular = try await reader.evaluate(
          """
          (el) => {
            const h = el.getBoundingClientRect().height;
            const target = Math.max(window.innerHeight * .64, 480);
            const hdr = el.querySelector('.artifact-header')?.getBoundingClientRect().height ?? 0;
            const ctr = el.querySelector('.artifact-viewer-container')?.getBoundingClientRect().height ?? 0;
            const ftr = el.querySelector('.artifact-footer')?.getBoundingClientRect().height ?? 0;
            const rowH = getComputedStyle(el).getPropertyValue('--artifact-row-height');
            return Math.abs(h - target) < 1 ? 'ok' : `h=${h} target=${target} hdr=${hdr} ctr=${ctr} ftr=${ftr} rowH=${rowH} w=${el.getBoundingClientRect().width} vw=${window.innerWidth} vh=${window.innerHeight}`;
          }
          """)
        #expect(regular.string == "ok", "reader height mismatch: \(regular.string ?? "nil")")
        let dagWillChange = try await page.evaluate(
          "(() => { const s = document.querySelector('.graph-dag-stage'); return s ? getComputedStyle(s).willChange : 'none'; })()",
          as: String.self)
        #expect(dagWillChange != "transform", "vector graph stage must not freeze a 1x GPU layer via will-change: transform")
        try await expect(reader).toHaveAttribute("data-markup-frames", "2")
        let pane = reader.locator(".artifact-markup .tei-page").first
        try await expect(pane, timeout: .seconds(15)).toHaveAttribute("data-service-id", fixture.baseURL + "/page-2")
        try await expect(pane).toHaveAttribute("data-active", "true")
        try await expect(reader.locator(".artifact-markup")).toContainText("typedword")
        func turn(_ control: String, to frame: Int) async throws {
          _ = try await reader.evaluate(
            "(e) => { e.querySelector('.artifact-page-nav .pagination-\(control)-container button').click(); return true }")
          try await expect(pane).toHaveAttribute("data-service-id", fixture.baseURL + "/page-\(frame)")
        }
        try await expect(reader).toHaveAttribute("data-pages-known", "true")
        try await turn("next", to: 3)
        try await expect(pane).toHaveAttribute("data-active", "false")
        try await expect(reader).toHaveAttribute("data-markup-shown", "false")
        try await expect(reader.locator(".artifact-markup [data-layer='rendering']").first).toBeHidden()
        try await turn("previous", to: 2)
        try await expect(pane).toHaveAttribute("data-active", "true")
        try await expect(reader).toHaveAttribute("data-markup-shown", "true")
        try await expect(reader.locator(".artifact-markup [data-layer='rendering']").first).toBeVisible()
        try await expect(reader.locator(".artifact-markup")).toContainText("typedword")
      }
    } catch {
      holder?.remove()
      try await admin.remove(after: error)
    }
    holder?.remove()
    try await admin.remove()
  }

  /// Single-pane Parse-over-Parse Diff Overlay (`[±]` + `[Overlay]`):
  /// turning `[±]` on in Parse keeps `[Overlay]` enabled; turning `[Overlay]`
  /// on slides Previous Parse (faded to 0.25) and Proposed Parse (1.0) into
  /// one full-width stacked pane, disables Detach, draws quiet/orange/green/red
  /// `.artifact-structure` diff boxes comparing both parses, and supports
  /// switching straight to Frame Overlay (`[Frame]`) or closing cleanly.
  @Test
  func parseDiffOverlayStacksParsesWithChangeBoxes() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try [
      "layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css", "code-view.css", "diff-view.css",
      "frame-diff-view.css", "testament-view.css",
    ].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let scanLayout = "block main - 100 100 900 100 900 900 100 900;line - - 100 100 900 100 900 200 100 200 100 180 900 180"
    let textBlock = "100,100 900,100 900,900 100,900"
    let rawLines = (1...60).map { "<span class=\"code-line\" data-code-number=\"\($0)\">&lt;zone xml:id=\"z\($0)\" ulx=\"100\" uly=\"\($0 * 10)\"/&gt;\n</span>" }.joined()
    let diffLines = (1...5).map {
      "<div class=\"diff-row\" data-diff-line=\"unchanged\" data-diff-at=\"\($0)\"><span class=\"diff-sign\"> </span><span class=\"diff-content\"><span data-code-kind=\"code-tag\">&lt;</span><span data-code-kind=\"code-name\">zone</span> <span data-code-kind=\"code-attr\">xml:id</span>=<span data-code-kind=\"code-value\">\"z\($0)\"</span><span data-code-kind=\"code-tag\">/&gt;</span></span></div>"
    }.joined() + "<div class=\"diff-row\" data-diff-line=\"inserted\" data-diff-at=\"6\"><span class=\"diff-sign\">+</span><span class=\"diff-content\"><span class=\"diff-changed\">&lt;zone xml:id=\"z99\"/&gt;</span></span></div>"
    let html =
      "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>"
      + css + "body{margin:0}.artifact-view{height:640px}</style><link rel=\"icon\" href=\"data:,\"></head><body>"
      + """
      <div class="testament-view" data-amendment-preview="" data-pages-url="" data-page-viewed-url=""><div class="testament-reader">
      <div class="artifact-view" data-manifest-url="/manifest" data-start-canvas="0" data-start-service="/scan1" data-canvas-shown="true" data-canvas-confirmed="false" data-markup-shown="true" data-header="false" data-compare-shown="false" data-compare-auto="true" data-split-switch="true" data-diff-split="false">
      <header class="artifact-header"><div class="artifact-header-row"><span class="artifact-canvas-label">p. 1</span><div class="artifact-header-actions"><div class="artifact-split-toggle" data-pressed="false"><button type="button" aria-label="Split" aria-pressed="false" disabled aria-disabled="true">Split</button></div><div class="artifact-compare-toggle" data-pressed="false"><button type="button" aria-label="Diff" aria-pressed="false">±</button></div><div class="artifact-canvas-toggle" data-pressed="true"><button type="button" aria-label="Frame" aria-pressed="true">Frame</button></div></div></div></header>
      <div class="artifact-viewer-container">
      <div class="artifact-markup-viewport" data-header-only="false" data-sheet-host="true"><div class="artifact-markup-box"><div class="artifact-markup" id="artifact-markup"><div class="tei-view" data-editable="false">
      <div class="tei-page" id="tei-page-0" data-service-id="/scan1" data-active="true" data-has-markup="true" data-text-block="\(textBlock)" data-scan-layout="\(scanLayout)" data-body-leading="1.2">
      <div class="tei-page-text" data-layer="rendering"><div class="tei-text-block" style="width:400px;height:400px;font-size:16px;line-height:1.2"><div class="tei-line"><span>Same </span><span>line one</span></div><div class="tei-line">London: as also</div><div class="tei-line">Added line three</div></div></div>
      <div class="tei-page-raw" data-layer="markup"><div class="code-view" data-lined="true"><code class="code-code" data-code-syntax="xml">\(rawLines)</code></div></div>
      </div></div></div><div class="artifact-split-pane artifact-split-previous" role="region" aria-label="Previous diff"></div></div></div>
      <div class="artifact-compare-viewport" data-sheet-host="true"><div class="artifact-compare-box"><div class="artifact-compare">
      <div class="artifact-compare-parse" tabindex="0"><div class="tei-view" data-editable="false">
      <div class="tei-page" id="tei-compare-page-0" data-service-id="/scan1" data-active="true" data-has-markup="true" data-page-index="0" data-text-block="\(textBlock)" data-scan-layout="\(scanLayout)" data-body-leading="1.2">
      <div class="tei-page-text" data-layer="rendering"><div class="tei-text-block" style="width:400px;height:400px;font-size:16px;line-height:1.2"><div class="tei-line">Same line one</div><div class="tei-line">London : as also</div></div></div>
      </div></div></div>
      <div class="artifact-compare-diff"><div class="testament-diffs"><div class="testament-diff" data-service-id="/scan1" data-active="true" data-edited="true" data-translation-edited="false" data-page-state="changed" data-translation-state="" data-kept="false">
      <div class="frame-diff-view" data-changed="true" data-well-formed="true"><div class="diff-view" data-shape="box" data-diff-mode="code"><div class="diff-box"><div class="diff-lines">\(diffLines)</div></div></div></div></div></div></div>
      <div class="artifact-split-pane artifact-split-proposed" role="region" aria-label="Proposed diff"></div></div></div></div>
      <div class="artifact-object"></div></div>
      <footer class="artifact-footer" data-footer-menu-open="false" data-edge-fade-view="true"><div class="artifact-footer-layout"><div class="artifact-footer-menu"><div class="artifact-footer-start"><div class="artifact-footer-start-inner"><div class="artifact-xml-toggle" data-pressed="false"><button>XML</button></div><div class="artifact-reflow-toggle" data-pressed="false"><button>Reflow</button></div><div class="artifact-detach-toggle" data-pressed="false"><button>Detach</button></div><div class="artifact-overlay-toggle" data-pressed="false"><button>Overlay</button></div></div></div></div><div class="artifact-footer-end"></div></div></footer>
      </div></div></div><script src="/loader.js"></script></body></html>
      """
    var files: [String: FixtureServer.File] = [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/scan1","w":1000,"h":1000,"imgs":["/scan.svg"]}]}"#.utf8)),
      "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1000"/>"#.utf8)),
    ]
    for font in [
      "noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-italic.woff2",
      "noto-sans-mono.woff2", "noto-sans-mono-latin.woff2",
      "noto-serif.woff2", "noto-serif-italic.woff2",
    ] {
      let url = assets.appendingPathComponent("fonts/" + font)
      if FileManager.default.fileExists(atPath: url.path) {
        files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: url))
      }
    }
    let sheets = assets.appendingPathComponent("style-sheets")
    for name in try FileManager.default.contentsOfDirectory(atPath: sheets.path)
    where name.hasSuffix(".css") || name.hasSuffix(".json") {
      files["/style-sheets/\(name)"] = .init(
        contentType: name.hasSuffix(".css") ? "text/css" : "application/json",
        body: try Data(contentsOf: sheets.appendingPathComponent(name)))
    }
    let server = try await FixtureServer(files: files)
    defer { server.stop() }
    let config = BrowserTestConfiguration(
      baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: 1440, height: 800)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-confirmed", "true")
      // 1. Parse [±] keeps Overlay enabled and clicking Overlay stacks Proposed over Previous in one full-width pane.
      try await Self.toggle(page, ".artifact-compare-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      let overlayBtn = page.locator(".artifact-overlay-toggle button")
      try await expect(overlayBtn).not.toHaveAttribute("aria-disabled", "true")
      try await Self.toggle(page, ".artifact-overlay-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-overlay", "true")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-overlay-active", "true")
      try await expect(page.locator(".artifact-detach-toggle button")).toHaveAttribute("aria-disabled", "true")
      try await expect(page.locator(".artifact-markup .artifact-structure")).toHaveCount(1)
      struct StackedCheck: Decodable {
        let stackedFullWidth: Bool
        let prevOpacity: Double
        let withinCount: Int
        let offCount: Int
        let extraCount: Int
      }
      // Wait for the 400ms overlay slide + fade to settle.
      let stacked = try await page.evaluate(
        """
        (async () => {
          await new Promise(r => setTimeout(r, 550));
          const container = document.querySelector('.artifact-viewer-container').getBoundingClientRect();
          const prevVP = document.querySelector('.artifact-compare-viewport');
          const propVP = document.querySelector('.artifact-markup-viewport');
          const prevRect = prevVP.getBoundingClientRect();
          const propRect = propVP.getBoundingClientRect();
          const opacity = parseFloat(getComputedStyle(prevVP).opacity);
          const withinCount = document.querySelectorAll('.artifact-markup .artifact-structure [data-state="within"]').length;
          const offCount = document.querySelectorAll('.artifact-markup .artifact-structure [data-state="off"]').length;
          const extraCount = document.querySelectorAll('.artifact-markup .artifact-structure [data-state="extra"]').length;
          return {
            stackedFullWidth:
              Math.abs(prevRect.left - propRect.left) <= 2 &&
              Math.abs(prevRect.width - propRect.width) <= 2 &&
              Math.abs(propRect.width - container.width) <= 2,
            prevOpacity: opacity,
            withinCount,
            offCount,
            extraCount,
          };
        })()
        """, as: StackedCheck.self)
      #expect(stacked.stackedFullWidth)
      #expect(abs(stacked.prevOpacity - 0.25) < 0.05, "expected Previous Parse faded to 0.25, got \(stacked.prevOpacity)")
      #expect(stacked.withinCount >= 2, "identical line should draw quiet within boxes, got \(stacked.withinCount)")
      #expect(stacked.offCount >= 2, "changed punctuation space line should draw orange off boxes, got \(stacked.offCount)")
      #expect(stacked.extraCount >= 1, "added line should draw green extra box, got \(stacked.extraCount)")
      // 2. Switching to [Frame] transitions straight from Parse-over-Parse overlay to Frame overlay.
      try await Self.toggle(page, ".artifact-canvas-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-overlay", "false")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-overlay-active", "true")
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-overlay-registered", "true")
      // 3. XML auto-opens [±] with syntax spans in Unified Diff & Split Diff, and paints beyond line 24 on scroll.
      try await Self.toggle(page, ".artifact-xml-toggle", true)
      try await expect(page.locator(".artifact-view")).toHaveAttribute("data-compare-shown", "true")
      let diffSyntaxCount = try await page.evaluate("document.querySelectorAll('.artifact-compare-diff [data-code-kind]').length", as: Int.self)
      #expect(diffSyntaxCount > 0)
      try await Self.toggle(page, ".artifact-split-toggle", true)
      let splitSyntaxCount = try await page.evaluate("document.querySelectorAll('.artifact-split-proposed [data-code-kind]').length", as: Int.self)
      #expect(splitSyntaxCount > 0)
      try await Self.toggle(page, ".artifact-split-toggle", false)
      // Wait for read-only XML syntax highlighting to finish past line 24 after scrolling.
      let scrolledPainted = try await page.evaluate(
        """
        (async () => {
          const scroller = document.querySelector('.artifact-markup');
          scroller.scrollTop = scroller.scrollHeight;
          scroller.dispatchEvent(new Event('scroll', { bubbles: true }));
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          await new Promise(r => setTimeout(r, 150));
          const nameHL = CSS.highlights.get('code-name');
          const attrHL = CSS.highlights.get('code-attr');
          return Math.max(nameHL?.size ?? 0, attrHL?.size ?? 0);
        })()
        """, as: Int.self)
      #expect(scrolledPainted >= 50, "read-only XML should highlight all 60 lines on scroll, got \(scrolledPainted)")
      try await page.expectNoErrors()
    }
  }
}
