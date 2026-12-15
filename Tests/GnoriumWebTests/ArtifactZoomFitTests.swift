import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The image never zooms out past its fit (user, 2026-11-01: Hamlet Q1's
/// front cover shrank to a thumbnail in an empty pane): wheeled or pinched
/// out as far as a reader likes, the whole image fits its pane exactly, one
/// side edge to edge. In a split pane, full screen and on a phone. Exercises
/// the real WASM reader with local assets; build with `make client` in
/// gnorium-web before running this suite.
@Suite("Artifact zoom fit", .serialized)
struct ArtifactZoomFitTests {
  struct Shown: Decodable {
    let zoom: Double
    let fit: Double
    /// The image's size on screen, and its pane's.
    let width: Double
    let height: Double
    let paneWidth: Double
    let paneHeight: Double
  }

  struct Pane: Sendable, CustomStringConvertible {
    let name: String
    let width: Int
    let height: Int
    let viewport: Viewport
    var description: String { name }
  }

  static let panes = [
    Pane(name: "split pane", width: 500, height: 600, viewport: .desktop),
    Pane(name: "full screen", width: 1400, height: 900, viewport: .desktop),
    Pane(name: "phone", width: 375, height: 600, viewport: .phone),
  ]

  static let scan = """
    <svg xmlns="http://www.w3.org/2000/svg" width="2820" height="3781" viewBox="0 0 100 100" preserveAspectRatio="none">\
    <rect width="100" height="100" fill="rgb(40,60,58)"/></svg>
    """

  static let shownScript = """
    () => {
      const v = document.querySelector('.frame-view[data-active="true"] .frame-viewport'), vb = v.getBoundingClientRect();
      const t = v.querySelector('.frame-tile-compositor').getAttribute('transform').match(/-?[\\d.]+(e-?\\d+)?/g).map(Number);
      return {zoom: t[2], fit: Math.min(vb.width / 2820, vb.height / 3781), width: 2820 * t[2], height: 3781 * t[2],
        paneWidth: vb.width, paneHeight: vb.height};
    }
    """

  static let gestures = """
    const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
    const viewport = () => document.querySelector('.frame-view[data-active="true"] .frame-viewport');
    const wheel = (dy, fx, fy, ctrlKey) => {
      const v = viewport(), b = v.getBoundingClientRect();
      v.dispatchEvent(new WheelEvent('wheel', {deltaY: dy, ctrlKey, clientX: b.x + b.width * fx, clientY: b.y + b.height * fy, bubbles: true, cancelable: true}));
    };
    const run = async (n, dy, ctrlKey) => { for (let i = 0; i < n; i++) { wheel(dy, 0.4, 0.6, ctrlKey); await sleep(16); } };
    """

  @Test(arguments: panes)
  func theImageNeverZoomsOutPastItsFit(pane: Pane) async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let wasm = ProcessInfo.processInfo.environment["ARTIFACT_TEST_WASM"]
      .map { URL(fileURLWithPath: $0) } ?? assets.appendingPathComponent("client.wasm")
    guard FileManager.default.fileExists(atPath: wasm.path),
      FileManager.default.fileExists(atPath: assets.appendingPathComponent("loader.js").path)
    else { try Test.cancel("Build gnorium-web's local client assets with make client first") }
    let css = try ["layout-view.css", "artifact-view.css", "frame-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let w = pane.width, h = pane.height
    let html = """
      <!doctype html><html><head><meta name="viewport" content="width=device-width"><link rel="icon" href="data:,"><style>
      \(css)
      body { margin: 0; }
      .artifact-view { display: flex; flex-direction: column; width: \(w)px; height: \(h)px; border: 0; }
      .artifact-object { width: \(w)px; height: \(h)px; flex: none; display: flex; }
      .frame-view { width: \(w)px; height: \(h)px; }
      .frame-viewport { width: \(w)px; height: \(h)px; position: relative; overflow: hidden; }
      </style></head><body>
      <div class="artifact-view" data-manifest-url="/manifest">
        <div class="artifact-object"><div class="frame-view" data-service-id="/svc/1" data-active="true">
          <div class="frame-viewport"><div class="frame-spinner" data-visible="false"></div></div>
        </div></div>
      </div><script src="/loader.js"></script></body></html>
      """
    let info = #"{"@context":"http://iiif.io/api/image/3/context.json","id":"/svc/1","type":"ImageService3","protocol":"http://iiif.io/api/image","profile":"level2","width":2820,"height":3781,"tiles":[{"width":512,"height":512,"scaleFactors":[1,2,4,8,16,32]}]}"#
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: wasm)),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/svc/1","w":2820,"h":3781,"l":"1"}]}"#.utf8)),
      "/svc/1/info.json": .init(contentType: "application/json", body: Data(info.utf8)),
      "/svc/1/*": .init(contentType: "image/svg+xml", body: Data(Self.scan.utf8)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(45))
    try await withPage(.chrome, config, viewport: pane.viewport) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".frame-tile-image[data-loaded='true']").first).toBeAttached()
      func shown() async throws -> Shown { try await page.evaluate("(\(Self.shownScript))()", as: Shown.self) }
      func gesture(_ body: String) async throws {
        _ = try await page.evaluate("(async () => { \(Self.gestures) \(body); return 1 })()")
      }
      func expectFit(_ s: Shown, _ when: String) {
        #expect(abs(s.zoom - s.fit) <= s.fit * 1e-6, "\(pane) \(when): zoom \(s.zoom), its fit \(s.fit)")
        // The whole image in the pane, one side edge to edge.
        #expect(s.width <= s.paneWidth + 0.5 && s.height <= s.paneHeight + 0.5, "\(pane) \(when): \(s)")
        #expect(abs(s.width - s.paneWidth) <= 0.5 || abs(s.height - s.paneHeight) <= 0.5, "\(pane) \(when): \(s)")
      }
      expectFit(try await shown(), "opened")
      // Out from the fit: the wheel, then a pinch (a wheel with ctrlKey).
      try await gesture("await run(30, 40, false); await run(30, 40, true); await sleep(600)")
      expectFit(try await shown(), "wheeled and pinched out from the fit")
      // In, then far out again: it stops at the fit.
      try await gesture("await run(12, -40, false); await sleep(400)")
      let zoomedIn = try await shown()
      #expect(zoomedIn.zoom > zoomedIn.fit * 1.2, "\(pane): the wheel did not zoom in: \(zoomedIn)")
      try await gesture("await run(60, 40, false); await sleep(600)")
      expectFit(try await shown(), "zoomed in and back out")
    }
  }

  /// Turning to a freshly larger page or zooming all the way back out to fit
  /// with classic scrollbars visible must fit and center against the
  /// scrollbar-free pane room immediately, without jumping horizontally or in
  /// scale once the scrollbars disappear (`ArtifactView.applyPageScale`).
  @Test
  func parseDoesNotJumpHorizontallyOnClassicScrollbarFit() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let wasm = ProcessInfo.processInfo.environment["ARTIFACT_TEST_WASM"]
      .map { URL(fileURLWithPath: $0) } ?? assets.appendingPathComponent("client.wasm")
    guard FileManager.default.fileExists(atPath: wasm.path),
      FileManager.default.fileExists(atPath: assets.appendingPathComponent("loader.js").path)
    else { try Test.cancel("Build gnorium-web's local client assets with make client first") }
    let css = try ["layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let html = """
      <!doctype html><html><head><link rel="icon" href="data:,"><style>
      \(css)
      body { margin: 0; }
      .artifact-view { display: flex; flex-direction: row; gap: 0; padding: 0; border: 0; width: 1000px; }
      .artifact-view .artifact-markup, .artifact-view .artifact-object { width: 500px; height: 400px; flex: none; }
      .tei-view, .tei-view .tei-line { font-family: serif !important; }
      .artifact-markup { overflow: auto; overflow-anchor: none; }
      .artifact-markup::-webkit-scrollbar { width: 15px; height: 15px; }
      .artifact-markup::-webkit-scrollbar-thumb { background: rgba(0,0,0,0.3); }
      [data-layer="rendering"] { width: 800px; height: 1200px; }
      .frame-viewport { width: 500px; height: 400px; position: relative; overflow: hidden; }
      .frame-tile-surface { position: absolute; inset: 0; width: 100%; height: 100%; }
      </style></head><body>
      <div class="artifact-view" data-manifest-url="/manifest">
        <div class="artifact-xml-toggle" style="display:none"><button></button></div>
        <div class="artifact-reflow-toggle" style="display:none"><button></button></div>
        <div class="artifact-detach-toggle" style="display:none"><button></button></div>
        <div class="artifact-markup"><div class="tei-view"><div class="tei-page" data-service-id="/svc/1" data-active="true">
          <div class="tei-page-text" data-layer="rendering" data-type-area="true"><div class="tei-section">
            <span class="tei-line">The Tragicall Historie of HAMLET Prince of Denmarke</span>
          </div></div>
        </div></div></div>
        <div class="artifact-object"><div class="frame-view" data-service-id="/svc/1" data-active="true">
          <div class="frame-viewport"><div class="frame-spinner" data-visible="false"></div></div>
        </div></div>
      </div><script src="/loader.js"></script></body></html>
      """
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: wasm)),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/svc/1","w":800,"h":1200,"imgs":["/scan.svg"]}]}"#.utf8)),
      "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="800" height="1200"><rect width="800" height="1200" fill="white"/></svg>"#.utf8)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .desktop) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".tei-page")).toHaveAttribute("data-active", "true")
      struct Metrics: Decodable {
        let initialLeft: Double
        let initialZoom: Double
        let afterZoomOutLeft: Double
        let afterZoomOutZoom: Double
        let settledLeft: Double
        let settledZoom: Double
        let expectedLeft: Double
      }
      let metrics = try await page.evaluate(#"""
        (async () => {
          const pane = document.querySelector('.artifact-markup');
          const layer = pane.querySelector('[data-layer="rendering"]');
          const frame = () => new Promise(r => requestAnimationFrame(r));
          const settle = async () => { for (let i = 0; i < 12; i++) await frame(); };
          const measure = () => {
            const p = pane.getBoundingClientRect();
            const b = layer.getBoundingClientRect();
            return { left: b.x - p.x, zoom: Number(layer.dataset.zoom) };
          };
          await settle();
          const initial = measure();
          const wheel = (dy) => {
            const b = pane.getBoundingClientRect();
            pane.dispatchEvent(new WheelEvent('wheel', {
              deltaY: dy, clientX: b.x + b.width / 2, clientY: b.y + b.height / 2, bubbles: true, cancelable: true
            }));
          };
          // Zoom deep in so classic 15px scrollbars appear on both axes.
          for (let i = 0; i < 10; i++) { wheel(-60); await frame(); }
          await settle();
          // Zoom all the way back out to fit, then sample immediately and after settle.
          for (let i = 0; i < 25; i++) { wheel(60); await frame(); }
          await frame();
          const afterZoomOut = measure();
          await settle();
          const settled = measure();
          const naturalWidth = layer.getBoundingClientRect().width / settled.zoom;
          const expectedWidth = Math.floor(naturalWidth * settled.zoom);
          const expectedLeft = Math.floor((500 - expectedWidth) / 2);
          return {
            initialLeft: initial.left,
            initialZoom: initial.zoom,
            afterZoomOutLeft: afterZoomOut.left,
            afterZoomOutZoom: afterZoomOut.zoom,
            settledLeft: settled.left,
            settledZoom: settled.zoom,
            expectedLeft
          };
        })()
        """#, as: Metrics.self)
      #expect(abs(metrics.initialLeft - metrics.expectedLeft) <= 1.0, "initial fit centers in scrollbar-free pane: \(metrics)")
      #expect(abs(metrics.afterZoomOutLeft - metrics.settledLeft) <= 0.5, "no horizontal jump after zoom-out to fit: \(metrics)")
      #expect(abs(metrics.afterZoomOutZoom - metrics.settledZoom) <= 0.001, "no scale jump after zoom-out to fit: \(metrics)")
      #expect(abs(metrics.settledLeft - metrics.expectedLeft) <= 1.0, "zoom-out fit matches scrollbar-free center: \(metrics)")
      try await page.expectNoErrors()
    }
  }
}
