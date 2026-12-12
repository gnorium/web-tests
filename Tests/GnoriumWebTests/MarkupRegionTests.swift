import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A region's coordinates seen on the image while its markup is read or
/// edited in Raw (user, 2026-10-10): with the caret in a `bbox="x y w h"`
/// (the 0–1000 space over the whole image) on the Revise page, or the
/// pointer on an element whose `facs="#…"` names a zone in a read-only Raw,
/// the image pane draws the rectangle over the image, scaled to it; it
/// follows the value as it is typed and goes when the caret or the pointer
/// leaves. The witness's pages served on this machine
/// (`FixtureServer.threePageManifest`, 800 × 1100). Chrome, desktop.
@Suite("Markup regions", .serialized)
struct MarkupRegionTests {
  /// Where the image on screen draws its region, against where the box
  /// (0–1000) falls on the image as displayed, with its dimmed backdrop and
  /// the 0–1000 grid laid over the image (its 500 line at the image's
  /// midpoint), its lines' layer naming its levels (`data-levels`, on the
  /// layer over the part of the image the viewport shows since 2026-10-28):
  /// "none" when there is no region and no grid, "ok" within a pixel, else
  /// what is wrong.
  static let regionScript = """
    (box) => {
      const canvas = document.querySelector(".artifact-view .frame-view[data-active='true']");
      const shown = (el) => !!el && !el.hidden && getComputedStyle(el).display !== 'none';
      const region = canvas && canvas.querySelector('.frame-region');
      const dim = canvas && canvas.querySelector('.frame-region-dim');
      const grid = canvas && canvas.querySelector('.frame-grid');
      const lines = canvas && canvas.querySelector('.frame-grid-lines');
      if (!shown(region)) return shown(grid) || shown(lines) || shown(dim) ? 'grid or dim without a region' : 'none';
      if (!shown(dim)) return 'no dim';
      if (!shown(grid)) return 'no grid';
      if (!shown(lines)) return 'no grid lines';
      const image = canvas.querySelector('.frame-tile-compositor').getBoundingClientRect();
      const g = grid.getBoundingClientRect();
      const midpoint = g.left + g.width * 500 / 1000;
      if ([g.left - image.left, g.top - image.top, g.width - image.width, g.height - image.height,
        midpoint - (image.left + image.width / 2)].some((d) => Math.abs(d) > 1)) return 'grid off the image';
      if (!(lines.dataset.levels || '').split(' ').includes('100')) return 'no 100 lines: ' + lines.dataset.levels;
      const r = region.getBoundingClientRect();
      const want = [image.left + box[0] / 1000 * image.width, image.top + box[1] / 1000 * image.height,
        box[2] / 1000 * image.width, box[3] / 1000 * image.height];
      const got = [r.left, r.top, r.width, r.height];
      return want.every((w, i) => Math.abs(w - got[i]) <= 1) ? 'ok' : JSON.stringify({ want, got });
    }
    """

  /// A point of the image (0–1000) on screen.
  static func screenPoint(_ page: Page, _ x: Double, _ y: Double) async throws -> (x: Double, y: Double) {
    let at = (try await page.evaluate(
      """
      (() => {
        const image = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-tile-compositor")
          .getBoundingClientRect();
        return (image.left + \(x) / 1000 * image.width) + ',' + (image.top + \(y) / 1000 * image.height);
      })()
      """, as: String.self)).split(separator: ",").compactMap { Double($0) }
    return (at[0], at[1])
  }

  /// The editor's text.
  static let editorText =
    "document.querySelector(\".tei-page[data-active='true'] .tei-page-edit .code-code\").textContent"

