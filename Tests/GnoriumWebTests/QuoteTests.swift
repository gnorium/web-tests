import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A quote is shown in its testament (user, 2026-09-27): a sentiment's
/// quote is read in its testament's reader (SENSES-DESIGN 8.4), fetched
/// only once it comes into view, the whole testament opened at its page
/// (user, 2026-10-31) and its sentence (split across a page break here) in view,
/// the sentence and, more strongly, the word marked; its image off. It is
/// headed by its testament's MHRA note (user, 2026-10-18), its title a
/// link to the testament's row on its record's page at the quote's
/// page; no breadcrumb, no header box. Anywhere in
/// its highlight opens its gloss (user, 2026-10-09): its testament's MHRA
/// note, its title linked to the testament at its page, then its words. A throwaway
/// admin owns a scratch work with a permitted testament and a scratch word
/// attested in it, made by SQL and removed after.
@Suite("Quote", .serialized)
struct QuoteTests {
  /// Five pages; the quote on the third, its sentence ending on the
  /// fourth. On the third page the word is the third of its third line
  /// (after two `<lb/>`s: "Here the scratchword begins"): page 3, line 3, word 3.
  static let tei: String = {
    func page(_ number: Int, _ body: String) -> String {
      #"<pb n="\#(number)" facs="https://example.org/iiif/webtests-p\#(number)/full/1300,/0/default.jpg"/>"# + body
    }
    func lines(_ number: Int) -> String {
      (1...10).map { "<s>Page \(number), line \($0).</s><lb/>" }.joined()
    }
    return "<TEI><text><body>"
      + page(1, "<p>\(lines(1))</p>")
      + page(2, "<p>\(lines(2))</p>")
      + page(
        3,
        #"<p><s>Third page, first line.</s><lb/><s>Third page, second line.</s><lb/><s part="I">Here the <w>scratchword</w> begins</s></p>"#)
      + page(4, #"<p><s part="F">and ended on the next page.</s><lb/>\#(lines(4))</p>"#)
      + page(5, "<p>\(lines(5))</p>")
      + "</body></text></TEI>"
  }()

  /// More destinations than fit in one header. The unquoted gap is still
  /// reachable by the ordinary pager. Searching and returning preserve the
  /// original highlights and the currently displayed page.
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func quotedPageMenu(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    do {
      let body = (1...22).map { n in
        let label = n == 18 ? "Illustrated title page, verso of the second leaf" : "p. \(n)"
        return #"<pb n="\#(label)" facs="https://example.org/iiif/many-p\#(n)/full/1300,/0/default.jpg"/><p><s><w>scratchword</w> on page \#(n).</s></p>"#
      }.joined()
      let scratch = try ScratchTestament(owner: admin, tei: "<TEI><text><body>\(body)</body></text></TEI>")
      defer { scratch.remove() }
      func pick(_ n: Int, following: [ScratchWord.Anchor] = []) -> ScratchWord.Anchor {
        .init(
          recordID: scratch.reading.work.recordID, versionID: scratch.versionID,
          imageID: "https://example.org/iiif/many-p\(n)", page: n, line: 1, word: 1, surface: "scratchword",
          following: following)
      }
      let word = try ScratchWord(owner: admin, anchor: pick(1, following: (12...22).map { pick($0) }))
      defer { word.remove() }
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(word.path)
        try await page.locator("#record-row-\(word.leaf)-fold").click()
        let reader = page.locator("#record-row-\(word.leaf) .quote-view .testament-view")
        let header = reader.locator(".artifact-header-row")
        let picker = header.locator(".testament-quoted-pages")
        let trigger = picker.locator(".dropdown-trigger")
        let active = reader.locator(".artifact-markup .tei-page[data-active='true']")
        let pager = reader.locator(".artifact-page-nav .page-box").first
        try await expect(trigger).toHaveText("p. 1")
        if layout == .desktop {
          try await expect(trigger).toHaveCSS("height", "40px")
          try await expect(trigger).toHaveCSS("border-top-width", "1px")
          try await trigger.focus()
          try await page.keyboard.press("Tab")
          try await page.keyboard.press("Shift+Tab")
          try await expect(trigger).toHaveCSS("outline-width", "1px")
          let ring = """
            async el => {
              await Promise.allSettled(el.getAnimations().map(a => a.finished));
              const s = getComputedStyle(el);
              return el.matches(':focus-visible') && s.borderTopWidth === '1px'
                && s.outlineStyle === 'solid' && s.outlineWidth === s.borderTopWidth
                && s.outlineColor === s.borderTopColor && s.outlineColor !== 'rgba(0, 0, 0, 0)'
            }
            """
          let beforeHover = try await trigger.evaluate(ring)
          #expect(beforeHover.bool == true)
          try await trigger.hover()
          let onHover = try await trigger.evaluate(ring)
          #expect(onHover.bool == true)
        }
        try await expect(picker.locator("[data-dropdown-option]")).toHaveCount(12)
        let current = picker.locator("[role='listbox'] [role='option'][aria-selected='true']")
        try await expect(current).toHaveText("p. 1")
        try await expect(reader.locator(".artifact-markup .tei-page")).toHaveCount(12)
        let fits = try await header.evaluate(
          """
          el => {
            const page = el.querySelector('.dropdown-trigger').getBoundingClientRect()
            const info = el.querySelector('.quote-source-tooltip-view').getBoundingClientRect()
            return el.scrollWidth <= el.clientWidth + 1 && page.right <= info.left + 1
              && !el.innerText.includes('Quotes')
          }
          """)
        #expect(fits == .bool(true))
        try await trigger.click()
        if layout == .desktop {
          let option = picker.locator("[data-dropdown-option]").nth(1)
          try await expect(option).toHaveCSS("height", "40px")
          try await option.hover()
          let solid = try await option.evaluate(
            """
            async el => {
              const selected = el.closest('.dropdown-view').querySelector("[data-selected='true'].dropdown-option");
              await Promise.allSettled([el, selected].flatMap(n => n.getAnimations()).map(a => a.finished));
              const bg = getComputedStyle(el).backgroundColor;
              return bg !== 'rgba(0, 0, 0, 0)' && bg === getComputedStyle(selected).backgroundColor
                && [el, selected].every(row => getComputedStyle(row.querySelector('.dropdown-option-display-text')).textDecorationLine === 'none');
            }
            """)
          #expect(solid.bool == true)
        }
        let search = picker.locator(".dropdown-search-input input")
        try await expect(search).toBeVisible()
        let menuFits = try await picker.evaluate(
          """
          el => {
            const box = sel => el.querySelector(sel).getBoundingClientRect()
            const field = box('.dropdown-trigger'), menu = box('.dropdown-menu'), search = box('.dropdown-search-input input')
            const label = el.querySelector("[data-value='17'].dropdown-option .dropdown-option-display-text")
            const input = el.querySelector('.dropdown-search-input input')
            const style = getComputedStyle(input)
            const context = document.createElement('canvas').getContext('2d')
            context.font = style.font
            const needed = context.measureText(input.placeholder).width + parseFloat(style.paddingLeft) + parseFloat(style.paddingRight)
            return field.width === 104 && Math.abs(field.left - menu.left) < 0.02 && Math.abs(field.right - menu.right) < 0.02
              && search.left >= menu.left && search.right <= menu.right && input.clientWidth >= needed
              && label.offsetHeight > parseFloat(getComputedStyle(label).lineHeight)
              && label.scrollWidth <= label.clientWidth + 1
          }
          """)
        #expect(menuFits.bool == true)
        // Read in the very same frame, before any scroll listener could catch up.
        let attached = try await picker.evaluate(
          """
          el => {
            const field = el.querySelector('.dropdown-trigger'), menu = el.querySelector('.dropdown-menu')
            const before = field.getBoundingClientRect(), list = menu.getBoundingClientRect(), start = scrollY
            scrollBy({top: start > 80 ? -80 : 80, behavior: 'instant'})
            const after = field.getBoundingClientRect(), moved = menu.getBoundingClientRect()
            scrollTo({top: start, behavior: 'instant'})
            const clip = el.closest('.artifact-view').getBoundingClientRect()
            return getComputedStyle(menu).position === 'absolute' && Math.abs(after.top - before.top) >= 79
              && Math.abs((moved.top - after.bottom) - (list.top - before.bottom)) < 0.02
              && list.bottom <= clip.bottom && list.top >= before.bottom
          }
          """)
        #expect(attached.bool == true)
        try await search.fill("22")
        try await picker.locator("[data-dropdown-option][data-value='21']").click()
        try await expect(pager).toHaveValue("22")
        try await expect(trigger).toHaveText("p. 22")
        try await expect(current).toHaveText("p. 22")
        try await expect(active.locator("[data-highlight='title']")).toHaveText("scratchword")
        try await trigger.click()
        try await expect(search).toHaveValue("")
        try await picker.locator("[data-dropdown-option][data-value='0']").click()
        try await expect(pager).toHaveValue("1")
        try await reader.locator(".artifact-page-nav button[aria-label='Next page']").first.click()
        try await expect(pager).toHaveValue("2")
        try await expect(current).toHaveCount(0)
        try await expect(trigger).toHaveText("p. 2")
        try await expect(picker.locator(".dropdown-option.is-selected")).toHaveCount(0)
        try await trigger.click()
        try await picker.locator("[data-dropdown-option][data-value='11']").click()
        try await expect(pager).toHaveValue("12")
        try await expect(trigger).toHaveText("p. 12")
        try await expect(active.locator("[data-highlight='title']")).toHaveText("scratchword")
        try await page.expectArtifactsUnclipped()
        try await page.expectNoErrors()
      }
    } catch {
      try await admin.remove()
      throw error
    }
    try await admin.remove()
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aQuoteIsShownInItsTestament(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    var word: ScratchWord?
    func clean() async throws {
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
          recordID: scratch.reading.work.recordID, versionID: scratch.versionID,
          imageID: "https://example.org/iiif/webtests-p3", page: 3, line: 3, word: 3, surface: "scratchword"))
      word = scratchWord
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(scratchWord.path)
        let row = page.locator("#record-row-\(scratchWord.leaf)")
        let attestation = row.locator(".quote-view")
        // Closed, its quote is not fetched.
        try await expect(row.locator(".quote-view-slot")).toHaveAttribute("data-loaded", "false")
        let fetchedBefore = try await page.evaluate(
          "performance.getEntriesByType('resource').filter(e => e.name.includes('/quote?')).length")
        #expect(fetchedBefore == .number(0))

        try await page.locator("#record-row-\(scratchWord.leaf)-fold").click()
        try await expect(row).toHaveAttribute("data-open-finished", "true")
        let quote = attestation.locator(".testament-view")
        try await expect(quote).toHaveCount(1)
        // One artifact (user, 2026-11-09: the Source accordion and the
        // Quote card compressed into it): no accordion, no card, no
        // controls, no citation line over it; its source named in its
        // header after its page's label.
        try await expect(attestation.locator(".quote-source-view")).toHaveCount(0)
        try await expect(attestation.locator(".quote-source-quote")).toHaveCount(0)
        try await expect(attestation.locator(".quote-source-actions")).toHaveCount(0)
        try await expect(attestation.locator(".quote-view-slot > .chicago-citation-view")).toHaveCount(0)
        try await expect(attestation.locator(".breadcrumb-view")).toHaveCount(0)
        try await expect(attestation.locator(".header-view")).toHaveCount(0)
        try await expect(
          quote.locator(".artifact-header-row .artifact-canvas-title .quote-source-tooltip-view")
        ).toHaveCount(1)
        let work = scratch.reading.work
        // Its bubble: its work's short note, author and title, unlinked,
        // then its testament's UUID, the bubble's one link, to the
        // testament's row on the record's page.
        let bubble = page.locator(".quote-source-tooltip-content").first
        try await expect(bubble.locator(".chicago-citation-view")).toContainText(work.title)
        try await expect(bubble.locator(".chicago-citation-view a")).toHaveCount(0)
        let identifier = bubble.locator("a.quote-source-tooltip-identifier")
        try await expect(identifier).toHaveCount(1)
        let identifierText = try await identifier.innerText().trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(UUID(uuidString: identifierText) != nil, "the tooltip identifier must be a testament UUID: \(identifierText)")
        let identifierHref = try await identifier.getAttribute("href")
        let href = try #require(identifierHref, "the testament UUID link must carry an href")
        #expect(href.hasPrefix("\(work.path)?frame=3#record-row-"), "the UUID links to its testament's row: \(href)")
        // Only the two pages that carry this sentence should be drawn
        // before the first page turn. They share one compact page menu.
        try await expect(quote.locator(".artifact-markup .tei-page")).toHaveCount(2)
        let picker = quote.locator(".artifact-header-row .testament-quoted-pages")
        let trigger = picker.locator(".dropdown-trigger")
        try await expect(trigger).toContainText("3")
        try await expect(picker.locator("[data-dropdown-option]")).toHaveCount(2)
        try await expect(picker.locator(".dropdown-search-input")).toHaveCount(1)
        try await expect(quote.locator(".artifact-canvas-label")).toBeHidden()
        try await trigger.click()
        try await expect(picker.locator(".dropdown-search-input input")).toBeVisible()
        try await picker.locator("[data-dropdown-option][data-value='3']").click()
        let pageField = quote.locator(".artifact-page-nav .page-box").first
        try await expect(pageField).toHaveValue("4")
        try await expect(trigger).toContainText("4")
        try await quote.locator(".artifact-page-nav button[aria-label='Previous page']").first.click()
        try await expect(pageField).toHaveValue("3")
        try await expect(trigger).toContainText("3")
        // A quoted page sends intact lines, then colors them on reveal.
        let xml = quote.locator(".tei-page[data-active='true'] .tei-page-raw .code-code").first
        try await expect(xml.locator("[data-code-kind]")).toHaveCount(0)
        let toggle = quote.locator(".artifact-xml-toggle button").first
        let overflow = quote.locator(".artifact-footer-overflow-btn").first
        if try await overflow.isVisible() { try await overflow.click() }
        try await toggle.click()
        try await expect(xml).toBeVisible()
        try await expect(xml).toContainText("scratchword")
        try await CodeSyntaxHighlightTests.expectStretch(page, "code-name", "w")
        try await toggle.click()
        try await expect(xml).toBeHidden()
        try await expect(quote.locator(".artifact-markup .tei-page[data-active='true']")).toHaveAttribute(
          "data-service-id", "https://example.org/iiif/webtests-p3")
        // The sentence on both sides of the page break; the word more strongly.
        let third = quote.locator(".tei-page[data-service-id='https://example.org/iiif/webtests-p3']")
        try await expect(third.locator("mark[data-highlight='sentence']")).toHaveTexts(["Here the", "begins"])
        try await expect(
          quote.locator(".tei-page[data-service-id='https://example.org/iiif/webtests-p4'] mark[data-highlight='sentence']")
        ).toHaveCount(1)
        let title = third.locator("mark[data-highlight='title']")
        try await expect(title).toHaveText("scratchword")
        // Stronger by color alone: its weight is the text's own.
        let weights = try await quote.evaluate(
          "box => [...box.querySelectorAll('mark')].map(m => getComputedStyle(m).fontWeight).join(' ')")
        #expect(weights == .string("400 400 400 400"))
        // The quote violet, its word magenta (user, 2026-10-31): a tint of
        // its own, neither boxed.
        try await expect(title).toHaveCSS("border-top-style", "none")
        try await expect(quote.locator("mark[data-highlight='sentence']").first).toHaveCSS("border-top-style", "none")
        let tints = try await quote.evaluate(
          """
          box => { const tint = s => { const el = box.querySelector(`mark[data-highlight='${s}']`);
              const c = getComputedStyle(el).backgroundColor;
              return c !== 'rgba(0, 0, 0, 0)' ? c : getComputedStyle(el, '::before').backgroundColor; };
            return tint('title') !== tint('sentence') && tint('title') !== 'rgba(0, 0, 0, 0)' }
          """)
        #expect(tints == .bool(true), "the word is not tinted apart from its sentence")
        // One reader, its image off at first.
        try await expect(attestation.locator(".artifact-view")).toHaveCount(1)
        try await expect(attestation.locator(".artifact-canvas-toggle button")).toHaveAttribute("aria-pressed", "false")

        // Opened with the sentence in view in the markup pane.
        let pane = try #require(try await quote.locator(".artifact-markup").first.boundingBox())
        let mark = try #require(try await title.boundingBox())
        #expect(pane.y <= mark.y)
        #expect(mark.y + mark.height <= pane.y + pane.height)

        // A word inside the quote opens the quote's gloss: its
        // MHRA note – the voice, the title italic (a report is
        // book-length), the date, the page (its pb n, "p. 3") – then its
        // words, the one clicked expanded.
        try await quote.locator(".tei-word").filter(hasText: "begins").first.click()
        // A popover over the page on a wide screen, the sheet over the
        // quote's pane on a narrow one (user, 2026-11-01).
        let gloss = page.locator(".gloss-sheet[data-state='open']")
        try await expect(gloss).toHaveCount(1)
        // Public, under the lexico-record quoting it.
        let address = try await quote.evaluate(
          "(box) => box.closest('[data-quote-gloss]').getAttribute('data-quote-gloss')")
        #expect(address.string?.contains("/quotes/") == true && address.string?.hasPrefix("/lexico-records/") == true, "the gloss is at \(address), the record at \(scratchWord.path)")
        let citation = gloss.locator(".chicago-citation-view")
        try await expect(citation).toHaveText("\(work.author), \(work.title) (1958), 3.")
        // Wait for the server response. The loading title alone can mask a wrong gloss.
        try await expect(gloss.locator(".gloss-sheet-title .record-label-title")).toHaveText("scratchword")
        try await expect(gloss.locator(".gloss-sheet-title .record-label-meta")).toHaveCount(0)
        try await expect(citation.locator("cite.chicago-citation-title")).toHaveCSS("font-style", "italic")
        let begins = gloss.locator(".gloss-word-row").filter(hasText: "begins")
        try await expect(begins).toHaveCount(1)
        let open = try await begins.evaluate("(row) => row.querySelector('.accordion-details').hasAttribute('open')")
        #expect(open == .bool(true), "the word clicked is not expanded in the quote's gloss")
        try await expect(gloss.locator(".gloss-word-row").filter(hasText: "scratchword")).toHaveCount(1)

        // Its title opens the testament's page at the quote's page.
        let landed = try await page.evaluate(
          """
          fetch(document.querySelector('.gloss-sheet[data-state=open] .chicago-citation-view a').href)
            .then(r => (r.ok ? '' : 'HTTP ' + r.status + ' ') + new URL(r.url).pathname + new URL(r.url).search)
          """)
        #expect(landed == .string("\(scratch.reading.work.path)/vignettes/\(scratch.versionID)?frame=3"))
        try await page.keyboard.press("Escape")
        try await expect(page.locator(".gloss-sheet[data-state='open']")).toHaveCount(0)

        // On the record's Disputorium object, whose record need not be
        // permitted yet, the same gloss is served under the object's page.
        let objectPath = "/mission-control/madrigals/lexicographic/\(scratchWord.madrigalID)"
        try await page.openHydrated(objectPath)
        _ = try await page.evaluate(
          """
          (() => { const slot = document.querySelector('.quote-view');
            for (let d = slot.closest('.accordion-details'); d; d = d.parentElement.closest('.accordion-details'))
              if (!d.open) d.querySelector(':scope > .accordion-summary').click();
            slot.scrollIntoView({ block: 'center' }); return true })()
          """)
        let objectQuote = page.locator(".quote-view .testament-view").first
        try await expect(objectQuote).toHaveCount(1)
        let objectAddress = try await objectQuote.evaluate(
          "(box) => box.closest('[data-quote-gloss]').getAttribute('data-quote-gloss')")
        #expect(
          objectAddress.string?.hasPrefix(objectPath + "/quotes/") == true,
          "the object's gloss is at \(objectAddress)")
        try await objectQuote.locator(".tei-word").filter(hasText: "begins").first.click()
        let objectGloss = page.locator(".gloss-sheet[data-state='open']")
        try await expect(objectGloss.locator(".chicago-citation-view")).toHaveText(
          "\(work.author), \(work.title) (1958), 3.")
        try await expect(objectGloss.locator(".gloss-word-row").filter(hasText: "begins")).toHaveCount(1)
        try await page.keyboard.press("Escape")

        try await page.expectArtifactsUnclipped()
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
