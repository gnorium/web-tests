import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The Graph page (user, 2026-09-29): how records relate, asked as one
/// query row read as a phrase—"[Citations] of [Hamlet]"—a relation's
/// plural (a dropdown of the relations stored between records) and a record
/// (a combobox of both halves' records), left empty for every pair; "+"
/// adds a hop, "[Translations] of [citations] of [Hamlet]", the rows the
/// last layer with the path between. The query is the address; its answer
/// the records lists' filter bar, then the records the site's way
/// ("Language › Title" over the type), each count linking to where its hop
/// is shown, over a drawing whose arrows all run toward the record asked.
/// The relation list never breaks a word. The query is a card as the filter
/// bar is (`QueryCardView`), laid out as it is: each control on a line with
/// the word joining it to the next row ("[Translations] of"), the first hop's
/// + and every later hop's − as the filter bar's, swap and Search at the end
/// of the first hop's line on a desktop and last, at full width, on a phone.
/// The swap icon's two arrows sit one directly above the other, apart. The
/// page has no sidebar, and the records sidebars no longer link it: the home
/// page links it between the two records lists, and a record's Citations and
/// its Origin open it filled. The empty page is indexed, a query's answer
/// (as a filtered records list) is not. Phone and desktop, Chrome headless.
@Suite("Graph", .serialized)
struct GraphTests {
  /// A step of `work`'s origin: translated from `source`.
  static func translated(_ work: ScratchWork, from source: ScratchWork) -> String {
    """
    WITH step AS (
      INSERT INTO biblio_record_origins (id, step_id, biblio_record_id, parent_id, position, target_record_id, typed_json, created_at)
        VALUES (gen_random_uuid(), gen_random_uuid(), '\(work.recordID)', NULL, 0, '\(source.recordID)', NULL, now())
        RETURNING id)
    INSERT INTO biblio_record_origin_relations (id, origin_id, position, relation)
      SELECT gen_random_uuid(), id, 0, 'translation_of' FROM step;
    """
  }

