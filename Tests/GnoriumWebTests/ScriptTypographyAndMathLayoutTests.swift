import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Verifies emitted `layout-view.css` script typography cascade order and MathML
/// horizontal writing-mode isolation in headless Chrome without requiring a live
/// server or database. Build with `make styles` in `gnorium-web` first.
@Suite("Script typography and MathML layout", .serialized)
struct ScriptTypographyAndMathLayoutTests {
  struct ComputedTypography: Decodable, Sendable {
    let fontSans: String
    let fontMono: String
    let minLeading: String
    let lineHeightPx: Double
  }

  static func html(_ body: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let file = root.appendingPathComponent("gnorium-web/Public/style-sheets/layout-view.css")
    guard let css = try? String(contentsOf: file, encoding: .utf8) else {
      try Test.cancel("Build gnorium-web's stylesheets with make styles first (layout-view.css)")
    }
    return """
      <!doctype html><html lang="en"><head><meta charset="utf-8"><link rel="icon" href="data:,">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <style>\(css)</style>
      <style>
        body { margin: 0; padding: 16px; font-size: 16px; }
        .tight-parent { font-size: 16px; line-height: 1.25; }
        .vertical-rl { writing-mode: vertical-rl; }
        .vertical-lr { writing-mode: vertical-lr; }
      </style>
      </head><body>\(body)
      <script>
      window.readTypo = (id) => {
        const el = document.getElementById(id);
        const s = getComputedStyle(el);
        return {
          fontSans: s.getPropertyValue('--typography-font-sans').trim(),
          fontMono: s.getPropertyValue('--typography-font-mono').trim(),
          minLeading: s.getPropertyValue('--script-min-leading').trim(),
          lineHeightPx: parseFloat(s.lineHeight),
        };
      };
      </script></body></html>
      """
  }

  @Test
  func explicitScriptSubtagsOverrideLanguageDefaultsAndMathStaysHorizontal() async throws {
    let body = """
      <div class="tight-parent">
        <p id="ur-default" lang="ur">اردو</p>
        <p id="ur-arab" lang="ur-Arab">اردو</p>
        <p id="hi-arab" lang="hi-Arab">ہندی</p>
        <p id="sa-arab" lang="sa-Arab">संस्कृतम्</p>
        <p id="zh-jpan" lang="zh-Jpan">漢字</p>
        <p id="fa-aran" lang="fa-Aran">فارسی</p>
        <p id="ur-latn" lang="ur-Latn">Urdu</p>
      </div>
      <div class="vertical-rl" lang="zh-Hant">
        <math id="math-rl"><mrow><mi>x</mi><mo>+</mo><mn>1</mn></mrow></math>
      </div>
      <div class="vertical-lr" lang="mnc">
        <math id="math-lr"><mrow><mi>a</mi><mo>=</mo><mi>b</mi></mrow></math>
      </div>
      """
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(try Self.html(body).utf8))
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(
      baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: 1000, height: 800)) { page in
      try await page.goto("/")

      let urDefault = try await page.evaluate("window.readTypo('ur-default')", as: ComputedTypography.self)
      #expect(urDefault.fontSans.contains("Noto Nastaliq Urdu"))
      #expect(urDefault.minLeading == "2.4")
      #expect(abs(urDefault.lineHeightPx - 38.4) < 0.5)

      let urArab = try await page.evaluate("window.readTypo('ur-arab')", as: ComputedTypography.self)
      #expect(urArab.fontSans.contains("Noto Naskh Arabic"))
      #expect(!urArab.fontSans.contains("Noto Nastaliq Urdu"))
      #expect(urArab.minLeading == "1.85")
      #expect(abs(urArab.lineHeightPx - 29.6) < 0.5)

      let hiArab = try await page.evaluate("window.readTypo('hi-arab')", as: ComputedTypography.self)
      #expect(hiArab.fontSans.contains("Noto Naskh Arabic"))
      #expect(!hiArab.fontSans.contains("Noto Serif Devanagari"))

      let saArab = try await page.evaluate("window.readTypo('sa-arab')", as: ComputedTypography.self)
      #expect(saArab.fontSans.contains("Noto Naskh Arabic"))
      #expect(!saArab.fontSans.contains("Noto Serif Devanagari"))

      let zhJpan = try await page.evaluate("window.readTypo('zh-jpan')", as: ComputedTypography.self)
      #expect(zhJpan.fontSans.contains("Noto Serif CJK JP"))
      #expect(!zhJpan.fontSans.contains("Noto Serif CJK SC"))
      #expect(zhJpan.fontMono.contains("Noto Sans Mono CJK JP"))

      let faAran = try await page.evaluate("window.readTypo('fa-aran')", as: ComputedTypography.self)
      #expect(faAran.fontSans.contains("Noto Nastaliq Urdu"))
      #expect(faAran.minLeading == "2.4")
      #expect(abs(faAran.lineHeightPx - 38.4) < 0.5)

      let urLatn = try await page.evaluate("window.readTypo('ur-latn')", as: ComputedTypography.self)
      #expect(!urLatn.fontSans.contains("Noto Nastaliq Urdu"))
      #expect(!urLatn.fontSans.contains("Noto Naskh Arabic"))
      #expect(urLatn.minLeading == "1")
      #expect(abs(urLatn.lineHeightPx - 20.0) < 0.5)

      let mathRL = page.locator("#math-rl")
      let mathLR = page.locator("#math-lr")
      try await expect(mathRL).toHaveCSS("writing-mode", "horizontal-tb")
      try await expect(mathLR).toHaveCSS("writing-mode", "horizontal-tb")
      let mathFont = try await mathRL.evaluate("el => getComputedStyle(el).fontFamily").string ?? ""
      #expect(mathFont.contains("Noto Sans Math"))
    }
  }
}
