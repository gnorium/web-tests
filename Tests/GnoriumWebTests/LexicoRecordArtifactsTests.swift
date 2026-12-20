import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The lexico-record page (SENSES-DESIGN 8.4, W4): a leaf's selected quote is
/// read in its testament—the testament reader (an artifact), fetched as it
/// comes into view, opened at the quote's page with its image off, its Header
/// switch present and off (its document declares a header), its XML switch
/// its own—and the leaf ends with "View
/// all (n)", n its live assigned quotes, leading to the biblio-records'
/// quotes filtered by its UUID, the filter shown in the filter bar. The
/// sidebar counts the sentiments per level, with their marks, as visible
/// text. Phone and desktop: the page never wider than the screen, the
/// reader's footer one row that scrolls inside itself where it does not
/// fit (user, 2026-11-03). A throwaway admin
/// owns a scratch work with a permitted testament, a scratch word attested
/// in it and the word's assignment, made by SQL and removed after. Chrome
/// headless.
@Suite("Lexico-record artifacts", .serialized)
struct LexicoRecordArtifactsTests {
  static let service = "https://example.org/iiif/webtests-artifact-p3"

  /// Five pages and a header; the quote on the third, its word the third of
  /// its third line (page 3, line 3, word 3), with an `xml:id` its
  /// assignment names it by.
  static let tei: String = {
    func page(_ number: Int, _ body: String) -> String {
      #"<pb n="\#(number)" facs="https://example.org/iiif/webtests-artifact-p\#(number)/full/1300,/0/default.jpg"/>"#
        + body
    }
    func lines(_ number: Int) -> String {
      (1...10).map { "<s>Page \(number), line \($0).</s><lb/>" }.joined()
    }
    // A header the document declares (`TEIRenderer.declaredHeader`: one
    // that declares its renditions), which the reader's Header switch shows.
    return "<TEI><teiHeader><fileDesc><titleStmt><title>Web tests artifact</title></titleStmt></fileDesc>"
      + #"<encodingDesc><tagsDecl><rendition xml:id="size-1" scheme="css">font-size:1rem</rendition></tagsDecl></encodingDesc>"#
      + "</teiHeader>"
      + "<text><body>"
      + page(1, "<p>\(lines(1))</p>")
      + page(2, "<p>\(lines(2))</p>")
      + page(
        3,
        #"<p><s>Third page, first line.</s><lb/><s>Third page, second line.</s><lb/><s>Here the <w xml:id="webtests-artifact-word">scratchword</w> stands.</s></p>"#)
      + page(4, "<p>\(lines(4))</p>")
      + page(5, "<p>\(lines(5))</p>")
      + "</body></text></TEI>"
  }()

  /// Where it is read: a 320 and a 375 phone, and a desktop; on the
  /// smallest, a leaf five levels deep too.
  enum Width: String, CaseIterable, Sendable, CustomStringConvertible {
    case phone320, phone375, desktop, deepTree320
    var viewport: Viewport {
      switch self {
      case .phone320, .deepTree320: return Viewport(width: 320, height: 700, deviceScaleFactor: 3, touch: true)
      case .phone375: return .phone
      case .desktop: return .desktop
      }
    }
    var isPhone: Bool { self != .desktop }
    var depth: Int { self == .deepTree320 ? 5 : 2 }
    var description: String { rawValue }
  }

  @Test(arguments: [BrowserEngine.chrome], Width.allCases)
  func aLeafReadsItsQuoteAsATestamentArtifact(engine: BrowserEngine, width: Width) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    var word: ScratchWord?
    var assignment: ScratchAssignment?
    func clean() async throws {
      assignment?.remove()
      word?.remove()
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.tei)
      testament = scratch
      let scratchWord = try ScratchWord(
        owner: admin,
        anchor: .init(
          recordID: scratch.reading.work.recordID, versionID: scratch.versionID, imageID: Self.service, page: 3,
          line: 3, word: 3, surface: "scratchword"), depth: width.depth)
      word = scratchWord
      assignment = try ScratchAssignment(
        owner: admin, testament: scratch, word: scratchWord, image: Self.service, wordID: "webtests-artifact-word",
        surface: "scratchword", lemma: "scratchword", wordClass: "noun")
      let leaf = scratchWord.leaf
      try await withPage(engine, gnorium, viewport: width.viewport) { page in
        try await page.openHydrated(scratchWord.path)

        let row = page.locator("#record-row-\(scratchWord.leaf)")
        try await page.locator("#record-row-\(scratchWord.leaf)-fold").click()
        try await expect(row).toHaveAttribute("data-open-finished", "true")
        let attestation = row.locator(".quote-view")
        let viewer = attestation.locator(".artifact-view")
        // Quotes load lazily once scrolled into view (rootMargin 0px); closed
        // leaf sentiments omit the pre-fetch spinner frame to keep SSR lean.
        _ = try await attestation.evaluate("(el) => { el.scrollIntoView({ block: 'center' }); return true }")
        try await expect(attestation.locator(".quote-view-slot")).toHaveAttribute("data-loaded", "true")
        try await expect(viewer).toHaveCount(1)
        // One artifact, its source named after its page's label (user,
        // 2026-11-09), no Source box or citation line over it.
        try await expect(attestation.locator(".quote-view-slot .quote-source-view")).toHaveCount(0)
        try await expect(viewer.locator(".artifact-canvas-title .quote-source-tooltip-view")).toHaveCount(1)
        try await expect(attestation.locator(".quote-view-slot > .chicago-citation-view")).toHaveCount(0)
        // Opened at the quote's page, the quote highlighted.
        try await expect(
          attestation.locator(".tei-page[data-service-id='\(Self.service)'] mark[data-highlight='title']")
        ).toHaveText("scratchword")
        // Its image off at first.
        try await expect(viewer.locator(".artifact-canvas-toggle button")).toHaveAttribute("aria-pressed", "false")
        // Its Header switch present, off at first.
        try await expect(viewer.locator(".artifact-header-toggle")).toHaveCount(1)
        try await expect(viewer).toHaveAttribute("data-header", "false")
        // Its footer controls stay on one vertically centered row with no
        // horizontal overflow; on narrow containers (< 504px) the options move
        // behind the collapsible icon row trigger. Neither it nor the viewer ever
        // widens the page.
        let footer = try await viewer.evaluate(
          """
          (v) => {
            const f = v.querySelector('.artifact-footer');
            const layout = f.querySelector('.artifact-footer-layout');
            const centerY = (e) => { const b = e.getBoundingClientRect(); return b.top + b.height / 2; };
            const flatten = (els) => els.flatMap((c) => getComputedStyle(c).display === 'contents' ? flatten([...c.children]) : [c]);
            const items = flatten([...layout.children]).filter((c) => {
              if (c.classList.contains('artifact-footer-menu')) return false;
              const b = c.getBoundingClientRect();
              return b.width > 0 && b.height > 0 && getComputedStyle(c).visibility !== 'hidden';
            });
            const cy = centerY(items[0]);
            const overflowBtn = f.querySelector('.artifact-footer-overflow-btn');
            const narrowOk = f.clientWidth >= 504 || (overflowBtn && overflowBtn.getBoundingClientRect().width > 0);
            return [items.every((c) => Math.abs(centerY(c) - cy) < 2),
              f.scrollWidth <= f.clientWidth + 1,
              narrowOk,
              f.getBoundingClientRect().right <= v.getBoundingClientRect().right + 1,
              v.getBoundingClientRect().right <= innerWidth + 1,
              document.documentElement.scrollWidth <= innerWidth + 1,
              f.scrollWidth, f.clientWidth, Math.round(v.getBoundingClientRect().width)].join(' ');
          }
          """
        ).string ?? ""
        #expect(
          footer.hasPrefix("true true true true true true"),
          "the footer aligned with no overflow inside a viewer within the page: \(footer)")

        // Its XML switch is its own (a sentiment's value is its header, no
        // box of its own to switch: 2026-10-28).
        let overflow = viewer.locator(".artifact-footer-overflow-btn")
        if try await overflow.isVisible() { try await overflow.click() }
        try await viewer.locator(".artifact-xml-toggle button").click()
        try await expect(viewer).toHaveAttribute("data-raw", "true")
        try await viewer.locator(".artifact-xml-toggle button").click()
        try await expect(viewer).toHaveAttribute("data-raw", "false")
        // The Header and XML switches are exclusive: the header on, the
        // XML off.
        try await viewer.locator(".artifact-header-toggle button").click()
        try await expect(viewer).toHaveAttribute("data-header", "true")
        try await expect(viewer).toHaveAttribute("data-raw", "false")

        // After the leaf's quotes, "View all quotes" to its quotes.
        let all = row.locator(".sentiment-quotes-link")
        try await expect(all).toHaveText("View all quotes")
        try await expect(all).toHaveAttribute("href", "/quotes?sentiment=\(leaf)")
        try await page.expectArtifactsUnclipped()
        try await page.expectNoErrors()

        // The quotes page, filtered by the sentiment: the filter in its bar,
        // its one quote read in its testament.
        try await all.click()
        try await expect(page).toHaveURL("/quotes?sentiment=\(leaf)")
        try await expect(page.locator(".quotes-content input[name='sentiment']")).toHaveValue(leaf)
        try await expect(page.locator(".records-count-view")).toHaveText("1 quote")
        let quote = page.locator(".quotes-content .quote-view")
        try await expect(quote).toHaveCount(1)
        _ = try await quote.evaluate("(el) => { el.scrollIntoView({ block: 'center' }); return true }")
        try await expect(quote.locator(".artifact-view")).toHaveCount(1)
        try await expect(quote.locator("mark[data-highlight='title']").first).toHaveText("scratchword")
        try await page.expectArtifactsUnclipped()
        try await page.expectNoErrors()

        // Its record level in the sidebar: Explicated with its icon.
        try await page.openHydrated(scratchWord.path)
        if width.isPhone {
          try await page.locator("[aria-label='Open menu']").filter(visible: true).first.click()
        }
        let level = page.locator(".record-sidebar-view .record-level-view").filter(visible: true).first
        try await expect(level).toBeVisible()
        try await expect(level.locator(".record-level-level")).toHaveAttribute("data-level", "explicated")
        try await expect(level.locator(".record-level-level")).toHaveText("Explicated")
        try await expect(level.locator(".record-level-level .icon-view")).toHaveCount(1)
        try await page.expectArtifactsUnclipped()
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
