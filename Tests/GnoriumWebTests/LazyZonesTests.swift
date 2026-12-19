import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Windowed read-only testament readers omit `data-scan-layout`,
/// `data-word-zones`, and `data-element-zones` initially (`data-zones-lazy="true"`)
/// and load them on demand via `?part=zones` once Frame (or Overlay) turns on.
@Suite("Lazy scan-layout zones", .serialized)
struct LazyZonesTests {
  static let manifestPath = "/lazy-zones-manifest.json"

  static func tei(service: String) -> String {
    """
    <TEI><teiHeader><encodingDesc><tagsDecl>\
    <rendition xml:id="text-block" scheme="css" selector="text">font-size:40px;inline-size:30em;block-size:40em;margin:4em</rendition>\
    <rendition xml:id="size-1" scheme="css">font-size:1rem</rendition>\
    <rendition xml:id="leading-1" scheme="css">line-height:1.2rem</rendition>\
    </tagsDecl></encodingDesc></teiHeader>\
    <facsimile><surface n="1" ulx="0" uly="0" lrx="1000" lry="1000">\
    <graphic url="\(service)/full/max/0/default.jpg" width="1000px" height="1400px"/>\
    <zone xml:id="p1-textblock" type="textblock" points="100,100 900,100 900,900 100,900"/>\
    <zone xml:id="p1-z-L1" ulx="120" uly="120" lrx="400" lry="160"/>\
    <zone xml:id="p1-wz1" type="word" points="120,120 240,120 240,160 120,160"/>\
    </surface></facsimile>\
    <text><body><pb n="1" facs="\(service)/full/max/0/default.jpg"/>\
    <p rendition="#size-1 #leading-1"><lb facs="#p1-z-L1"/><s><w xml:id="w1.1" facs="#p1-wz1">Hello</w> <w xml:id="w1.2">world</w><pc>.</pc></s></p>\
    </body></text></TEI>
    """
  }

  @Test(arguments: [BrowserEngine.chrome])
  func zonesDeferUntilFrameTurnsOnAndAutoLoadWhenPersisted(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let fixture = try await FixtureServer.imagedManifest(at: Self.manifestPath)
    defer { fixture.stop() }
    let sourceURL = fixture.baseURL + Self.manifestPath
    let service = fixture.baseURL + Self.manifestPath + "/page-1"
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    func clean() async throws {
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.tei(service: service), sourceURL: sourceURL)
      testament = scratch
      let work = scratch.reading.work
      _ = try TestAdmin.query(
        """
        UPDATE biblio_record_vignettes SET metadata_json = jsonb_set(metadata_json::jsonb, '{sourceUrl}', '"\(sourceURL)"')::text
          WHERE biblio_record_id = '\(work.recordID)';
        """)
      try await withPage(engine, gnorium, viewport: .desktop) { page in
        try await page.openHydrated(work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        let viewer = page.locator(".artifact-view").first
        let activePage = viewer.locator(".tei-page[data-active='true']").first
        try await expect(activePage).toHaveAttribute("data-zones-lazy", "true")
        let initial = try await activePage.evaluate(
          "(p) => JSON.stringify({ scan: p.getAttribute('data-scan-layout'), words: p.getAttribute('data-word-zones'), elems: p.getAttribute('data-element-zones') })"
        ).string ?? ""
        #expect(initial == #"{"scan":null,"words":null,"elems":null}"#, "zones must be omitted before Frame opens: \(initial)")

        let frameToggle = viewer.locator(".artifact-canvas-toggle button")
        try await expect(frameToggle).toBeVisible()
        try await frameToggle.click()
        try await expect(viewer.locator(".tei-page[data-active='true']:not([data-zones-lazy])")).toHaveCount(1)
        let scanAfter = try await activePage.getAttribute("data-scan-layout") ?? ""
        let wordsAfter = try await activePage.getAttribute("data-word-zones") ?? ""
        #expect(scanAfter.contains("p1-wz1"), "data-scan-layout missing p1-wz1: \(scanAfter)")
        #expect(wordsAfter.contains("p1-wz1"), "data-word-zones missing p1-wz1: \(wordsAfter)")
        try await page.expectNoErrors()

        // Persisted Frame ON (`sessionStorage`): reopening auto-fetches `?part=zones`.
        try await page.openHydrated(work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        let reopenedPage = page.locator(".artifact-view .tei-page[data-active='true']").first
        try await expect(page.locator(".artifact-view .tei-page[data-active='true']:not([data-zones-lazy])")).toHaveCount(1)
        let scanReopened = try await reopenedPage.getAttribute("data-scan-layout") ?? ""
        #expect(scanReopened.contains("p1-wz1"), "reopened reader missing p1-wz1: \(scanReopened)")
        try await page.locator(".artifact-view .artifact-canvas-toggle button").first.click()
        try await page.expectNoErrors()
      }
    } catch {
      do { try await clean() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
    try await clean()
  }
}
