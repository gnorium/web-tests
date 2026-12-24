import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A record's Entries and its Citations (user, 2026-09-29). A canon is a
/// reference work—a biblio-record whose type is a reference type—and a
/// record's entries in canons are its "Entries" (each referred to as a record
/// is: language, title, type; the heading as printed; the page); the works
/// citing it in running text are its "Citations", one row per work with how
/// many, the count opening every citation between the two, a page at a time.
/// The biblio-records sidebar's "Canons" is the list filtered to the
/// reference types. A reader's Find bar searches its whole transcript. Phone
/// and desktop, Chrome headless.
@Suite("Entries and Citations", .serialized)
struct EntriesAndCitationsTests {
  /// A scratch work retyped (a catalog, a dictionary…): its address moves
  /// with its type.
  static func retype(_ work: ScratchWork, _ type: String) throws -> String {
    _ = try TestAdmin.query("UPDATE biblio_records SET class = '\(type)' WHERE id = '\(work.recordID)';")
    return work.path.replacingOccurrences(of: "/report", with: "/\(type)")
  }

  /// A work's version read for its citations: the one its citations count from.
  static func read(_ work: ScratchWork) -> String {
    """
    INSERT INTO citation_extractions (id, biblio_record_vignette_id, testament_id, permitted_at, citations_version, count, extracted_at)
      VALUES (gen_random_uuid(), '\(work.versionID)', '\(work.recordID)', now(), 'tei-bibl-ref-mentioned-v3', 0, now());
    """
  }

  /// `count` citations of `cited` (a biblio-record or a lexico-record) by `citing`'s version, in running text.
  static func cite(_ count: Int, by citing: ScratchWork, work: String? = nil, word: String? = nil, entry: String? = nil)
    -> String
  {
    (1...count).map { line in
      """
      INSERT INTO citations (id, biblio_record_vignette_id, biblio_record_id, testament_id, permitted_at, frame_id, page,
        start_line, start_word, start_surface, end_line, end_word, end_surface, element, kind, surface, parts_json,
        language_code, status, cited_biblio_record_id, cited_lexico_record_id, resolved_at, created_at,
        entry_heading, entry_head)
        VALUES (gen_random_uuid(), '\(citing.versionID)', '\(citing.recordID)',
          '\(citing.recordID)', now(), 'c', 2, \(line), 1, 'Cited', \(line), 1, 'Cited',
          '\(word == nil ? "bibl" : "mentioned")', '\(word == nil ? "work" : "word")', 'Cited \(line)', '{}', 'eng',
          'resolved', \(work.map { "'\($0)'" } ?? "NULL"), \(word.map { "'\($0)'" } ?? "NULL"),
          now(), now(), \(entry.map { "'\($0)'" } ?? "NULL"), false);
      """
    }.joined(separator: "\n")
  }

  /// `canon`'s entry for a biblio-record or a lexico-record, headed `heading`, on page 3.
  static func entry(in canon: ScratchWork, heading: String, work: String? = nil, word: String? = nil) -> String {
    """
    INSERT INTO entries (id, biblio_record_vignette_id, work_record_id, testament_id, permitted_at, frame_id, page,
      start_line, start_word, start_surface, end_line, end_word, end_surface, kind, heading, parts_json, language_code,
      status, lexico_record_id, biblio_record_id, resolved_at, created_at)
      VALUES (gen_random_uuid(), '\(canon.versionID)', '\(canon.recordID)',
        '\(canon.recordID)', now(), 'c', 3, 1, 1, '\(heading)', 1, 1, '\(heading)',
        '\(word == nil ? "bibliographic" : "lexicographic")', '\(heading)', '{}', 'eng', 'resolved',
        \(word.map { "'\($0)'" } ?? "NULL"), \(work.map { "'\($0)'" } ?? "NULL"), now(), now());
    """
  }

