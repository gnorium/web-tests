import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A testament's reader has no title in its header (user, 2026-10-09): on a
/// biblio page the title is already the page's heading or its node's
/// description. The header names the page on screen at its start, by the
/// manifest's canvas label, else its place in the sequence (1, 2, 3):
/// never the markup's own `pb n`; Find and the image switch take its
/// end. Raw sits at the footer's start, the bottom left of the box, as
/// Raw does on every box (user, 2026-10-10), the pager and fullscreen at
/// its end. Each bar one row 40 tall with its 1 border, each control
/// small (32). Raw and Find need a markup, the image switch both a
/// markup and a page image (user, 2026-10-09): the testament's manifest is served here
/// (`FixtureServer`), one image labeled "p1". On every reader—a Disputorium object's, the record page's
/// and an overture's alike. A throwaway admin owns a scratch work with a
/// permitted testament, made by SQL and removed after.
@Suite("Reader header", .serialized)
struct ReaderHeaderTests {
  static let manifestPath = "/reader-header-manifest.json"
  /// The fixture manifest's one canvas (`FixtureServer.manifests`).
  static let service = "\(manifestPath)/page-1"
  /// Its page's `n` is no image label: the footer must not show it.
  static let tei = """
    <TEI><text><body><pb n="iv" facs="\(service)/full/1300,/0/default.jpg"/>\
    <p><s><w>The</w> <w>title</w> <w>page</w><pc>.</pc></s></p>\
    </body></text></TEI>
    """

  struct Header: Decodable {
    /// Any title left in the header.
    let titles: Int
    let raw: Bool
    /// Raw at the footer's start, the label at the header's start.
    let rawAtFooterStart: Bool
    let labelAtHeaderStart: Bool
    let find: Bool
    let image: Bool
    /// The header's height, its border with it.
    let height: Double
    /// The tallest control in the header's row.
    let control: Double
    let label: String
    /// Every icon-only control's icon in the header and the footer, by its
    /// longer edge: on par with the bars' 16px text, each is 16.
    let icons: [Double]
    let total: String
    let zoom: Int
  }

