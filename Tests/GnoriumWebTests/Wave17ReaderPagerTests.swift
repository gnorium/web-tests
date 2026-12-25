import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Wave 17 WP-17H browser tests for Audit #21 Findings #4, #19, and #20:
/// - Strict reader page input rejects pasted non-integer formats (`1.5`, `-2`,
///   `1e2`, `+3`, `12a`, `0`) and snaps back to the current page.
/// - Reader page-number box starts sized to the initial page digits (not
///   `"—".utf8.count == 3`) and dynamically grows `--page-box-width` and `size`
///   when an asynchronously loaded 1,000+ or 10,000+ page manifest arrives on
///   both desktop and phone viewports.
/// - URL-mode `PaginationHydration` honors `data-page-param`, strips configured
///   `data-page-strip` query keys, and replaces the fragment from
///   `data-page-fragment`.
@Suite("Wave 17 reader pager", .serialized)
struct Wave17ReaderPagerTests {
  struct ViewportCase: Sendable, CustomStringConvertible {
    let name: String
    let viewport: Viewport
    let totalPages: Int
    let expectedDigits: Int
    let targetPage: Int
    var description: String { name }
  }

  static let growthCases: [ViewportCase] = [
    ViewportCase(name: "desktop-1200", viewport: .desktop, totalPages: 1200, expectedDigits: 4, targetPage: 1000),
    ViewportCase(name: "phone-12000", viewport: .phone, totalPages: 12000, expectedDigits: 5, targetPage: 10000),
  ]

  private static func clientAssets() throws -> (assets: URL, wasm: URL, css: String) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let wasm = ProcessInfo.processInfo.environment["ARTIFACT_TEST_WASM"]
      .map { URL(fileURLWithPath: $0) } ?? assets.appendingPathComponent("client.wasm")
    guard FileManager.default.fileExists(atPath: wasm.path),
      FileManager.default.fileExists(atPath: assets.appendingPathComponent("loader.js").path)
    else { try Test.cancel("Build gnorium-web's local client assets with make client first") }
    let css = try ["layout-view.css", "button-view.css", "pagination-view.css", "artifact-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    return (assets, wasm, css)
  }

  private static func manifestJSON(count: Int) -> Data {
    var parts: [String] = []
    parts.reserveCapacity(count)
    for index in 1...count {
      parts.append(#"{"id":"/svc/\#(index)","w":1000,"h":1400,"l":"\#(index)"}"#)
    }
    return Data((#"{"canvases":["# + parts.joined(separator: ",") + "]}").utf8)
  }

  private static func readerHTML(css: String, gateManifest: Bool) -> String {
    let gateScript = gateManifest
      ? """
        <script>
        window.__manifestGate = new Promise((resolve) => { window.__releaseManifest = resolve; });
        const origFetch = window.fetch.bind(window);
        window.fetch = async (url, ...rest) => {
          if (String(url).includes('/manifest')) await window.__manifestGate;
          return origFetch(url, ...rest);
        };
        </script>
        """
      : ""
    return """
      <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
      <link rel="icon" href="data:,"><style>
      \(css)
      body { margin: 0; padding: 16px; }
      </style>\(gateScript)</head><body>
      <div class="artifact-view" data-manifest-url="/manifest" data-canvas-shown="false" data-canvas-confirmed="true" data-pages-known="false" data-windowed="false" data-page-count="0">
        <div class="artifact-object"></div>
        <div class="artifact-footer">
          <div class="artifact-footer-layout">
            <div class="artifact-footer-end">
              <section class="pagination-view pagination-size-medium artifact-page-nav" data-size="medium" data-index="1" data-count="1" data-pager-kind="artifact" data-page-param="page" aria-label="Pages">
                <div class="pagination-previous-container">
                  <button type="button" class="button-view pagination-prev pagination-disabled" disabled aria-label="Previous page"></button>
                </div>
                <div class="pagination-indicator">
                  <input type="number" value="1" class="page-box" min="1" max="1" aria-label="Page number" style="--page-box-width: calc(1ch + var(--spacing-8) * 2 + var(--border-width-base) * 2)" size="1">
                  <span class="pagination-term">of</span>
                  <span class="pagination-total">—</span>
                </div>
                <div class="pagination-next-container">
                  <button type="button" class="button-view pagination-next pagination-disabled" disabled aria-label="Next page"></button>
                </div>
              </section>
            </div>
          </div>
        </div>
      </div>
      <script src="/loader.js"></script></body></html>
      """
  }

  @Test
  func readerPageInputRejectsPastedInvalidNumericFormatsAndSnapsBack() async throws {
    let (assets, wasm, css) = try Self.clientAssets()
    let html = Self.readerHTML(css: css, gateManifest: false)
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/manifest": .init(contentType: "application/json", body: Self.manifestJSON(count: 1200)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: wasm)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(15))
    try await withPage(.chrome, config, viewport: .desktop) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".artifact-page-nav .pagination-total")).toHaveText("1200")

      // Navigate to page 42 first so snapping back to a non-1 page is verified.
      let box = page.locator(".artifact-page-nav .page-box")
      try await box.fill("42")
      try await box.press("Enter")
      try await expect(box).toHaveValue("42")

      // Browser-accepted non-integer formats (1.5, -2, 1e2) must be rejected by
      // WASM ArtifactPageInput.parse rather than stripped to 15, 2, or 12.
      for invalid in ["1.5", "-2", "1e2", "0"] {
        let held = try await page.evaluate(
          """
          (() => {
            const input = document.querySelector('.artifact-page-nav .page-box');
            input.focus();
            input.value = '\(invalid)';
            return input.value;
          })()
          """, as: String.self)
        #expect(held == invalid, "number input should hold raw \(invalid) before commit")
        try await box.press("Enter")
        try await expect(box).toHaveValue("42")
      }

      // Blur commit also rejects invalid pasted input and snaps back.
      for invalid in ["1.5", "-2", "1e2", "+3", "12a"] {
        _ = try await page.evaluate(
          """
          (() => {
            const input = document.querySelector('.artifact-page-nav .page-box');
            input.focus();
            input.value = '\(invalid)';
            input.blur();
            return true;
          })()
          """, as: Bool.self)
        try await expect(box).toHaveValue("42")
      }

      // Valid integer navigation and upper-bound clamping still work.
      try await box.fill("1000")
      try await box.press("Enter")
      try await expect(box).toHaveValue("1000")

      try await box.fill("99999")
      try await box.press("Enter")
      try await expect(box).toHaveValue("1200")
      try await page.expectNoErrors()
    }
  }