  static func clean(_ works: [ScratchWork]) -> String {
    let versions = works.map { "'\($0.versionID)'" }.joined(separator: ",")
    return """
      DELETE FROM entries WHERE biblio_record_vignette_id IN (\(versions));
      DELETE FROM citations WHERE biblio_record_vignette_id IN (\(versions));
      DELETE FROM citation_extractions WHERE biblio_record_vignette_id IN (\(versions));
      """
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aWorksEntriesAndCitationsAndTheirPairsPage(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let cited = try ScratchWork(owner: admin)
    let catalog = try ScratchWork(owner: admin)
    let letters = try ScratchWork(owner: admin)
    let works = [cited, catalog, letters]
    func cleanUp() async throws {
      _ = try? TestAdmin.query(Self.clean(works))
      for work in works { work.remove() }
      try await admin.remove()
    }
    do {
      let catalogPath = try Self.retype(catalog, "catalog")
      let citedID = cited.recordID
      _ = try TestAdmin.query(
        "BEGIN;\n" + Self.read(catalog) + Self.read(letters)
          + Self.entry(in: catalog, heading: "WEB TESTS HEADING", work: citedID)
          + Self.cite(1, by: catalog, work: citedID, entry: "ANOTHER HEADING") + Self.cite(3, by: letters, work: citedID)
          + "\nCOMMIT;")
      // A current inferred placement is separate from the untouched explication decision.
      // A node is named by its UUID (0112, user 2026-10-12): the edition's,
      // which its row's anchor carries too.
      let targetNode = try TestAdmin.query(
        "SELECT value->>'uuid' FROM biblio_record_vignettes, jsonb_each(shape_json::jsonb) WHERE id = '\(cited.versionID)' AND key LIKE 'edition-%';"
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      #expect(UUID(uuidString: targetNode) != nil, "the edition's UUID, not \(targetNode)")
      _ = try TestAdmin.query(
        """
        INSERT INTO inferred_citation_placements
          (citation_id, biblio_record_id, target_vignette_id, node_id, basis_json, computed_at)
          SELECT id, '\(citedID)', '\(cited.versionID)', '\(targetNode)',
            '{"method":"citation-context-v1","fields":["surrounding sentence"],"similarity":0.75,"margin":0.25,"exemplarIDs":[]}', now()
          FROM citations WHERE biblio_record_vignette_id = '\(catalog.versionID)';
        """)
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(cited.path)
        // Entries always come above Mentioned by (user, 2026-09-30).
        let order = try await page.evaluate(
          "(() => { const e = document.querySelector('#record-entries'), c = document.querySelector('#record-mentioned-by'); return e && c && (e.compareDocumentPosition(c) & Node.DOCUMENT_POSITION_FOLLOWING) ? 'above' : 'not above'; })()"
        ).string
        #expect(order == "above")
        // Its entries in canons: the catalog's, referred to as a record is.
        let entries = page.locator("#record-entries")
        try await entries.locator(".accordion-summary").first.click()
        let row = entries.locator(".entries-entry")
        try await expect(row).toHaveCount(1)
        try await expect(row).toContainText("English")
        try await expect(row.locator("a[href='\(catalogPath)']")).toHaveCount(1)
        try await expect(row).toContainText("Catalog")
        try await expect(row).toContainText("WEB TESTS HEADING")
        try await expect(row.locator("a[href='\(catalogPath)/vignettes/\(catalog.versionID)?frame=3']")).toHaveCount(1)
        try await expect(row).not.toContainText("Canon")
        // The works mentioning it in running text, one row each with how many.
        let citations = page.locator("#record-mentioned-by")
        try await citations.locator(".accordion-summary").first.click()
        let rows = citations.locator(".linked-biblio-records-item")
        try await expect(rows).toHaveCount(2)
        try await expect(citations.locator(".filter-bar-view")).toHaveCount(1)
        let lettersRow = rows.filter(hasText: letters.title)
        try await expect(lettersRow.locator(".linked-biblio-records-count")).toHaveText("3 mentions")
        try await expect(rows.filter(hasText: catalog.title).locator(".linked-biblio-records-count")).toHaveText("1 mention")
        // Its Mentioned by counts them, its Mentioned by datum at their head,
        // no longer in its Metadata.
        try await expect(
          citations.locator(".linked-records-body > .datum-view").filter(hasText: "Mentioned by").locator(".datum-value")
        ).toHaveText("2 biblio-records")
        let metadata = page.locator("#record-metadata")
        try await metadata.locator(".accordion-summary").first.click()
        try await expect(metadata.locator(".datum-label").filter(hasText: "Citations", exact: true)).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()

        // Filtered by type: the catalog alone.
        try await page.openHydrated("\(cited.path)?class=catalog#record-mentioned-by")
        try await expect(page.locator("#record-mentioned-by .linked-biblio-records-item")).toHaveCount(1)
        try await expect(page.locator("#record-mentioned-by .linked-biblio-records-item")).toContainText(catalog.title)

        // The pair's page: every mention between the two, the catalog's in the entry it stands in.
        try await page.openHydrated(
          "\(cited.path)/citations?biblio-record=\(catalog.recordID)&direction=citations")
        try await expect(page.locator("h1")).toHaveText("Mentioned by \(catalog.title)")
        let table = page.locator(".record-mentions-table")
        try await expect(table).toContainText("ANOTHER HEADING")
        try await expect(table).toContainText("Cited 1")
        try await expect(table.locator("th[data-table-column-id='testament']")).toHaveText("Testament")
        try await expect(table.locator("a[href='\(cited.path)#record-row-\(targetNode)']")).toHaveCount(1)
        try await expect(table).toContainText("Inferred: surrounding sentence; similarity 0.750 (not a probability); separation 0.250")
        let inferenceSize = try await page.evaluate(
          "getComputedStyle(document.querySelector('.record-mentions-placement small')).fontSize"
        ).string
        #expect(inferenceSize == "16px")
        // Machine work needs no mark: no column says who linked it.
        try await expect(table.locator("th[data-table-column-id='status']")).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      do { try await cleanUp() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
    try await cleanUp()
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aWordsEntriesAreThoseOfItsLemmaInCanonsAndTheCanonsLinkListsReferenceWorks(
    engine: BrowserEngine, layout: Layout
  ) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let dictionary = try ScratchWork(owner: admin)
    let letters = try ScratchWork(owner: admin)
    let word = try ScratchWord(owner: admin)
    func cleanUp() async throws {
      _ = try? TestAdmin.query(Self.clean([dictionary, letters]))
      word.remove()
      dictionary.remove()
      letters.remove()
      try await admin.remove()
    }
    do {
      let dictionaryPath = try Self.retype(dictionary, "dictionary")
      let wordID = word.recordID
      _ = try TestAdmin.query(
        "BEGIN;\n" + Self.read(dictionary) + Self.read(letters)
          + Self.entry(in: dictionary, heading: word.title.uppercased(), word: wordID)
          + Self.cite(2, by: letters, word: wordID) + "\nCOMMIT;")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(word.path)
        let order = try await page.evaluate(
          "(() => { const e = document.querySelector('#record-entries'), c = document.querySelector('#record-mentioned-by'); return e && c && (e.compareDocumentPosition(c) & Node.DOCUMENT_POSITION_FOLLOWING) ? 'above' : 'not above'; })()"
        ).string
        #expect(order == "above", "Entries always come above Mentioned by.")
        let entries = page.locator("#record-entries")
        try await entries.locator(".accordion-summary").first.click()
        let row = entries.locator(".entries-entry")
        try await expect(row).toHaveCount(1)
        try await expect(row.locator("a[href='\(dictionaryPath)']")).toHaveCount(1)
        try await expect(row).toContainText("Dictionary")
        try await expect(row).toContainText(word.title.uppercased())
        let citations = page.locator("#record-mentioned-by")
        try await citations.locator(".accordion-summary").first.click()
        try await expect(citations.locator(".linked-biblio-records-item")).toHaveCount(1)
        try await expect(citations.locator(".linked-biblio-records-count")).toHaveText("2 mentions")
        try await page.expectNoHorizontalOverflow()

        // Reference-type filtering on /biblio-records (`TestamentType.reference`).
        let href = "/biblio-records?class=dictionary&class=glossary&class=thesaurus&class=concordance&class=encyclopedia&class=biographical-dictionary&class=gazetteer&class=catalog"
        try await page.openHydrated(href)
        let results = page.locator(".records-results-view")
        try await expect(results.locator("a[href='\(dictionaryPath)']")).toHaveCount(1)
        try await expect(results.locator("a[href='\(letters.path)']")).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      do { try await cleanUp() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
    try await cleanUp()
  }

  /// Two pages of text: "scratchfind" once on the first, twice on the
  /// second—the second time broken over two lines inside the word, with a
  /// hyphen (`<lb break="no"/>`).
  static let tei = """
    <TEI xmlns="http://www.tei-c.org/ns/1.0"><teiHeader><fileDesc><titleStmt><title>t</title></titleStmt></fileDesc></teiHeader><text><body>
    <pb n="1" facs="https://example.org/iiif/web-tests-find-1/full/1300,/0/default.jpg"/>
    <p>The scratchfind stood here.<lb/>Nothing else.<lb/></p>
    <pb n="2" facs="https://example.org/iiif/web-tests-find-2/full/1300,/0/default.jpg"/>
    <p>A Scratchfind again. And scratch-<lb break="no"/>find once more.<lb/></p>
    </body></text></TEI>
    """

  /// The text of each range a CSS highlight holds, in order; empty when
  /// none is registered under `name`.
  static func highlighted(_ name: String, on page: Page) async throws -> [String] {
    let value = try await page.evaluate(
      """
      (() => { const h = CSS.highlights.get('\(name)'); return h ? [...h].map((r => { const x = document.createRange(); x.setStart(r.startContainer, r.startOffset); x.setEnd(r.endContainer, r.endOffset); return x.toString() })) : []; })()
      """)
    guard case .array(let items) = value else { return [] }
    return items.compactMap(\.string)
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aReadersFindBarMarksTheExactCharactersOfEveryMatchAcrossLines(engine: BrowserEngine, layout: Layout)
    async throws
  {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch = try ScratchTestament(owner: admin, tei: Self.tei)
    let name = "early-reader-\(UUID().uuidString).html"
    let file = WebTestServer.publicDirectory.appendingPathComponent(name)
    defer { try? FileManager.default.removeItem(at: file) }
    func cleanUp() async throws {
      scratch.remove()
      try await admin.remove()
    }
    do {
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(scratch.reading.work.path)
        var original = try await page.evaluate("fetch('\(scratch.reading.work.path)').then(r => r.text())", as: String.self)
        let loader = try #require(original.range(of: #"<script\b[^>]*\bdata-client-wasm-version="#, options: .regularExpression))
        // Click the native summary before the WASM loader executes. Deferred
        // hydration must adopt the click and request this reader's fragment.
        original.insert(contentsOf: """
          <script>
          (() => {
            const row = document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node');
            row.setAttribute('data-early-reader', 'true');
            row.closest('.outliner-item').setAttribute('data-early-reader-item', 'true');
            const details = row.querySelector(':scope > .accordion-details');
            details.querySelector(':scope > .accordion-summary').click();
            window.__earlyReaderClick = details.open && details.dataset.expanded === 'false'
              && !row.hasAttribute('data-accordion-hydrated');
          })();
          </script>
          """, at: loader.lowerBound)
        try original.write(to: file, atomically: true, encoding: .utf8)
        try await page.openHydrated("/\(name)")
        #expect(try await page.evaluate("window.__earlyReaderClick", as: Bool.self))
        let opened = page.locator("[data-early-reader='true']")
        try await expect(opened.locator(":scope > .accordion-details")).toHaveAttribute("data-open-finished", "true")
        try await expect(page.locator("[data-early-reader-item='true']")).toHaveAttribute("data-outliner-collapsed", "false")
        let viewer = page.locator(".artifact-view").first
        let bar = viewer.locator(".artifact-find-view")
        try await expect(bar).toBeHidden()
        try await viewer.locator(".artifact-find-button").click()
        try await expect(bar).toBeVisible()
        // The header is 56 and a 1px border, its controls medium, 40, 8
        // above and under them (user, 2026-10-10); the find bar's box
        // medium too, its text 16px; its buttons 40, their icons alone in
        // their boxes as tall as the 22px line, as every icon-only control.
        // Medium, a step down under the phone step on a phone, the find
        // field and the page pager with them.
        let control = try await page.controlHeight("medium")
        // The pager's chevrons a size under its number box (user,
        // 2026-11-03): small, a step down again on a phone.
        let chevron = try await page.controlHeight("small")
        let type = try await page.controlFontSize("medium")
        let icon = try await page.controlIconSize()
        let row = try await page.length("calc(\(control) + 2 * var(--spacing-8))")
        let px = { (length: String) in Int(Double(length.replacingOccurrences(of: "px", with: "")) ?? -1) }
        let off = try await viewer.evaluate(
          """
          (viewer) => { const bar = viewer.querySelector('.artifact-find-view');
            const field = bar.querySelector('.artifact-find-field');
            const el = bar.querySelector('.search-input'), css = getComputedStyle(el);
            const busy = bar.querySelector('.artifact-find-busy');
            const count = bar.querySelector('.artifact-find-count');
            const status = bar.querySelector('.artifact-find-status');
            const row = viewer.querySelector('.artifact-header-row');
            const pager = viewer.querySelector('.artifact-page-nav');
            const buttons = [...bar.querySelectorAll('.artifact-find-steps button')];
            const h = (e) => Math.round(e.getBoundingClientRect().height);
            const out = [];
            if (h(row) !== \(px(row))) out.push('header row ' + h(row));
            if (!pager.classList.contains('pagination-size-medium')) out.push('pager ' + pager.className);
            if (h(pager.querySelector('.pagination-prev')) !== \(px(chevron))) out.push('pager button ' + h(pager.querySelector('.pagination-prev')));
            if (getComputedStyle(pager.querySelector('.page-box')).fontSize !== '\(type)') out.push('page box ' + getComputedStyle(pager.querySelector('.page-box')).fontSize);
            if (el.closest('.search-input-view').dataset.size !== 'medium') out.push('field size ' + el.closest('.search-input-view').dataset.size);
            if (!field || h(field) !== \(px(control))) out.push('field ' + (field ? h(field) : 'missing'));
            if (!field?.contains(busy) || !field?.contains(count)) out.push('status outside field');
            if (css.fontSize !== '\(type)') out.push('field text ' + css.fontSize);
            if (field && el && status) {
              const wIdle = Math.round(field.getBoundingClientRect().width);
              const prevBusy = bar.getAttribute('data-busy');
              const prevCount = count.textContent;
              bar.setAttribute('data-busy', 'true');
              count.textContent = '123 of 456';
              const fieldRect = field.getBoundingClientRect();
              const inputRect = el.getBoundingClientRect();
              const statusRect = status.getBoundingClientRect();
              if (Math.round(fieldRect.width) !== wIdle) out.push('field width jumped ' + wIdle + '->' + Math.round(fieldRect.width));
              if (inputRect.right > statusRect.left + 0.5) out.push('input overlaps status');
              if (statusRect.right > fieldRect.right + 0.5) out.push('status overflows field');
              if (prevBusy === null) bar.removeAttribute('data-busy'); else bar.setAttribute('data-busy', prevBusy);
              count.textContent = prevCount;
            }
            if (buttons.length !== 2) out.push('buttons ' + buttons.length);
            for (const b of buttons) {
              if (h(b) !== \(px(control))) out.push('button ' + h(b));
              if (h(b.querySelector('svg')) !== \(px(icon))) out.push('icon ' + h(b.querySelector('svg')));
            }
            return out.join('; '); }
          """).string ?? "not evaluated"
        #expect(off.isEmpty, "The header and its find bar are rows of medium controls, their text 16px, their icons 22px: \(off)")
        try await bar.locator("input").fill("scratchfind")
        let count = bar.locator(".artifact-find-count")
        // The word broken over two lines is found whole.
        try await expect(count).toHaveText("1 of 3")
        // Every match's characters and no more, the current one apart;
        // nothing is written into the transcript.
        // A windowed reader marks the page on screen's matches; the count
        // is the book's.
        #expect(try await Self.highlighted("find-all", on: page) == ["scratchfind"])
        #expect(try await Self.highlighted("find-current", on: page) == ["scratchfind"])
        try await expect(viewer.locator("[data-find-current]")).toHaveCount(0)
        // Enter: the next match, on the next page, which the reader turns to
        // (once the book's search has answered).
        try await expect(bar).toHaveAttribute("data-busy", "false")
        try await bar.locator("input").press("Enter")
        try await expect(count).toHaveText("2 of 3")
        #expect(try await Self.highlighted("find-current", on: page) == ["Scratchfind"])
        #expect(try await Self.highlighted("find-all", on: page) == ["Scratchfind", "scratch-find"])
        if let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] {
          try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("find-\(layout).png"))
        }
        try await expect(viewer.locator(".tei-page[data-active='true']")).toContainText("A Scratchfind again.")
        try await bar.locator("input").press("Enter")
        try await expect(count).toHaveText("3 of 3")
        // The hyphenated word: its range runs from the first line into the
        // next, over the hyphen.
        #expect(try await Self.highlighted("find-current", on: page) == ["scratch-find"])
        // Shift+Enter and the previous button go back.
        try await bar.locator("input").press("Shift+Enter")
        try await expect(count).toHaveText("2 of 3")
        try await bar.locator(".artifact-find-previous").click()
        try await expect(count).toHaveText("1 of 3")
        // A line break reads as a space: a phrase across two lines.
        try await bar.locator("input").fill("HERE.  nothing")
        try await expect(count).toHaveText("1 of 1")
        #expect(try await Self.highlighted("find-current", on: page) == ["here. Nothing"])
        try await page.expectNoHorizontalOverflow()
        // Esc closes the bar and clears the marks.
        try await bar.locator("input").press("Escape")
        try await expect(bar).toBeHidden()
        #expect(try await Self.highlighted("find-all", on: page).isEmpty)
        #expect(try await Self.highlighted("find-current", on: page).isEmpty)
      }
    } catch {
      do { try await cleanUp() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
    try await cleanUp()
  }
}