  static func expectEditor(_ page: Page, contains needle: String, _ comment: Comment) async throws {
    var last = ""
    for _ in 0..<40 {
      last = try await page.evaluate(editorText, as: String.self)
      if last.contains(needle) { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("\(comment.rawValue): \(last)")
  }

  /// The caret put in the editor's code, just after the first occurrence
  /// of `needle` (or `offset` bytes into it).
  static func caretScript(_ needle: String, offset: Int? = nil) -> String {
    """
    (() => {
      const code = document.querySelector(".tei-page[data-active='true'] .tei-page-edit .code-code");
      const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT);
      code.focus();
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const at = node.data.indexOf(\(String(reflecting: needle)));
        if (at < 0) continue;
        getSelection().collapse(node, at + \(offset.map(String.init) ?? "\(needle.utf16.count)"));
        return true;
      }
      return false;
    })()
    """
  }

  static func region(_ page: Page, _ box: [Int]) async throws -> String {
    try await page.evaluate("(\(regionScript))([\(box.map(String.init).joined(separator: ","))])", as: String.self)
  }

  /// Polls for a region state, the drawing following the caret a frame
  /// or two behind it.
  static func expectRegion(_ page: Page, _ box: [Int], _ want: String, _ comment: Comment) async throws {
    var last = ""
    for _ in 0..<40 {
      last = try await region(page, box)
      if last == want { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("\(comment.rawValue): \(last)")
  }

  static func showImage(_ page: Page) async throws {
    let viewer = page.locator(".artifact-view").first
    try await expect(viewer).toHaveAttribute("data-artifact-hydrated", "true")
    if try await viewer.getAttribute("data-canvas-shown") != "true" {
      try await viewer.locator(".artifact-canvas-toggle button").click()
    }
    try await expect(viewer).toHaveAttribute("data-canvas-shown", "true")
    try await expect(viewer.locator(".frame-view[data-active='true'] .frame-tile-image").first).toBeAttached()
    try await page.locator(".artifact-xml-toggle").first.click()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func theCaretInABboxDrawsItsRegionOnTheImage(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      _ = try TestAdmin.query(
        #"""
        UPDATE bibliographic_madrigals SET
          metadata_json = (metadata_json::jsonb || '{"provider":"folger_shakespeare_library"}'::jsonb)::text,
          proposed_content_json = '{"teiXml":"<TEI><text><body><pb n=\"1\" facs=\"\#(fixture.baseURL)/page-1/full/1300,/0/default.jpg\"/><p>Before</p><figure type=\"illustration\" bbox=\"120 340 760 380\"><figDesc>Woodcut.</figDesc></figure><p>After</p></body></text></TEI>"}'
        WHERE id = '\#(commit.madrigalID)'
        """#)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(commit.madrigalPath)/revise")
        try await Self.showImage(page)
        try await expect(page.locator(".tei-page-edit .code-code").first).toBeVisible()
        try await Self.expectRegion(page, [120, 340, 760, 380], "none", "No region before the caret is in one")

        // Inside the value: its rectangle, scaled to the image.
        #expect(try await page.evaluate(Self.caretScript("bbox=\"120 3"), as: Bool.self))
        try await Self.expectRegion(page, [120, 340, 760, 380], "ok", "The caret in the bbox draws it")

        // Typed over, it follows the value; a partial value draws nothing.
        #expect(try await page.evaluate(Self.caretScript("340 760", offset: 4), as: Bool.self))
        for _ in 0..<3 { try await page.keyboard.press("Delete") }
        try await Self.expectRegion(page, [120, 340, 760, 380], "none", "A partial bbox draws nothing")
        try await page.keyboard.insertText("500")
        try await Self.expectRegion(page, [120, 340, 500, 380], "ok", "The edited bbox redraws it")

        // In the figure's content, the figure's region; outside it, none.
        #expect(try await page.evaluate(Self.caretScript("Woodcut"), as: Bool.self))
        try await Self.expectRegion(page, [120, 340, 500, 380], "ok", "On the figure's content")
        #expect(try await page.evaluate(Self.caretScript("After"), as: Bool.self))
        try await Self.expectRegion(page, [120, 340, 500, 380], "none", "The caret left the figure")

        // Edited on the image: its bottom-right handle dragged to (800,
        // 900) writes the whole numbers into the bbox, the box following;
        // one undo takes the drag back whole.
        #expect(try await page.evaluate(Self.caretScript("bbox=\"120 3"), as: Bool.self))
        try await Self.expectRegion(page, [120, 340, 500, 380], "ok", "The caret back in the bbox")
        try await expect(page.locator(".frame-view[data-active='true'] .frame-crop-handle")).toHaveCount(4)
        let corner = try await Self.screenPoint(page, 620, 720)
        let target = try await Self.screenPoint(page, 800, 900)
        try await page.mouse.move(x: corner.x, y: corner.y)
        try await page.mouse.down(x: corner.x, y: corner.y)
        for step in 1...5 {
          let t = Double(step) / 5
          try await page.mouse.move(x: corner.x + (target.x - corner.x) * t, y: corner.y + (target.y - corner.y) * t)
        }
        // Whole numbers within one unit of (680, 560): where a screen pixel
        // falls in the 0–1000 space rounds by the image's fitted scale.
        func dragged() async throws -> (Int, Int)? {
          let text = try await page.evaluate(Self.editorText, as: String.self)
          guard let match = text.firstMatch(of: /bbox="120 340 (\d+) (\d+)"/),
            let width = Int(match.1), let height = Int(match.2),
            abs(width - 680) <= 1, abs(height - 560) <= 1
          else { return nil }
          return (width, height)
        }
        var live: (Int, Int)?
        for _ in 0..<40 where live == nil {
          live = try await dragged()
          if live == nil { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(live != nil, "Written live as it is dragged")
        try await page.mouse.up(x: target.x, y: target.y)
        let end = try await dragged()
        let (width, height) = try #require(end, "The drag's end written")
        try await Self.expectRegion(page, [120, 340, width, height], "ok", "The box follows the drag")
        let posted = try await page.evaluate(
          "document.querySelector(\".tei-page[data-active='true'] .tei-page-edit textarea\").value",
          as: String.self)
        #expect(posted.contains("bbox=\"120 340 \(width) \(height)\""), "The form posts the dragged value: \(posted)")
        // The editor's own undo (Chrome under automation runs no Cmd+Z).
        _ = try await page.evaluate("document.execCommand('undo')", as: Bool.self)
        try await Self.expectEditor(page, contains: "bbox=\"120 340 500 380\"", "One undo takes the drag back")

        // The arrows, the caret in the value: 1, with Shift 10; Alt resizes.
        #expect(try await page.evaluate(Self.caretScript("bbox=\"120 3"), as: Bool.self))
        try await page.keyboard.press("ArrowRight")
        try await Self.expectEditor(page, contains: "bbox=\"121 340 500 380\"", "ArrowRight nudges x by 1")
        try await page.keyboard.press("Shift+ArrowRight")
        try await Self.expectEditor(page, contains: "bbox=\"131 340 500 380\"", "Shift+ArrowRight nudges x by 10")
        try await page.keyboard.press("Alt+ArrowDown")
        try await Self.expectEditor(page, contains: "bbox=\"131 340 500 381\"", "Alt+ArrowDown grows h by 1")
        try await Self.expectRegion(page, [131, 340, 500, 381], "ok", "The box follows the keys")
      }
    } catch {
      commit.remove()
      try await contributor.remove(after: error)
    }
    commit.remove()
    try await contributor.remove()
  }

  /// A `<zone>` that writes its corners (`ulx uly lrx lry`) is edited on the
  /// image as a bbox is (user, 2026-10-24): the caret on it draws its crop
  /// with four handles, and a drag or an arrow rewrites the four numbers in
  /// the TEI text, the attribute names between them kept. Zones are changed
  /// by editing the text; the server refuses a malformed result.
  @Test(arguments: [BrowserEngine.chrome])
  func aZonesCornersAreEditedOnTheImageAsABboxIs(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      _ = try TestAdmin.query(
        #"""
        UPDATE bibliographic_madrigals SET
          metadata_json = (metadata_json::jsonb || '{"provider":"folger_shakespeare_library"}'::jsonb)::text,
          proposed_content_json = '{"teiXml":"<TEI><facsimile><surface n=\"1\" ulx=\"0\" uly=\"0\" lrx=\"1000\" lry=\"1000\"><zone xml:id=\"p1-z1\" ulx=\"100\" uly=\"200\" lrx=\"600\" lry=\"400\"/></surface></facsimile><text><body><pb n=\"1\" facs=\"\#(fixture.baseURL)/page-1/full/1300,/0/default.jpg\"/><p>Before</p></body></text></TEI>"}'
        WHERE id = '\#(commit.madrigalID)'
        """#)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(commit.madrigalPath)/revise")
        try await Self.showImage(page)
        try await expect(page.locator(".tei-page-edit .code-code").first).toBeVisible()
        // The caret on the zone: its crop, with its four handles.
        #expect(try await page.evaluate(Self.caretScript("ulx=\"10"), as: Bool.self))
        try await Self.expectRegion(page, [100, 200, 500, 200], "ok", "The caret in the zone draws its crop")
        try await expect(page.locator(".frame-view[data-active='true'] .frame-crop-handle")).toHaveCount(4)
        // The arrows rewrite the four numbers, the names between kept.
        try await page.keyboard.press("ArrowRight")
        try await Self.expectEditor(
          page, contains: "ulx=\"101\" uly=\"200\" lrx=\"601\" lry=\"400\"", "ArrowRight moves the zone by 1")
        try await page.keyboard.press("Alt+ArrowDown")
        try await Self.expectEditor(
          page, contains: "ulx=\"101\" uly=\"200\" lrx=\"601\" lry=\"401\"", "Alt+ArrowDown grows it by 1")
        // The crop follows the keys a frame behind the text, as the drawing
        // follows the caret (`expectRegion`). Pressed before it has, the
        // corner the drag holds still is the zone's as it was (100 200),
        // and the drag writes that, never 101.
        try await Self.expectRegion(page, [101, 200, 500, 201], "ok", "The crop follows the keys")
        // Its bottom-right handle dragged: lrx and lry follow.
        #expect(try await page.evaluate(Self.caretScript("ulx=\"10"), as: Bool.self))
        try await Self.expectRegion(page, [101, 200, 500, 201], "ok", "The caret back in the zone")
        try await expect(page.locator(".frame-view[data-active='true'] .frame-crop-handle")).toHaveCount(4)
        // One screen pixel in zone units, across and down: a mouse event's
        // point is whole pixels in Chrome, so the drag lands within one of
        // the target (the image here is about 3 units a pixel across).
        let pixel = (try await page.evaluate(
          "(() => { const b = document.querySelector(\".artifact-view .frame-view[data-active='true'] .frame-tile-compositor\").getBoundingClientRect(); return Math.ceil(1000 / b.width) + ',' + Math.ceil(1000 / b.height); })()",
          as: String.self)).split(separator: ",").compactMap { Int($0) }
        let corner = try await Self.screenPoint(page, 601, 401)
        let target = try await Self.screenPoint(page, 700, 500)
        try await page.mouse.move(x: corner.x, y: corner.y)
        try await page.mouse.down(x: corner.x, y: corner.y)
        for step in 1...5 {
          let t = Double(step) / 5
          try await page.mouse.move(x: corner.x + (target.x - corner.x) * t, y: corner.y + (target.y - corner.y) * t)
        }
        try await page.mouse.up(x: target.x, y: target.y)
        var written: (Int, Int)?
        var zoneTag = ""
        for _ in 0..<40 where written == nil {
          let text = try await page.evaluate(Self.editorText, as: String.self)
          zoneTag = text.firstMatch(of: /<zone[^>]*>/).map { String($0.output) } ?? "no <zone> in the editor"
          if let match = text.firstMatch(of: /ulx="101" uly="200" lrx="(\d+)" lry="(\d+)"/),
            let right = Int(match.1), let bottom = Int(match.2), abs(right - 700) <= pixel[0], abs(bottom - 500) <= pixel[1]
          {
            written = (right, bottom)
          } else {
            try await Task.sleep(for: .milliseconds(50))
          }
        }
        #expect(written != nil, "The drag writes the corners into the TEI text: \(zoneTag)")
        try await page.expectNoErrors()
      }
    } catch {
      commit.remove()
      try await contributor.remove(after: error)
    }
    commit.remove()
    try await contributor.remove()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func thePointerOnAZonesElementInRawDrawsItsRegion(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      _ = try TestAdmin.query(
        #"""
        UPDATE bibliographic_madrigals SET
          metadata_json = (metadata_json::jsonb || '{"provider":"folger_shakespeare_library"}'::jsonb)::text,
          proposed_content_json = '{"teiXml":"<TEI><facsimile><surface n=\"1\" ulx=\"0\" uly=\"0\" lrx=\"1000\" lry=\"1000\"><zone xml:id=\"p1-z1\" ulx=\"100\" uly=\"200\" lrx=\"400\" lry=\"600\"/></surface></facsimile><text><body><pb n=\"1\" facs=\"\#(fixture.baseURL)/page-1/full/1300,/0/default.jpg\"/><p>Before</p><figure type=\"illustration\" facs=\"#p1-z1\"><figDesc>Woodcut.</figDesc></figure><p>After</p></body></text></TEI>"}'
        WHERE id = '\#(commit.madrigalID)'
        """#)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated(commit.madrigalPath)
        try await Self.showImage(page)
        let code = page.locator(".tei-page[data-active='true'] .tei-page-raw .code-code").first
        try await expect(code).toBeVisible()
        _ = try await code.evaluate("e => { e.scrollIntoView({block: 'center'}); return true }")
        // The middle of a word of the code, on screen.
        func point(_ needle: String) async throws -> (x: Double, y: Double) {
          let at = (try await code.evaluate(
            """
            (code) => {
              const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT);
              for (let node = walker.nextNode(); node; node = walker.nextNode()) {
                const index = node.data.indexOf(\(String(reflecting: needle)));
                if (index < 0) continue;
                const range = document.createRange();
                range.setStart(node, index + 1);
                range.setEnd(node, index + 2);
                const r = range.getBoundingClientRect();
                return (r.left + r.width / 2) + ',' + (r.top + r.height / 2);
              }
              return '';
            }
            """
          ).string?.split(separator: ",") ?? []).compactMap { Double($0) }
          try #require(at.count == 2, "\(needle) is in the code")
          return (at[0], at[1])
        }
        let zone = [100, 200, 300, 400]
        try await Self.expectRegion(page, zone, "none", "No region before the pointer is on one")
        let figure = try await point("illustration")
        try await page.mouse.move(x: figure.x, y: figure.y)
        try await Self.expectRegion(page, zone, "ok", "The pointer on the figure draws its zone")
        let after = try await point("After")
        try await page.mouse.move(x: after.x, y: after.y)
        try await Self.expectRegion(page, zone, "none", "The pointer left the figure")
        // The figure's tag where it stands now: the code stays put under the
        // pointer, and the pointer goes back to the tag, wherever a move of
        // the code took it.
        let back = try await point("illustration")
        #expect(
          abs(back.x - figure.x) < 1 && abs(back.y - figure.y) < 1,
          "The code moved under the pointer: the figure's tag from \(figure) to \(back)")
        try await page.mouse.move(x: back.x, y: back.y)
        try await Self.expectRegion(page, zone, "ok", "Back on the figure")
        try await page.mouse.move(x: 2, y: 2)
        try await Self.expectRegion(page, zone, "none", "The pointer left the reader")

        // A selection in the facs keeps it on screen, the pointer elsewhere.
        _ = try await code.evaluate(
          """
          (code) => {
            const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT);
            for (let node = walker.nextNode(); node; node = walker.nextNode()) {
              const at = node.data.indexOf('p1-z1');
              if (at >= 0) { getSelection().setBaseAndExtent(node, at, node, at + 2); return true; }
            }
            return false;
          }
          """)
        try await Self.expectRegion(page, zone, "ok", "A selection in the facs draws its zone")

        // The pointer's place on the image, in the 0–1000 space.
        // A whole screen pixel near (250, 600), and where it falls.
        let near = try await Self.screenPoint(page, 250, 600)
        let spot = (x: near.x.rounded(), y: near.y.rounded())
        let expected = try await page.evaluate(
          """
          (() => {
            const image = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-tile-compositor")
              .getBoundingClientRect();
            return Math.round((\(spot.x) - image.left) / image.width * 1000) + ', '
              + Math.round((\(spot.y) - image.top) / image.height * 1000);
          })()
          """, as: String.self)
        try await page.mouse.move(x: spot.x, y: spot.y)
        let readout = page.locator(".frame-view[data-active='true'] .frame-readout")
        try await expect(readout).toBeVisible()
        // Within one unit of where the screen pixel falls: the readout
        // rounds the pointer's place on the image's own box.
        var shown = ""
        for _ in 0..<40 {
          shown = try await readout.textContent().trimmingCharacters(in: .whitespaces)
          let a = shown.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
          let b = expected.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
          if a.count == 2, b.count == 2, abs(a[0] - b[0]) <= 1, abs(a[1] - b[1]) <= 1 { break }
          shown = "✗ " + shown
          try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!shown.hasPrefix("✗"), "The readout \(shown) is not where the pointer is, \(expected)")

        // Finer levels as the image is enlarged: none of 1 at its fitted size;
        // zoomed in to its actual size (the most it zooms, user 2026-10-12),
        // each level whose units stand 4px apart drawn.
        // The grid's lines, over the part of the image the viewport shows.
        let grid = page.locator(".frame-view[data-active='true'] .frame-grid-lines")
        let fitted = try await grid.getAttribute("data-levels") ?? ""
        #expect(!fitted.split(separator: " ").contains("1") && fitted.hasPrefix("100"), "Fitted levels: \(fitted)")
        _ = try await page.evaluate(
          """
          (() => {
            const vp = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-viewport");
            const r = vp.getBoundingClientRect();
            for (let i = 0; i < 60; i++) vp.dispatchEvent(new WheelEvent('wheel', { deltaY: -40, bubbles: true,
              cancelable: true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }));
            return true;
          })()
          """, as: Bool.self)
        let levels = try await page.evaluate(
          """
          (() => {
            const grid = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-grid-lines");
            const image = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-tile-compositor")
              .getBoundingClientRect();
            const want = [100, 50, 10, 5, 1].filter((u) => Math.min(image.width, image.height) * u / 1000 >= 4);
            return grid.dataset.levels === want.join(' ') ? 'ok' : grid.dataset.levels + ' vs ' + want.join(' ');
          })()
          """, as: String.self)
        #expect(levels == "ok", "Zoomed in, the levels: \(levels)")
        // Fullscreen refits the image; the levels follow its spacing.
        try await page.locator(".artifact-fullscreen-button").first.click()
        try await Task.sleep(for: .milliseconds(400))
        let full = try await page.evaluate(
          """
          (() => {
            const grid = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-grid-lines");
            const image = document.querySelector(".artifact-view .frame-view[data-active='true'] .frame-tile-compositor")
              .getBoundingClientRect();
            const want = [100, 50, 10, 5, 1].filter((u) => Math.min(image.width, image.height) * u / 1000 >= 4);
            return grid.dataset.levels === want.join(' ') ? 'ok' : grid.dataset.levels + ' vs ' + want.join(' ');
          })()
          """, as: String.self)
        #expect(full == "ok", "Fullscreen levels: \(full)")
      }
    } catch {
      commit.remove()
      try await contributor.remove(after: error)
    }
    commit.remove()
    try await contributor.remove()
  }

  /// The Raw editor keeps the browser's undo whole (user, 2026-10-11): a
  /// line broken and joined is undone as typed; its numbers, drawn beside
  /// the text and never in it, follow the lines.
  @Test(arguments: [BrowserEngine.chrome])
  func theEditorsUndoSurvivesALineBroken(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      _ = try TestAdmin.query(
        #"""
        UPDATE bibliographic_madrigals SET
          proposed_content_json = '{"teiXml":"<TEI><text><body><pb n=\"1\" facs=\"\#(fixture.baseURL)/page-1/full/1300,/0/default.jpg\"/>\n<p>Before</p>\n<p>After</p></body></text></TEI>"}'
        WHERE id = '\#(commit.madrigalID)'
        """#)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(commit.madrigalPath)/revise")
        try await page.locator(".artifact-xml-toggle").first.click()
        let code = page.locator(".tei-page-edit .code-code").first
        try await expect(code).toBeVisible()
        let numbers = page.locator(".tei-page-edit .code-gutter-lines > span")
        let text = "(code) => code.textContent"
        let before = try await code.evaluate(text).string ?? ""
        let count = before.components(separatedBy: "\n").count
        try await expect(numbers).toHaveCount(count)
        // The caret after "Before", a line broken there and typed into.
        _ = try await code.evaluate(
          """
          (code) => { const walker = document.createTreeWalker(code, NodeFilter.SHOW_TEXT);
            let node; while ((node = walker.nextNode())) { const i = node.data.indexOf('Before');
              if (i >= 0) { code.focus(); getSelection().collapse(node, i + 6); return true; } } return false; }
          """)
        try await page.keyboard.press("Enter")
        try await page.keyboard.type("x")
        try await expect(numbers).toHaveCount(count + 1)
        #expect((try await code.evaluate(text).string ?? "").contains("Before\nx"))
        // Undone as typed: the letter, then the line break.
        _ = try await page.evaluate("document.execCommand('undo') && document.execCommand('undo')")
        try await expect(numbers).toHaveCount(count)
        #expect(try await code.evaluate(text).string == before)
        #expect(try await page.locator(".tei-page-edit textarea").first.inputValue() == before)
      }
    } catch {
      commit.remove()
      try await contributor.remove(after: error)
    }
    commit.remove()
    try await contributor.remove()
  }
}
