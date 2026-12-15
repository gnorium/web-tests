import Foundation
import Testing
import WebTests
import WebTestsTesting

/// What a transcript encodes opens a gloss (user, 2026-09-29, 2026-10-08):
/// in the testament reader and in a quote, a click, a tap, or Enter on
/// a focused word opens a sheet over the markup pane only—as the ellipsis
/// menu's, a blurred backdrop and a panel filling the pane—headed by the
/// record as the search menu offers one ("English › title", its class under
/// it, linked; no separate link to it), then the Term at full width, one
/// datum a row (as printed, lemma linked to the record, class and language
/// plain, each morphological feature its own row, spelled out), then the
/// Lexico-record read at a glance: its Origin when known, its sentiments laid open
/// without quotes, the word's own emphasized with its Translations open
/// (each linked). A word with no link is its own data, headed by itself and
/// its class, with no Lexico-record. What is no word but encoded (a running
/// head's page number, a gap) opens its own. Esc closes it and what was
/// opened has the focus again; the arrow keys move between a page's words.
/// Phone and desktop, nothing scrolling sideways. A throwaway admin owns a
/// scratch work with a permitted testament and a scratch word linked from
/// it, made by SQL and removed after.
@Suite("Glosses", .serialized)
struct GlossTests {
  static let service = "https://example.org/iiif/webtests-words"
  static let tei = """
    <TEI><facsimile><surface ulx="0" uly="0" lrx="1000" lry="1000"><zone xml:id="z1" ulx="100" uly="100" lrx="300" lry="300"/></surface></facsimile>\
    <text><body><pb n="1" facs="\(service)/full/1300,/0/default.jpg"/>\
    <p><s><w lemma="the" class="article" msd="Definite=Def|PronType=Art">The</w> \
    <w xml:id="webtests-scratchwords" lemma="scratchword" class="noun" msd="Number=Plur">scratchwords</w> \
    <w lemma="stand" class="verb" msd="Tense=Past">stood</w><pc>.</pc></s><space reason="blank" quantity="2" unit="chars"/></p>\
    <figure type="ornament" facs="#z1"><graphic mimeType="image/svg+xml" url="data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'/%3E"/><figDesc>Flower</figDesc></figure>\
    <fw type="pageNum">12</fw>\
    </body></text></TEI>
    """

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aWordOpensItsRecordAtAGlance(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    var words: [ScratchWord] = []
    var assignment: ScratchAssignment?
    func clean() async throws {
      assignment?.remove()
      for word in words { word.remove() }
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.tei)
      testament = scratch
      let german = try ScratchWord(owner: admin, language: "deu")
      words.append(german)
      // Attested in the testament, at the word the link puts to its leaf.
      let english = try ScratchWord(
        owner: admin,
        anchor: .init(
          recordID: scratch.reading.work.recordID, versionID: scratch.versionID, imageID: Self.service, page: 1,
          line: 1, word: 2, surface: "scratchwords", forms: [["webtests-scratchwords"]]))
      words.append(english)
      _ = try TestAdmin.query(
        """
        BEGIN;
        UPDATE lexico_record_versions SET record_json = jsonb_set(record_json::jsonb, '{senses,1,equivalents}',
            '[{"form":"\(german.title)","languageCode":"deu","recordPath":"\(german.path)#record-row-\(german.leaf)","equivalence":"broader"}]')::text
          WHERE id = '\(english.versionID)';
        COMMIT;
        """)
      // The word's sentiment, assigned by its xml:id.
      assignment = try ScratchAssignment(
        owner: admin, testament: scratch, word: english, image: Self.service, wordID: "webtests-scratchwords",
        surface: "scratchwords", lemma: "scratchword", wordClass: "noun")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        // The testament reader, fetched into its row.
        try await page.openHydrated(scratch.reading.work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        // Its words are clicked once it has opened: while it grows, what
        // it holds moves under the pointer.
        try await expect(page.locator(".accordion-details[data-motion='enter-to']")).toHaveCount(0)
        let reader = page.locator(".artifact-view .tei-view").first
        let linked = reader.locator(".tei-word[data-line='1'][data-word='2']")
        try await expect(linked).toHaveText("scratchwords")
        // One stop in the tab order: the page's first word.
        try await expect(reader.locator(".tei-word[tabindex='0']")).toHaveTexts(["The"])

        try await linked.click()
        // A popover beside the word on a wide screen, at least 320 wide, at
        // most 320 tall and on the screen; on a narrow one the sheet over the markup pane only
        // (user, 2026-11-01).
        let sheet = page.locator(".gloss-sheet")
        try await expect(sheet).toHaveCount(1)
        try await expect(sheet).toHaveAttribute("data-state", "open")
        let pane = page.locator(".artifact-markup-viewport").first
        if layout == .phone {
          // The pane's frame holds it (which neither scrolls nor zooms), the
          // image and the page's chrome stay outside it.
          try await expect(pane.locator(".gloss-sheet[data-state='open']")).toHaveCount(1)
        }
        // Once the panel has slid in (the ellipsis menu's motion), it is the
        // pane's box (`.artifact-markup-box`, with its 1px edge the state
        // ring is drawn on, the text inside it inset by that edge) and the
        // 1px around it the ring's outline is drawn in, outward (user,
        // 2026-11-05), or the popover on the screen.
        let covers = try await pane.evaluate(
          """
          async (el) => {
            await new Promise((r) => setTimeout(r, 400));
            const sheet = document.querySelector('.gloss-sheet[data-state=open]'), s = sheet.querySelector('.sheet-panel').getBoundingClientRect();
            if (sheet.dataset.placement === 'popover')
              return innerWidth >= 769 && s.width >= 320 && s.height <= 320 && s.left >= 0 && s.right <= innerWidth && s.top >= 0 && s.bottom <= innerHeight;
            const box = el.querySelector('.artifact-markup-box'), b = box.getBoundingClientRect(), m = parseFloat(getComputedStyle(box).marginTop) || 0;
            const p = {top: b.top - m, left: b.left - m, width: b.width + 2 * m, height: b.height + 2 * m};
            return innerWidth < 769 && Math.abs(s.top - p.top) <= 1 && Math.abs(s.left - p.left) <= 1
              && Math.abs(s.height - p.height) <= 1 && Math.abs(s.width - p.width) <= 1;
          }
          """)
        #expect(covers.bool == true, "the gloss is neither a popover on a wide screen nor over the markup pane on a narrow one")
        // The title is the record, as the search menu offers one, linked.
        let title = sheet.locator(".gloss-sheet-title")
        try await expect(title.locator(".breadcrumb-label-context")).toHaveText("English")
        try await expect(title.locator(".breadcrumb-label-text")).toHaveText(english.title)
        try await expect(title.locator("a.record-label-title")).toHaveAttribute("href", english.path)
        try await expect(title.locator(".record-label-meta")).toHaveText("Noun")
        let details = sheet.locator(".gloss-view")
        try await expect(details.locator("a").filter(hasText: "View English")).toHaveCount(0)
        // The Term, full width, one datum a row, its values linked; no
        // heading, the header names it (user, 2026-11-01).
        let term = details.locator(".metadata-group-view").first
        try await expect(term.locator(".metadata-group-title")).toHaveCount(0)
        // What a reader reads (user, 2026-11-09): its lemma and its class
        // followed by the form’s morphology, without its zone, identifier or
        // its encoding, which the XML view shows. Its language heads the card.
        try await expect(term.locator(".datum-label")).toHaveTexts(["Lemma", "Class", "Morphology"])
        try await expect(term.locator(".datum-value")).toHaveTexts(["scratchword", "Noun", "Plural"])
        try await expect(details.locator(".metadata-group-title").filter(hasText: "Encoding")).toHaveCount(0)
        // Only the lemma links, to the record.
        try await expect(term.locator(".datum-value a")).toHaveCount(1)
        try await expect(term.locator(".datum-value a")).toHaveAttribute("href", english.path)
        let rows = try await term.locator(".datum-view").first.evaluate(
          "(el) => { const p = el.parentElement.getBoundingClientRect(), r = el.getBoundingClientRect(); return Math.abs(p.width - r.width) <= 1 }")
        #expect(rows.bool == true, "a datum is not full width")
        // The Lexico-record at a glance.
        try await expect(details.locator(".metadata-group-title").filter(hasText: "Lexico-record")).toHaveCount(1)
        try await expect(details.locator(".record-title")).toHaveCount(0)
        // This record has no origin steps. Omit the whole section, including its heading.
        try await expect(details.locator("#origin, .origin-view, .origin-dag-node")).toHaveCount(0)
        let values = details.locator(".record-node-heading .node-value-box > .node-value-text:not([data-native])")
        try await expect(values).toHaveCount(2)
        try await expect(values.first).toHaveText("A branch sense.")
        try await expect(values.last).toHaveText("A leaf sense.")
        let current = details.locator(".node-value-view[data-current='true'] .node-value-box")
        try await expect(current.locator(".node-value-text:not([data-native])")).toHaveText("A leaf sense.")
        try await expect(current).toHaveCSS("font-weight", "600")
        // No quotes; the page's own row ids are never reused.
        try await expect(details.locator(".attestation-view")).toHaveCount(0)
        try await expect(details.locator("#record-row-\(english.leaf)")).toHaveCount(0)
        // The word's sentiment's Translations, open, each linked.
        let translation = details.locator(".lexicographic-equivalents-view a").filter(hasText: german.title)
        try await expect(translation).toBeVisible()
        try await expect(translation).toHaveAttribute("href", "\(german.path)#record-row-\(german.leaf)")
        try await page.expectArtifactsUnclipped()

        // Closed by a click, the word has the focus again, with no focus
        // ring; the reader under it where it was.
        try await sheet.locator(".dialog-sheet-close").first.click()
        try await expect(sheet).toHaveAttribute("data-state", "closed")
        try await expect(linked).toBeFocused()
        try await expect(linked).toHaveCSS("outline-style", "none")

        // From the keyboard: the arrow keys move between the page's words,
        // Enter opens one. A word with no link is its own data alone.
        try await linked.press("ArrowRight")
        let stood = reader.locator(".tei-word[data-line='1'][data-word='3']")
        try await expect(stood).toBeFocused()
        // From the keyboard, the focus ring every control has.
        try await expect(stood).toHaveCSS("outline-style", "solid")
        try await expect(stood).toHaveAttribute("tabindex", "0")
        try await page.keyboard.press("Enter")
        try await expect(sheet).toHaveAttribute("data-state", "open")
        // As a search result row reads: its language › what was printed,
        // its class under it (user, 2026-11-01).
        try await expect(title.locator(".breadcrumb-label-context")).toHaveText("English")
        try await expect(title.locator(".breadcrumb-label-text")).toHaveText("stood")
        try await expect(title.locator(".record-label-meta")).toHaveText("Verb")
        try await expect(title.locator("a")).toHaveCount(0)
        try await expect(details.locator(".metadata-group-view").first.locator(".datum-value")).toHaveTexts([
          "stand", "Verb", "Past",
        ])
        try await expect(details.locator(".record-view")).toHaveCount(0)
        try await expect(details.locator(".metadata-group-title").filter(hasText: "Lexico-record")).toHaveCount(0)
        // The focus moves into it; a sheet (a narrow screen) keeps Tab inside
        // while it is open, a popover (a wide one) may let it leave.
        if layout == .phone {
          for _ in 0..<3 { try await page.keyboard.press("Tab") }
        }
        let inside = try await page.evaluate(
          "!!document.activeElement.closest('.dialog-sheet-content')")
        #expect(inside == .bool(true))
        // Esc closes it; from the keyboard, the word's focus ring shows.
        try await page.keyboard.press("Escape")
        try await expect(sheet).toHaveAttribute("data-state", "closed")
        try await expect(stood).toBeFocused()
        try await expect(stood).toHaveCSS("outline-style", "solid")
        // What is no word but encoded opens its own (layout <space> is excluded): a figure.
        let figure = reader.locator("[data-gloss-element]").first
        try await expect(figure).toHaveAttribute("class", "tei-line tei-figure")
        try await figure.click()
        try await expect(sheet).toHaveAttribute("data-state", "open")
        try await expect(title.locator(".record-label-title")).toHaveText("Figure")
        try await expect(title.locator(".record-label-meta")).toHaveText("Ornament")
        try await expect(details.locator(".datum-label")).toHaveTexts([
          "Figure", "Figure facsimile zone", "Graphic", "Graphic media type", "Description",
        ])
        try await page.keyboard.press("Escape")
        try await expect(sheet).toHaveAttribute("data-state", "closed")
        // The scratch work's manifest (example.org) is never reachable.
        try await page.expectNoErrors(ignoring: ["Failed to fetch"])

        // The gloss's address answers JSON too: its data and the same body.
        let json = try await page.evaluate(
          """
          fetch('\(scratch.reading.work.path)/testaments/\(scratch.versionID)/glosses?frame='
            + encodeURIComponent('\(Self.service)') + '&line=1&word=2', { headers: { Accept: 'application/json' } })
            .then(r => r.json())
            .then(j => [j.surface, j.lemma, j.class, j.morphology, j.record.title, j.sentiment.id,
              j.equivalents[0].form, j.equivalents[0].relation, j.html.includes('gloss-view'), j.data[0].label].join('|'))
          """)
        #expect(json == .string("scratchwords|scratchword|Noun|Number: Plural|\(english.title)|s-1-1|\(german.title)|broader sense|true|Language"))

        // A word inside a quote opens the quote's gloss, over the
        // quote's box, as a word of a phrase opens the phrase's (user,
        // 2026-10-09): its testament's MHRA note, then its words, the
        // word clicked expanded with its own gloss's rows and its record.
        try await page.openHydrated(english.path)
        try await page.locator("#record-row-\(english.leaf)-fold").click()
        let quote = page.locator("#record-row-\(english.leaf) .attestation-quote .testament-view")
        let word = quote.locator(".tei-word").filter(hasText: "scratchwords")
        try await expect(word).toHaveCount(1)
        try await word.click()
        // A popover over the page on a wide screen, the sheet over the
        // quote's pane on a narrow one (user, 2026-11-01).
        let again = page.locator(".gloss-sheet[data-state='open']")
        try await expect(again).toHaveCount(1)
        // Headed by the quote's words alone: no meta row.
        try await expect(again.locator(".gloss-sheet-title .record-label-title")).toHaveText("scratchwords")
        try await expect(again.locator(".gloss-sheet-title .record-label-meta")).toHaveCount(0)
        let work = scratch.reading.work
        try await expect(again.locator(".chicago-citation-view")).toHaveText("\(work.author), \(work.title) (1958), 1.")
        let wordRows = again.locator(".gloss-word-row")
        try await expect(wordRows).toHaveCount(3)
        let opened = wordRows.filter(hasText: "scratchwords")
        let open = try await opened.evaluate("(row) => row.querySelector('.accordion-details').hasAttribute('open')")
        #expect(open == .bool(true), "the word clicked is not expanded")
        try await expect(opened.locator(".gloss-word")).toContainText("scratchword")
        try await expect(opened.locator(".gloss-word")).toContainText(english.title)
        try await page.expectArtifactsUnclipped()
        try await page.keyboard.press("Escape")
        try await expect(page.locator(".gloss-sheet[data-state='open']")).toHaveCount(0)
        try await page.expectNoErrors(ignoring: ["Failed to fetch"])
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