  static func header(_ page: Page) async throws -> Header {
    try await page.evaluate(
      """
      (() => {
        const view = document.querySelector('.artifact-view')
        const row = view.querySelector('.artifact-header-row')
        const footer = view.querySelector(':scope > footer')
        const controls = [...row.querySelectorAll('button')].filter((b) => b.offsetParent)
        const raw = footer.querySelector('.artifact-xml-toggle button')
        const label = row.querySelector('.artifact-canvas-label')
        const atStart = (el, bar) => !!el && Math.abs(el.getBoundingClientRect().left - (bar.getBoundingClientRect().left + parseFloat(getComputedStyle(bar).paddingLeft))) < 2
        return {
          titles: view.querySelectorAll('#artifact-title, .artifact-title-block, .edge-fade-sheet-view').length,
          raw: !!raw?.offsetParent && !row.querySelector('.artifact-xml-toggle'),
          rawAtFooterStart: atStart(raw?.closest('.artifact-footer-start'), footer),
          labelAtHeaderStart: atStart(label, row) && !footer.querySelector('.artifact-canvas-label'),
          find: !!row.querySelector('.testament-find-button button')?.offsetParent,
          image: !!row.querySelector('.artifact-canvas-toggle button')?.offsetParent,
          height: view.querySelector(':scope > header').getBoundingClientRect().height,
          control: Math.max(0, ...controls.map((b) => b.getBoundingClientRect().height)),
          label: label.textContent.trim(),
          icons: [...view.querySelectorAll(':scope > header button svg, :scope > footer button svg')]
            .filter((svg) => svg.getBoundingClientRect().width > 0)
            .map((svg) => { const r = svg.getBoundingClientRect(); return Math.round(Math.max(r.width, r.height) * 10) / 10 }),
          total: view.querySelector('.artifact-page-nav .pagination-total').textContent.trim(),
          zoom: view.querySelectorAll('.artifact-zoom-controls, #artifact-zoom-controls').length,
        }
      })()
      """, as: Header.self)
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func theHeaderHoldsTheControlsAndNoTitle(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let fixture = try await FixtureServer.manifest(at: Self.manifestPath)
    defer { fixture.stop() }
    let sourceURL = fixture.baseURL + Self.manifestPath
    var testament: ScratchTestament?
    func clean() async throws {
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.tei, sourceURL: sourceURL)
      testament = scratch
      let work = scratch.reading.work
      // The record's versions name the served manifest too.
      _ = try TestAdmin.query(
        """
        UPDATE biblio_record_vignettes SET metadata_json = jsonb_set(metadata_json::jsonb, '{sourceUrl}', '"\(sourceURL)"')::text
          WHERE biblio_record_id = '\(work.recordID)';
        """)
      let viewport = layout.viewport(for: engine)
      let folder = ProcessInfo.processInfo.environment["READER_HEADER_SCREENSHOTS"]
      let width = layout == .phone ? 375 : 1400
      func shoot(_ page: Page, _ name: String) async throws {
        guard let folder else { return }
        _ = try await page.evaluate(
          "(() => { document.querySelector('.artifact-view').scrollIntoView({ block: 'start' }); return true })()")
        try await page.screenshot(
          to: URL(fileURLWithPath: folder).appendingPathComponent("reader-\(name)-\(width).png"))
      }
      // A medium control as drawn here (a step down under the phone step),
      // its icon its type's size, and the header its control and its 17
      // (user, 2026-10-12): read off the tokens, never a number per layout.
      func check(_ header: Header, _ place: String, control: Double, icon: Double) {
        #expect(header.titles == 0, "\(place): the header still has a title")
        #expect(header.raw, "\(place): no Raw switch in the footer")
        #expect(header.rawAtFooterStart, "\(place): Raw is not at the footer's start")
        #expect(header.labelAtHeaderStart, "\(place): the page's label is not at the header's start")
        #expect(header.find, "\(place): no Find button")
        #expect(header.image, "\(place): no image switch")
        #expect(abs(header.height - (control + 17)) < 0.5, "\(place): the header is \(header.height) tall, not \(control + 17)")
        #expect(abs(header.control - control) < 0.5, "\(place): a control is \(header.control) tall, not \(control)")
        // The manifest's canvas label, never the page's pb n.
        #expect(header.label == "p1", "\(place): the footer names the page \(header.label)")
        #expect(!header.icons.isEmpty && header.icons.allSatisfy { abs($0 - icon) < 0.5 }, "\(place): icons \(header.icons), not \(icon)")
        #expect(header.total == "1", "\(place): the pager's total is \(header.total)")
        #expect(header.zoom == 0, "\(place): an empty zoom slot is drawn")
      }
      try await withPage(engine, gnorium, viewport: viewport) { page in
        // As the server draws it, before any manifest is read: the pager
        // counts the markup's pages, never "of —".
        try await page.openHydrated(scratch.reading.path)
        let px = { (length: String) in Double(length.replacingOccurrences(of: "px", with: "")) ?? 0 }
        let control = px(try await page.controlHeight("medium"))
        let icon = px(try await page.controlIconSize())
        let served = try await page.evaluate(
          """
          (async () => {
            const html = await (await fetch(location.href)).text()
            const doc = new DOMParser().parseFromString(html, 'text/html')
            return doc.querySelector('.artifact-view .artifact-page-nav .pagination-total').textContent.trim()
          })()
          """)
        #expect(served == .string("1"), "the served pager's total is \(served), not the markup's 1 page")

        // A Disputorium object's reader.
        try await expect(page.locator(".artifact-view .artifact-header-row").first).toBeVisible()
        try await expect(page.locator(".artifact-view .artifact-canvas-label").first).toHaveText("p1")
        check(try await Self.header(page), "madrigal", control: control, icon: icon)
        try await shoot(page, "madrigal")
        try await page.expectArtifactsUnclipped()

        // The record page's reader, fetched into its row.
        try await page.openHydrated(work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        try await expect(page.locator(".artifact-view .artifact-canvas-label").first).toHaveText("p1")
        check(try await Self.header(page), "record page", control: control, icon: icon)
        try await shoot(page, "record")
        try await page.expectArtifactsUnclipped()

        // The overture's reader: the work's testament, its markup the
        // newest its line has made.
        try await page.openHydrated("/mission-control/overtures/bibliographic/\(work.overtureID)")
        try await expect(page.locator(".artifact-view .artifact-header-row").first).toBeVisible()
        try await expect(page.locator(".artifact-view .artifact-canvas-label").first).toHaveText("p1")
        check(try await Self.header(page), "overture", control: control, icon: icon)
        try await shoot(page, "overture")
        try await page.expectArtifactsUnclipped()

        // No page image (a source no manifest answers for): Raw and Find,
        // which need the markup, and no image switch, which needs a
        // image; the page named by the label printed on it (its pb n, "iv":
        // no canvas labels, and its one page has one).
        _ = try TestAdmin.query(
          """
          UPDATE biblio_record_vignettes SET metadata_json = jsonb_set(metadata_json::jsonb, '{sourceUrl}', '"https://example.org/web-tests-none"')::text
            WHERE biblio_record_id = '\(work.recordID)';
          """)
        try await page.openHydrated(work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        try await expect(page.locator(".artifact-view .artifact-canvas-label").first).toHaveText("iv")
        let bare = try await Self.header(page)
        #expect(bare.raw && bare.find, "no page image: Raw and Find need only the markup")
        #expect(bare.rawAtFooterStart && bare.labelAtHeaderStart, "no page image: the bars still hold their places")
        #expect(!bare.image, "no page image, yet an image switch")
      }
      try await clean()
    } catch {
      try? await clean()
      throw error
    }
  }
}