  @Test(arguments: Wave17ReaderPagerTests.growthCases)
  func readerPageBoxWidthGrowsDynamicallyWhenLargeManifestArrives(testCase: ViewportCase) async throws {
    let (assets, wasm, css) = try Self.clientAssets()
    let html = Self.readerHTML(css: css, gateManifest: true)
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/manifest": .init(contentType: "application/json", body: Self.manifestJSON(count: testCase.totalPages)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: wasm)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(15))
    try await withPage(.chrome, config, viewport: testCase.viewport) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".artifact-page-nav .pagination-total")).toHaveText("—")

      struct BoxMetrics: Decodable {
        let sizeAttr: String
        let widthVar: String
        let width: Double
        let scrollWidth: Int
        let clientWidth: Int
      }
      let readMetrics = """
        (() => {
          const input = document.querySelector('.artifact-page-nav .page-box');
          return {
            sizeAttr: input.getAttribute('size') || '',
            widthVar: input.style.getPropertyValue('--page-box-width').trim(),
            width: input.getBoundingClientRect().width,
            scrollWidth: input.scrollWidth,
            clientWidth: input.clientWidth
          };
        })()
        """

      let before = try await page.evaluate(readMetrics, as: BoxMetrics.self)
      #expect(before.sizeAttr == "1")
      #expect(before.widthVar.contains("1ch"))

      // Deliver the 1,200- or 12,000-page manifest asynchronously.
      _ = try await page.evaluate("window.__releaseManifest(); true", as: Bool.self)
      try await expect(page.locator(".artifact-page-nav .pagination-total")).toHaveText("\(testCase.totalPages)")

      let box = page.locator(".artifact-page-nav .page-box")
      try await box.fill("\(testCase.targetPage)")
      try await box.press("Enter")
      try await expect(box).toHaveValue("\(testCase.targetPage)")

      let after = try await page.evaluate(readMetrics, as: BoxMetrics.self)
      #expect(after.sizeAttr == "\(testCase.expectedDigits)")
      #expect(after.widthVar.contains("\(testCase.expectedDigits)ch"), "expected \(testCase.expectedDigits)ch in \(after.widthVar)")
      #expect(after.width > before.width + 10, "expected box width to grow: \(before.width) -> \(after.width)")
      #expect(
        after.scrollWidth <= after.clientWidth + 1,
        "page \(testCase.targetPage) clipped or scrolled internally: scrollWidth=\(after.scrollWidth) clientWidth=\(after.clientWidth)")
      try await page.expectNoErrors()
    }
  }

  @Test
  func urlModePagerHonorsCustomParamStripsSupersededKeysAndSetsFragment() async throws {
    let (assets, wasm, css) = try Self.clientAssets()
    let html = """
      <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
      <link rel="icon" href="data:,"><style>\(css)</style></head><body>
      <section class="pagination-view pagination-size-normal" data-size="normal" data-index="2" data-count="5" data-pager-kind="" data-page-param="locutions" data-page-strip="locate" data-page-fragment="locutions" aria-label="Locutions pages">
        <div class="pagination-indicator">
          <input type="number" value="2" class="page-box" min="1" max="5" aria-label="Page number" style="--page-box-width: calc(1ch + var(--spacing-8) * 2 + var(--border-width-base) * 2 + var(--spacing-4))" size="1">
          <span class="pagination-total">of 5</span>
        </div>
      </section>
      <script src="/loader.js"></script></body></html>
      """
    let server = try await FixtureServer(files: [
      "/threads/1": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: wasm)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(15))
    try await withPage(.chrome, config, viewport: .desktop) { page in
      try await page.goto("/threads/1?locate=stale-id&filter=open#old")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      let box = page.locator(".pagination-view .page-box")
      try await box.fill("1")
      try await box.press("Enter")
      try await expect(page).toHaveURL(server.baseURL + "/threads/1?filter=open&locutions=1#locutions")
      try await page.expectNoErrors()
    }
  }
}