  static func query(_ relations: [String], record: String, extra: String = "") -> String {
    "/graph?" + relations.map { "relation=\($0)&" }.joined()
      + "record=\(record.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" + extra
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func theGraphAsksHowRecordsRelate(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let cited = try ScratchWork(owner: admin)
    let citing = try ScratchWork(owner: admin)
    let translation = try ScratchWork(owner: admin)
    let works = [cited, citing, translation]
    func cleanUp() async throws {
      _ = try? TestAdmin.query(
        EntriesAndCitationsTests.clean(works)
          + "\nDELETE FROM biblio_record_origins WHERE biblio_record_id = '\(translation.recordID)';")
      for work in works { work.remove() }
      try await admin.remove()
    }
    do {
      // The citing work cites the cited one three times; the translation
      // translates the citing work.
      _ = try TestAdmin.query(
        "BEGIN;\n" + EntriesAndCitationsTests.read(citing)
          + EntriesAndCitationsTests.cite(3, by: citing, work: cited.recordID)
          + Self.translated(translation, from: citing) + "\nCOMMIT;")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        // Home: between the two records lists.
        try await page.openHydrated("/")
        let links = page.locator(".home-nav-links a")
        try await expectTexts(links, ["Biblio-records", "Graph", "Lexico-records"])
        try await expect(links.nth(1)).toHaveAttribute("href", "/graph")

        // The empty page: indexed; one relation to choose, by its plural, "of" a record.
        try await page.openHydrated("/graph")
        try await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", "index, follow")
        try await expect(page.locator(".graph-title")).toHaveText("Graph")
        let query = page.locator("form.graph-query")
        try await expect(query.locator(".graph-relation")).toHaveCount(1)
        try await expectTexts(query.locator(".graph-word"), ["of"])
        try await expect(query.getByRole(.combobox, name: "Record")).toHaveCount(1)
        // A card as the filter bar's, and no sidebar.
        try await expect(page.locator("form.graph-query.query-card-view")).toHaveCount(1)
        try await expect(page.locator("aside")).toHaveCount(0)
        // The swap icon (2026-10-03): the two arrows one above the other,
        // the same size, a clear gap between them, offset to fill a square,
        // centered in the box together. Each arrow is its head and its shaft
        // (Lucide's `arrow-left-right`, four paths since 2026-10-26), so an
        // arrow is the paths in its half of the box, together.
        let stacked = try await page.evaluate(
          """
          (() => {
            const svg = document.querySelector('form.graph-query svg.arrow-left-right-icon-view');
            const box = svg.getBoundingClientRect();
            const use = svg.querySelector('use');
            const symbol = use && document.getElementById(use.href.baseVal.slice(1));
            if (!symbol || symbol.getAttribute('viewBox') !== svg.getAttribute('viewBox')
                || use.getBoundingClientRect().width === 0) return false;
            // <use> renders the paths in a shadow tree. Measure the referenced
            // paths in an identical box, leaving the live icon alone.
            const probe = svg.cloneNode(false);
            Object.assign(probe.style, { position: 'fixed', visibility: 'hidden',
              left: box.left + 'px', top: box.top + 'px', width: box.width + 'px', height: box.height + 'px' });
            probe.append(...[...symbol.children].map(p => p.cloneNode(true)));
            document.body.append(probe);
            const rects = [...probe.querySelectorAll('path')].map(p => p.getBoundingClientRect());
            probe.remove();
            if (rects.length !== 4) return false;
            const across = box.top + box.height / 2;
            const arrow = (upper) => {
              const own = rects.filter(r => (r.top + r.height / 2 < across) === upper);
              const r = {
                left: Math.min(...own.map(o => o.left)), right: Math.max(...own.map(o => o.right)),
                top: Math.min(...own.map(o => o.top)), bottom: Math.max(...own.map(o => o.bottom)) };
              return { ...r, width: r.right - r.left, height: r.bottom - r.top };
            };
            const [a, b] = [arrow(true), arrow(false)];
            const middle = r => r.left + r.width / 2;
            return Math.abs(a.width - b.width) < 0.5
              && Math.abs(a.height - b.height) < 0.5 && b.top - a.bottom >= 1.5
              && Math.abs((a.left + b.right) / 2 - middle(box)) < 0.5
              && Math.abs((a.top + b.bottom) / 2 - (box.top + box.height / 2)) < 0.5;
          })()
          """)
        #expect(stacked == .bool(true), "The swap arrows sit one above the other, centered together.")
        let relations = query.locator(".graph-relation [data-dropdown-option='true']")
        try await expect(relations.first).toHaveAttribute("data-display", "Mentions")
        for plural in [
          "Translations", "Expositions", "Derivatives", "Borrowings", "Affixes", "Back-formations", "Eponyms",
          "Containers", "Equivalents", "Etymons",
        ] {
          try await expect(query.locator(".graph-relation [data-display='\(plural)']")).toHaveCount(1)
        }
        try await expect(page.locator("#graph-relation-dag")).toHaveCount(0)
        try await expect(page.locator(".filter-bar-view")).toHaveCount(0)
        // The open list never breaks a word: each word of each option on one line.
        try await query.locator(".graph-relation .dropdown-trigger").click()
        try await expect(query.locator(".graph-relation .dropdown-menu")).toBeVisible()
        let broken = try await page.evaluate(
          """
          [...document.querySelectorAll("form.graph-query .graph-relation .dropdown-option-display-text")].flatMap(el => {
            const text = el.firstChild; const out = []; let at = 0;
            for (const word of text.data.split(' ')) {
              const range = document.createRange(); range.setStart(text, at); range.setEnd(text, at + word.length);
              if (range.getClientRects().length > 1) out.push(word); at += word.length + 1;
            }
            return out;
          })
          """)
        #expect(broken == .array([]), "Words broken over lines: \(broken)")
        let inside = try await page.evaluate(
          "(() => { const m = document.querySelector('form.graph-query .graph-relation .dropdown-menu').getBoundingClientRect(); return m.left >= 0 && m.right <= window.innerWidth + 1 })()")
        #expect(inside == .bool(true), "The open list stays inside the viewport.")
        await shoot(page, "relations", layout)
        try await page.keyboard.press("Escape")

        // The record chosen from its suggestions.
        let record = query.getByRole(.combobox, name: "Record")
        try await record.fill(cited.suffix)
        let suggestion = query.locator("#graph-record-listbox [role='option']").filter(hasText: cited.title)
        try await expect(suggestion.first).toBeVisible()
        try await suggestion.first.click()
        try await expect(query.locator("input[name='record']")).toHaveValue(cited.path)

        // "Mentions of [the cited work]".
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path))
        try await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", "noindex, follow")
        try await expect(page.locator(".records-count-view")).toContainText("1 mention")
        // Flipped (sentence form): "[the citing work] is mention of" lists the cited one.
        try await page.openHydrated(Self.query(["mention-of"], record: citing.path, extra: "&form=sentence"))
        try await expect(page.locator(".records-count-view")).toContainText("1 record")
        let named = page.locator(".graph-table tbody tr")
        try await expect(named).toHaveCount(1)
        try await expect(named.locator("a[href='\(cited.path)'] .breadcrumb-label-text")).toHaveText(cited.title)
        try await expect(named.locator("a.graph-count")).toHaveAttribute(
          "href", "\(citing.path)/citations?biblio-record=\(cited.recordID)&direction=cites")
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path))
        let row = page.locator(".graph-table tbody tr")
        try await expect(row).toHaveCount(1)
        // The record the site's way: "Language › Title" over its type.
        let listed = row.locator(".graph-record-view").first
        try await expect(listed.locator("a[href='\(citing.path)'] .breadcrumb-label-context")).toHaveText("English")
        try await expect(listed.locator("a[href='\(citing.path)'] .breadcrumb-label-text")).toHaveText(citing.title)
        try await expect(listed.locator(".record-type-view")).toHaveCount(1)
        let count = row.locator("a.graph-count")
        try await expect(count).toHaveText("3 mentions")
        try await expect(count).toHaveAttribute(
          "href", "\(cited.path)/citations?biblio-record=\(citing.recordID)&direction=citations")
        // The DAG drawing (OriginDAGView): subjects flow down into the record
        // asked, edges named with wire-knockout pills and rectilinear arrows.
        let drawing = page.locator("#graph-relation-dag")
        try await expect(drawing).toHaveCount(1)
        try await expectTexts(drawing.locator(".origin-dag-node .breadcrumb-label-text"), [citing.title, cited.title])
        try await expectTexts(drawing.locator(".origin-dag-edge-label-text"), ["mention of"])
        try await expect(drawing.locator(".origin-dag-wire")).toHaveCount(1)
        try await expect(drawing.locator(".origin-dag-arrow")).toHaveCount(1)
        let fits = try await drawing.locator(".origin-dag-frame").evaluate("el => el.getBoundingClientRect().right <= window.innerWidth + 1")
        #expect(fits == .bool(true), "The drawing fits the page's width.")
        // Zoom controls scale the DAG stage and reset back to 100%.
        let dag = page.locator(".graph-dag-view").first
        try await dag.locator("[data-graph-zoom='in']").click()
        try await expect(dag.locator(".graph-dag-zoom-reset .button-label")).toHaveText("115%")
        try await dag.locator(".graph-dag-zoom-reset").click()
        try await expect(dag.locator(".graph-dag-zoom-reset .button-label")).toHaveText("100%")
        // Clicking an edge pill opens its detail modal with Subject, Relation, Object, and Evidence.
        try await drawing.locator(".origin-dag-edge-label").first.click()
        let edgeModal = page.locator("dialog.graph-dag-edge-modal[open]")
        try await expect(edgeModal).toHaveCount(1)
        try await expect(edgeModal).toContainText("mention of")
        try await expect(edgeModal).toContainText("3 mentions")
        try await page.keyboard.press("Escape")
        try await expect(edgeModal).toHaveCount(0)
        // The records lists' filter bar, "All" never an option.
        let filters = page.locator(".filter-bar-view")
        try await expect(filters).toHaveCount(1)
        try await expect(filters.getByText("All", exact: true)).toHaveCount(0)
        await shoot(page, "citations-of", layout)
        try await count.click()
        try await expect(page.locator(".record-mentions-row")).toHaveCount(3)

        // A filter narrows the records listed.
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&language=eng"))
        try await expect(page.locator(".graph-table tbody tr a[href='\(citing.path)']")).toHaveCount(1)
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&language=fra"))
        try await expect(page.locator(".records-count-view")).toContainText("0 mentions")
        try await expect(page.locator(".graph-empty-message")).toHaveText("No mentions.")
        // Voice name, the paths' records' voice names' atom: one name a row,
        // repeatable, the rows OR'd (user, 2026-10-08).
        let author = citing.author.lowercased().addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        try await page.openHydrated(
          Self.query(["mention-of"], record: cited.path, extra: "&voice=\(author)&voice=web%20tests%20nobody"))
        try await expect(page.locator(".graph-table tbody tr a[href='\(citing.path)']")).toHaveCount(1)
        try await expect(page.locator(".filter-bar-view .filter-bar-row")).toHaveCount(2)
        try await expect(
          page.locator(".filter-bar-view .filter-bar-field-picker .dropdown-selected-text").filter(hasText: "Voice name")
        ).toHaveCount(2)
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&voice=web%20tests%20nobody"))
        try await expect(page.locator(".records-count-view")).toContainText("0 mentions")

        // None: said in words, no drawing.
        try await page.openHydrated(Self.query(["container-of"], record: cited.path))
        try await expect(page.locator(".records-count-view")).toContainText("0 containers")
        try await expect(page.locator(".graph-empty-message")).toHaveText("No containers.")
        try await expect(page.locator("#graph-relation-dag")).toHaveCount(0)

        // No record: every pair, the record each is of in its own column.
        try await page.openHydrated(Self.query(["translation-of"], record: ""))
        try await expect(page.locator(".records-count-view")).toContainText("pair")
        try await expect(page.locator(".filter-bar-view.query-card-view")).toHaveCount(1)
        let pair = page.locator(".graph-table tbody tr").filter(hasText: translation.title)
        try await expect(pair).toHaveCount(1)
        try await expect(pair.locator("a[href='\(citing.path)']")).toHaveCount(1)
        // Each end's column named after the relation: subjects by the
        // plural, objects by the noun.
        try await expectHeaders(page, listed: "Translations", last: "Translation of")

        // "+" adds a hop: "Translations of mentions of [the cited work]".
        try await page.openHydrated(Self.query(["translation-of"], record: cited.path))
        try await expect(page.locator(".graph-empty-message")).toHaveText("No translations.")
        try await page.locator("form.graph-query button[aria-label='Add a relation']").click()
        let second = page.locator("form.graph-query .graph-hop").nth(1)
        try await expect(second).toBeVisible()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(page.locator("form.graph-query input[name='record']")).toHaveValue(cited.path)
        try await second.locator(".dropdown-trigger").click()
        try await second.locator(".dropdown-option[data-value='mention-of']").click()
        try await page.locator("form.graph-query button[type='submit']").filter(hasText: "Search").click()
        try await expect(page.locator(".records-count-view")).toContainText("1 translation")
        let chained = page.locator(".graph-table tbody tr")
        try await expect(chained).toHaveCount(1)
        try await expect(chained.locator("a[href='\(translation.path)']")).toHaveCount(1)
        try await expect(chained.locator(".graph-via a[href='\(citing.path)']")).toHaveCount(1)
        // "Translations of / incoming mentions of / [record]", laid out as the
        // filter bar: each word on its control's line, + on the first hop
        // and − on the second; a phone stacks the rest at full width, swap
        // and Search last; a desktop ends the first hop's line with + and
        // the actions and the second's with −.
        try await expectTexts(page.locator("form.graph-query .graph-word"), ["of", "of"])
        // Icon-only: the Codex add and subtract icons, no "+"/"−" character.
        try await expect(page.locator("form.graph-query .graph-add")).toHaveText("")
        try await expect(page.locator("form.graph-query .graph-add svg.plus-icon-view")).toHaveCount(1)
        try await expect(page.locator("form.graph-query .graph-add")).toHaveAttribute("aria-label", "Add a relation")
        try await expect(page.locator("form.graph-query .graph-remove")).toHaveText("")
        try await expect(page.locator("form.graph-query .graph-remove svg.minus-icon-view")).toHaveCount(1)
        let laidOut = try await page.evaluate(
          """
          (() => {
            const q = document.querySelector('form.graph-query');
            const r = s => q.querySelector(s).getBoundingClientRect();
            const [first, second] = [...q.querySelectorAll('.graph-relation')].map(e => e.getBoundingClientRect());
            const [of1, of2] = [...q.querySelectorAll('.graph-word')].map(e => e.getBoundingClientRect());
            const add = r('.graph-add'), remove = r('a.graph-remove'), record = r('.graph-record');
            const swap = r('.graph-swap'), search = r('.graph-search');
            const middle = b => (b.top + b.bottom) / 2;
            const worded = Math.abs(middle(of1) - middle(first)) < 2 && of1.left > first.right
              && Math.abs(middle(of2) - middle(second)) < 2 && of2.left > second.right;
            if (window.innerWidth <= 768) {
              return worded && [add, remove, record, swap, search].every(b => Math.abs(b.width - q.querySelector('.graph-grid').getBoundingClientRect().width) < 1)
                && add.top >= first.bottom && second.top >= add.bottom && remove.top >= second.bottom
                && record.top >= remove.bottom && swap.top >= record.bottom && search.top >= swap.bottom;
            }
            return worded && Math.abs(middle(add) - middle(first)) < 2 && add.left > of1.right
              && Math.abs(middle(swap) - middle(first)) < 2 && swap.left > add.right && search.left > swap.right
              && Math.abs(middle(remove) - middle(second)) < 2 && remove.left > of2.right
              && Math.abs(record.left - first.left) < 1 && record.top >= second.bottom;
          })()
          """)
        #expect(laidOut == .bool(true), "The query is laid out as the filter bar (\(layout)).")
        try await expect(page.locator("form.graph-query a.graph-remove[data-weight='subtle']")).toHaveCount(1)
        try await expect(page.locator("form.graph-query button.graph-add[data-weight='subtle']")).toHaveCount(1)
        try await expectHeaders(page, listed: "Translations", last: nil)
        try await expectTexts(
          page.locator("#graph-relation-dag .origin-dag-node .breadcrumb-label-text"),
          [translation.title, citing.title, cited.title])
        try await expectTexts(
          page.locator("#graph-relation-dag .origin-dag-edge-label-text"), ["translation of", "mention of"])
        await shoot(page, "chain", layout)
        // Every hop after the first removable, by its −.
        let removes = page.locator("form.graph-query a[aria-label='Remove this relation']")
        try await expect(removes).toHaveCount(1)
        try await removes.click()
        try await expect(page.locator("form.graph-query .graph-hop")).toHaveCount(1)
        try await expect(page.locator(".graph-empty-message")).toHaveText("No translations.")

        // A work's Origin opens the record-first form: "[this work] is
        // translation of" → what it translates, the arrow from it.
        try await page.openHydrated(translation.path)
        let fromOrigin = page.locator("#origin a.origin-section-graph")
        try await expect(fromOrigin).toHaveText("View in graph")
        // The stylesheet catalog must render the section, even if every
        // other sample record lacks an Origin and correctly omits it.
        let origin = page.locator("#origin .origin-section")
        try await expect(origin).toHaveCSS("display", "flex")
        try await expect(origin).toHaveCSS("row-gap", "16px")
        try await expect(origin.locator(".origin-section-tree")).toHaveCSS("row-gap", "8px")
        try await fromOrigin.click()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        let sentence = page.locator("form.graph-query")
        try await expect(sentence.locator("input[name='record']")).toHaveValue(translation.path)
        // "[record] is / [translation] of" (user, 2026-09-30): "of" beside
        // the dropdown, as "is" beside the record, never in its options.
        try await expectTexts(sentence.locator(".graph-word"), ["is", "of"])
        try await expect(sentence.locator(".graph-relation .dropdown-selected-text")).toHaveText("translation")
        try await expect(sentence.locator(".graph-relation [data-display='adaptation']")).toHaveCount(1)
        try await expect(sentence.locator(".graph-relation [data-display$=' of']")).toHaveCount(0)
        let worded = try await page.evaluate(
          """
          (() => {
            const q = document.querySelector('form.graph-query');
            const [is, of] = [...q.querySelectorAll('.graph-word')].map(e => e.getBoundingClientRect());
            const record = q.querySelector('.graph-record').getBoundingClientRect();
            const relation = q.querySelector('.graph-relation').getBoundingClientRect();
            const middle = b => (b.top + b.bottom) / 2;
            return Math.abs(middle(is) - middle(record)) < 2 && is.left > record.right
              && Math.abs(middle(of) - middle(relation)) < 2 && of.left > relation.right
              && relation.top >= record.bottom && Math.abs(relation.left - record.left) < 1
              && Math.abs(of.left - is.left) < 1;
          })()
          """)
        #expect(worded == .bool(true), "Each word on its control's line, in one column (\(layout)).")
        try await expect(page.locator(".records-count-view")).toContainText("1 record")
        let translated = page.locator(".graph-table tbody tr")
        try await expect(translated).toHaveCount(1)
        try await expect(translated.locator("a[href='\(citing.path)']")).toHaveCount(1)
        try await expect(translated.locator("a.graph-count")).toHaveAttribute("href", "\(translation.path)#origin")
        // The objects listed, named by the noun: "Translation of".
        try await expectHeaders(page, listed: "Translation of", last: nil)
        try await expectTexts(
          page.locator("#graph-relation-dag .origin-dag-node .breadcrumb-label-text"), [translation.title, citing.title])
        try await expectTexts(page.locator("#graph-relation-dag .origin-dag-edge-label-text"), ["translation of"])
        // The arrow runs subject to object: the translation sits in rank 0 above the citing work in rank 1.
        let rootRank = try await page.locator("#graph-relation-dag .origin-dag-node").first.getAttribute("data-dag-rank")
        let targetRank = try await page.locator("#graph-relation-dag .origin-dag-node").nth(1).getAttribute("data-dag-rank")
        #expect(rootRank == "0" && targetRank == "1", "Subject flows down to object: \(rootRank ?? "nil") -> \(targetRank ?? "nil")")
        await shoot(page, "record-first", layout)
        // The swap control (⇄, not reload) turns it round, the relation and
        // the record kept.
        let swap = sentence.locator("button[aria-label='Put the relation first']")
        try await expect(swap.locator("svg.arrow-left-right-icon-view")).toHaveCount(1)
        try await swap.click()
        try await expectTexts(page.locator("form.graph-query .graph-word"), ["of"])
        try await expect(page.locator("form.graph-query input[name='record']")).toHaveValue(translation.path)
        try await expect(page.locator(".graph-empty-message")).toHaveText("No translations.")

        // Chained, each hop's row "[noun] of".
        try await page.openHydrated(
          Self.query(["translation-of", "mention-of"], record: translation.path, extra: "&form=sentence"))
        try await expectTexts(page.locator("form.graph-query .graph-word"), ["is", "of", "of"])
        try await expectTexts(
          page.locator("form.graph-query .graph-relation .dropdown-selected-text"), ["translation", "mention"])
        try await expectTexts(
          page.locator("#graph-relation-dag .origin-dag-edge-label-text"), ["translation of", "mention of"])

        // "Mentions of [the cited work]", as its Mentioned by opens it.
        try await page.openHydrated(cited.path)
        try await page.locator("#record-mentioned-by .accordion-summary").first.click()
        let fromCitations = page.locator("#record-mentioned-by a.linked-biblio-records-graph")
        try await expect(fromCitations).toHaveText("View in graph")
        // Opened by its address: the accordion is still opening under a tap.
        try await page.goto(try await fromCitations.getAttribute("href") ?? "")
        try await expect(page.locator("form.graph-query input[name='record']")).toHaveValue(cited.path)
        try await expect(page.locator(".graph-table tbody tr a[href='\(citing.path)']")).toHaveCount(1)

        // The records sidebars do not link it; the bare list is indexed, a
        // filtered one not.
        for list in ["/biblio-records", "/lexico-records"] {
          try await page.openHydrated(list)
          try await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", "index, follow")
          try await expect(page.locator("aside .sidebar-search-container")).not.toHaveCount(0)
          try await expect(page.locator("aside a[href='/graph']")).toHaveCount(0)
          try await page.openHydrated("\(list)?status=translated")
          try await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", "noindex, follow")
        }
      }
      try await cleanUp()
    } catch {
      do { try await cleanUp() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
  }

  /// The listed column's header, and the other end's (nil: no such column),
  /// each found by its column's id (`GraphView`: "listed", "last"), its
  /// label the text expected.
  private func expectHeaders(_ page: Page, listed: String, last: String?) async throws {
    try await expect(page.locator(".graph-table th[data-table-column-id='listed'] .table-header-label")).toHaveText(listed)
    let lastHeader = page.locator(".graph-table th[data-table-column-id='last'] .table-header-label")
    if let last {
      try await expect(lastHeader).toHaveText(last)
    } else {
      try await expect(lastHeader).toHaveCount(0)
    }
  }

  /// Each of `locator`'s elements has its text, in order, and no more.
  private func expectTexts(_ locator: Locator, _ texts: [String]) async throws {
    try await expect(locator).toHaveCount(texts.count)
    for (index, text) in texts.enumerated() {
      try await expect(locator.nth(index)).toHaveText(text)
    }
  }

  private func shoot(_ page: Page, _ name: String, _ layout: Layout) async {
    guard let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] else { return }
    try? await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("graph-\(layout)-\(name).png"))
  }
}
