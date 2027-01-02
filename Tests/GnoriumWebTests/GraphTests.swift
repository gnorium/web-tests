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
    try gnorium.requireEngine(engine)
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
        let query = page.locator("form.graph-slot-form")
        try await expect(query.locator("#graph-query-dag.graph-dag-view")).toHaveCount(1)
        try await expect(query.locator(".graph-slot-toolbar")).toHaveCount(1)
        try await expect(query.locator("#graph-anchor-card")).toHaveCount(1)
        try await expect(page.locator("aside")).toHaveCount(0)
        // The swap icon (2026-10-03): the two arrows one above the other,
        // the same size, a clear gap between them, offset to fill a square,
        // centered in the box together. Each arrow is its head and its shaft
        // (Lucide's `arrow-left-right`, four paths since 2026-10-26), so an
        // arrow is the paths in its half of the box, together.
        let stacked = try await page.evaluate(
          """
          (() => {
            const svg = document.querySelector('form.graph-slot-form svg.arrow-left-right-icon-view');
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
              && Math.abs(a.height - b.height) < 0.5 && b.top - a.bottom >= 0.5
              && Math.abs((a.left + b.right) / 2 - middle(box)) < 0.5
              && Math.abs((a.top + b.bottom) / 2 - (box.top + box.height / 2)) < 0.5;
          })()
          """)
        #expect(stacked == .bool(true), "The swap arrows sit one above the other, centered together.")
        // Open the Relation modal from the DAG edge pill.
        try await query.locator("#graph-query-dag #graph-edge-pill-0").click()
        let firstEdgeModal = page.locator("dialog#graph-edge-modal-0[open]")
        try await expect(firstEdgeModal).toHaveCount(1)
        let relations = firstEdgeModal.locator(".graph-relation [data-dropdown-option='true']")
        try await expect(relations.first).toHaveAttribute("data-display", "Mention")
        for noun in [
          "Translation", "Exposition", "Derivative", "Borrowing", "Affix", "Back-formation", "Eponym",
          "Container", "Equivalent", "Etymon",
        ] {
          try await expect(firstEdgeModal.locator(".graph-relation [data-display='\(noun)']")).toHaveCount(1)
        }
        try await expect(page.locator("#graph-query-dag")).toHaveCount(1)
        try await expect(page.locator(".filter-bar-view")).toHaveCount(0)
        // The open list never breaks a word: each word of each option on one line.
        try await firstEdgeModal.locator(".graph-relation .dropdown-trigger").click()
        try await expect(firstEdgeModal.locator(".graph-relation .dropdown-menu")).toBeVisible()
        let broken = try await page.evaluate(
          """
          [...document.querySelectorAll("dialog#graph-edge-modal-0[open] .graph-relation .dropdown-option-display-text")].flatMap(el => {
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
          "(() => { const m = document.querySelector('dialog#graph-edge-modal-0[open] .graph-relation .dropdown-menu').getBoundingClientRect(); return m.left >= 0 && m.right <= window.innerWidth + 1 })()")
        #expect(inside == .bool(true), "The open list stays inside the viewport.")
        await shoot(page, "relations", layout)
        // First Escape closes the dropdown; second closes the Relation modal.
        try await page.keyboard.press("Escape")
        try await expect(firstEdgeModal.locator(".graph-relation .dropdown-menu")).not.toBeVisible()
        try await page.keyboard.press("Escape")
        try await expect(firstEdgeModal).toHaveCount(0)

        // The record chosen from its suggestions inside the anchor modal.
        try await query.locator("#graph-query-dag #graph-anchor-card").click()
        let anchorModal = page.locator("dialog#graph-anchor-modal[open]")
        try await expect(anchorModal).toHaveCount(1)
        let record = anchorModal.getByRole(.combobox, name: "Record")
        try await record.fill(cited.suffix)
        let suggestion = anchorModal.locator("#graph-record-listbox [role='option']").filter(hasText: cited.title)
        try await expect(suggestion.first).toBeVisible()
        try await suggestion.first.click()
        try await expect(query.locator("input[name='record']")).toHaveValue(cited.path)
        try await anchorModal.locator("[data-dialog-close='true']").click()
        try await expect(anchorModal).toHaveCount(0)

        // "Mentions of [the cited work]".
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path))
        try await expect(page.locator("meta[name='robots']")).toHaveAttribute("content", "noindex, follow")
        // Flipped (sentence form): "[the citing work] is mention of" lists the cited one.
        try await page.openHydrated(Self.query(["mention-of"], record: citing.path, extra: "&form=sentence"))
        let citedNode = page.locator("#graph-query-dag .graph-dag-node").filter(hasText: cited.title)
        try await expect(citedNode.locator("a[href='\(cited.path)'] .breadcrumb-label-text")).toHaveText(cited.title)
        try await citedNode.locator(":scope > .graph-dag-card-trigger").press("Enter")
        let citedModal = page.locator("dialog.graph-dag-node-modal[open]")
        try await expect(citedModal.locator("a[href='\(citing.path)/citations?biblio-record=\(cited.recordID)&direction=cites']").first).toBeVisible()
        try await page.keyboard.press("Escape")
        try await expect(citedModal).toHaveCount(0)

        try await page.openHydrated(Self.query(["mention-of"], record: cited.path))
        let citingNode = page.locator("#graph-query-dag .graph-dag-node").filter(hasText: citing.title)
        try await expect(citingNode).toHaveCount(1)
        // The record the site's way: "Language › Title" over its kind and class.
        try await expect(citingNode.locator("a[href='\(citing.path)'] .breadcrumb-label-context")).toHaveText("English")
        try await expect(citingNode.locator("a[href='\(citing.path)'] .breadcrumb-label-text")).toHaveText(citing.title)
        try await expect(citingNode.locator(".record-label-meta")).toContainText("Biblio-record")
        try await expect(citingNode.locator(".record-label-meta")).toContainText("Report")
        // The unified DAG drawing: subjects flow down into the record asked.
        let drawing = page.locator("#graph-query-dag")
        try await expect(drawing).toHaveCount(1)
        try await expect(drawing).toHaveAttribute("data-graph-dag-zoomable", "true")
        let initialZoom = try await drawing.getAttribute("data-graph-dag-zoom").flatMap { Int($0) }
        if layout == .desktop {
          #expect(initialZoom == 100, "Desktop fits at 100%, got \(String(describing: initialZoom))")
        } else {
          #expect((initialZoom ?? 0) > 0 && (initialZoom ?? 0) <= 100, "Phone fits within 100%, got \(String(describing: initialZoom))")
        }
        try await expectTexts(drawing.locator(".graph-dag-node .breadcrumb-label-text"), [citing.title, cited.title])
        try await expectTexts(drawing.locator(".graph-dag-edge-label-text"), ["mention"])
        try await expect(drawing.locator(".graph-dag-wire")).toHaveCount(1)
        try await expect(drawing.locator(".graph-dag-arrow")).toHaveCount(1)
        let fits = try await drawing.locator(".graph-dag-frame").evaluate("el => el.getBoundingClientRect().right <= window.innerWidth + 1")
        #expect(fits == .bool(true), "The drawing fits the page's width.")
        // ViewerZoom keyboard controls zoom in (+) and reset to fit (Escape).
        let frame = drawing.locator(".graph-dag-frame")
        try await expect(frame).toHaveAttribute("data-dag-viewer", "true")
        try await expect(frame).toHaveAttribute("data-zoomed", "false")
        try await frame.focus()
        try await page.keyboard.press("+")
        try await expect(frame).toHaveAttribute("data-zoomed", "true")
        try await page.keyboard.press("Escape")
        try await expect(frame).toHaveAttribute("data-zoomed", "false")
        // Activating the listed node's card trigger opens its detail modal with evidence ("3 mentions").
        try await citingNode.locator(":scope > .graph-dag-card-trigger").press("Enter")
        let nodeModal = page.locator("dialog.graph-dag-node-modal[open]")
        try await expect(nodeModal).toHaveCount(1)
        try await expect(nodeModal).toContainText("mention")
        try await expect(nodeModal).toContainText(citing.title)
        try await expect(nodeModal).toContainText(cited.title)
        let count = nodeModal.locator("a[href='\(cited.path)/citations?biblio-record=\(citing.recordID)&direction=citations']").first
        try await expect(count).toHaveText("3 mentions")
        // The records lists' filter bar, "All" never an option.
        let filters = page.locator(".filter-bar-view")
        try await expect(filters).toHaveCount(1)
        try await expect(filters.getByText("All", exact: true)).toHaveCount(0)
        await shoot(page, "citations-of", layout)
        try await count.click()
        try await expect(page.locator(".record-mentions-row")).toHaveCount(3)

        // A filter narrows the records listed.
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&language=eng"))
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(citing.path)']")).toHaveCount(1)
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&language=fra"))
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")
        // Voice name, the paths' records' voice names' atom: one name a row,
        // repeatable, the rows OR'd (user, 2026-10-08).
        let author = citing.author.lowercased().addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        try await page.openHydrated(
          Self.query(["mention-of"], record: cited.path, extra: "&voice=\(author)&voice=web%20tests%20nobody"))
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(citing.path)']")).toHaveCount(1)
        try await expect(page.locator(".filter-bar-view .filter-bar-row")).toHaveCount(2)
        try await expect(
          page.locator(".filter-bar-view .filter-bar-field-picker .dropdown-selected-text").filter(hasText: "Voice name")
        ).toHaveCount(2)
        try await page.openHydrated(Self.query(["mention-of"], record: cited.path, extra: "&voice=web%20tests%20nobody"))
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")

        // None: said in words on the empty slot node inside the DAG.
        try await page.openHydrated(Self.query(["container-of"], record: cited.path))
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")

        // No record: every pair shown in the DAG.
        try await page.openHydrated(Self.query(["translation-of"], record: ""))
        try await expect(page.locator(".filter-bar-view.query-card-view")).toHaveCount(1)
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(translation.path)']")).toHaveCount(1)
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(citing.path)']")).toHaveCount(1)

        // "+" adds a hop: "Translations of mentions of [the cited work]".
        try await page.openHydrated(Self.query(["translation-of"], record: cited.path))
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")
        try await page.locator("form.graph-slot-form button[aria-label='Add a relation']").click()
        try await expect(page.locator("#graph-query-dag .graph-dag-edge-label")).toHaveCount(2)
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(page.locator("form.graph-slot-form input[name='record']")).toHaveValue(cited.path)
        try await page.locator("#graph-query-dag #graph-edge-pill-1").click()
        let secondEdgeModal = page.locator("dialog#graph-edge-modal-1[open]")
        try await expect(secondEdgeModal).toHaveCount(1)
        try await secondEdgeModal.locator(".graph-relation .dropdown-trigger").click()
        try await secondEdgeModal.locator(".dropdown-option[data-value='mention-of']").click()
        try await secondEdgeModal.locator("[data-dialog-close='true']").click()
        try await expect(secondEdgeModal).toHaveCount(0)
        try await page.locator("form.graph-slot-form button.graph-search").click()
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(translation.path)']")).toHaveCount(1)
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(citing.path)']")).toHaveCount(1)
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(cited.path)']")).toHaveCount(1)
        // Toolbar controls keep their labels and icons, and stack/row cleanly via WrapToStackView.
        try await expect(page.locator("form.graph-slot-form button.graph-add")).toHaveText("Relation")
        try await expect(page.locator("form.graph-slot-form button.graph-add svg.plus-icon-view")).toHaveCount(1)
        try await expect(page.locator("form.graph-slot-form button.graph-add")).toHaveAttribute("aria-label", "Add a relation")
        try await expect(page.locator("form.graph-slot-form button.graph-add[data-weight='subtle']")).toHaveCount(1)
        try await expectTexts(
          page.locator("#graph-query-dag .graph-dag-node .breadcrumb-label-text"),
          [translation.title, citing.title, cited.title])
        try await expectTexts(
          page.locator("#graph-query-dag .graph-dag-edge-label-text"), ["translation", "mention"])
        await shoot(page, "chain", layout)
        // Every hop after the first removable from its Relation modal.
        try await page.locator("#graph-query-dag #graph-edge-pill-1").click()
        try await expect(secondEdgeModal).toHaveCount(1)
        let removes = secondEdgeModal.locator("button[aria-label='Remove this relation']")
        try await expect(removes).toHaveCount(1)
        try await expect(removes).toHaveText("Relation")
        try await expect(removes.locator("svg.minus-icon-view")).toHaveCount(1)
        try await expect(removes).toHaveAttribute("data-weight", "subtle")
        try await removes.click()
        try await expect(page.locator("#graph-query-dag .graph-dag-edge-label")).toHaveCount(1)
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")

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
        let sentence = page.locator("form.graph-slot-form")
        try await expect(sentence.locator("input[name='record']")).toHaveValue(translation.path)
        try await expect(sentence.locator("input[name='form']")).toHaveValue("sentence")
        try await sentence.locator("#graph-query-dag #graph-edge-pill-0").click()
        let sentenceEdgeModal = page.locator("dialog#graph-edge-modal-0[open]")
        try await expect(sentenceEdgeModal.locator(".graph-relation .dropdown-selected-text")).toHaveText("Translation")
        try await expect(sentenceEdgeModal.locator(".graph-relation [data-display='Adaptation']")).toHaveCount(1)
        try await expect(sentenceEdgeModal.locator(".graph-relation [data-display$=' of']")).toHaveCount(0)
        try await sentenceEdgeModal.locator("[data-dialog-close='true']").click()
        try await expect(sentenceEdgeModal).toHaveCount(0)
        let sentenceCiting = page.locator("#graph-query-dag .graph-dag-node").filter(hasText: citing.title)
        try await expect(sentenceCiting.locator("a[href='\(citing.path)']")).toHaveCount(1)
        try await sentenceCiting.locator(":scope > .graph-dag-card-trigger").press("Enter")
        let sentenceModal = page.locator("dialog.graph-dag-node-modal[open]")
        try await expect(sentenceModal.locator("a[href='\(translation.path)#origin']").first).toBeVisible()
        try await page.keyboard.press("Escape")
        try await expect(sentenceModal).toHaveCount(0)
        try await expectTexts(
          page.locator("#graph-query-dag .graph-dag-node .breadcrumb-label-text"), [translation.title, citing.title])
        try await expectTexts(page.locator("#graph-query-dag .graph-dag-edge-label-text"), ["translation"])
        // The arrow runs subject to object: the translation sits in rank 0 above the citing work in rank 1.
        let rootRank = try await page.locator("#graph-query-dag .graph-dag-node").first.getAttribute("data-dag-rank")
        let targetRank = try await page.locator("#graph-query-dag .graph-dag-node").nth(1).getAttribute("data-dag-rank")
        #expect(rootRank == "0" && targetRank == "1", "Subject flows down to object: \(rootRank ?? "nil") -> \(targetRank ?? "nil")")
        await shoot(page, "record-first", layout)
        // The swap control (⇄, not reload) turns it round, the relation and
        // the record kept.
        let swap = sentence.locator("button[aria-label='Swap anchor to object']")
        try await expect(swap.locator("svg.arrow-left-right-icon-view")).toHaveCount(1)
        try await swap.click()
        try await expect(page.locator("form.graph-slot-form input[name='form']")).toHaveCount(0)
        try await expect(page.locator("form.graph-slot-form button[aria-label='Swap anchor to subject']")).toHaveCount(1)
        try await expect(page.locator("form.graph-slot-form input[name='record']")).toHaveValue(translation.path)
        try await expect(page.locator("#graph-query-dag .graph-dag-node[data-linked='false'] .record-label-title")).toHaveText("—")

        // Chained, each hop's edge label uses its bare noun.
        try await page.openHydrated(
          Self.query(["translation-of", "mention-of"], record: translation.path, extra: "&form=sentence"))
        try await expect(page.locator("form.graph-slot-form input[name='form']")).toHaveValue("sentence")
        try await expectTexts(
          page.locator("#graph-query-dag .graph-dag-edge-label-text"), ["translation", "mention"])
        try await page.locator("#graph-query-dag #graph-edge-pill-0").click()
        try await expect(page.locator("dialog#graph-edge-modal-0[open] .graph-relation .dropdown-selected-text")).toHaveText("Translation")
        try await page.keyboard.press("Escape")
        try await page.locator("#graph-query-dag #graph-edge-pill-1").click()
        try await expect(page.locator("dialog#graph-edge-modal-1[open] .graph-relation .dropdown-selected-text")).toHaveText("Mention")
        try await page.keyboard.press("Escape")

        // "Mentions of [the cited work]", as its Mentioned by opens it.
        try await page.openHydrated(cited.path)
        try await page.locator("#record-mentioned-by .accordion-summary").first.click()
        let fromCitations = page.locator("#record-mentioned-by a.linked-biblio-records-graph")
        try await expect(fromCitations).toHaveText("View in graph")
        // Opened by its address: the accordion is still opening under a tap.
        try await page.goto(try await fromCitations.getAttribute("href") ?? "")
        try await expect(page.locator("form.graph-slot-form input[name='record']")).toHaveValue(cited.path)
        try await expect(page.locator("#graph-query-dag .graph-dag-node a[href='\(citing.path)']")).toHaveCount(1)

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

  /// Updating or clearing a pinned DAG anchor card must preserve its native
  /// `.graph-dag-card-trigger` button (keeping keyboard reopen functional) and
  /// synchronize or remove record-specific writing-mode, direction, language,
  /// and family-hue attributes across vertical→horizontal and RTL→LTR switches.
  @Test(arguments: [BrowserEngine.chrome])
  func pinnedAnchorCardPreservesTriggerAndSyncsWritingModeDirectionAndHue(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let verticalAnchor = try ScratchWork(owner: admin)
    let rtlAnchor = try ScratchWork(owner: admin)
    let ltrTarget = try ScratchWork(owner: admin)
    let citing = try ScratchWork(owner: admin)
    let works = [verticalAnchor, rtlAnchor, ltrTarget, citing]
    func cleanUp() async throws {
      _ = try? TestAdmin.query(EntriesAndCitationsTests.clean(works))
      for work in works { work.remove() }
      try await admin.remove()
    }
    do {
      // Configure Manchu (vertical-lr) and Arabic (rtl, yellow family hue) records.
      let verticalPath = verticalAnchor.path.replacingOccurrences(of: "/eng/", with: "/mnc/")
      let rtlPath = rtlAnchor.path.replacingOccurrences(of: "/eng/", with: "/ara/")
      _ = try TestAdmin.query(
        """
        BEGIN;
        UPDATE biblio_records SET language = 'mnc' WHERE id = '\(verticalAnchor.recordID)';
        UPDATE biblio_record_vignettes SET metadata_json = replace(metadata_json, '"language":"eng"', '"language":"mnc"')
          WHERE biblio_record_id = '\(verticalAnchor.recordID)';
        UPDATE biblio_records SET language = 'ara' WHERE id = '\(rtlAnchor.recordID)';
        UPDATE biblio_record_vignettes SET metadata_json = replace(metadata_json, '"language":"eng"', '"language":"ara"')
          WHERE biblio_record_id = '\(rtlAnchor.recordID)';
        \(EntriesAndCitationsTests.read(citing))
        \(EntriesAndCitationsTests.cite(1, by: citing, work: verticalAnchor.recordID, startLine: 1))
        \(EntriesAndCitationsTests.cite(1, by: citing, work: rtlAnchor.recordID, startLine: 2))
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop) { page in
        // 1. Vertical (mnc) pinned result -> switch to horizontal LTR (eng), then Clear.
        try await page.openHydrated(Self.query(["mention-of"], record: verticalPath))
        let anchorCard = page.locator("#graph-query-dag #graph-anchor-card")
        let trigger = anchorCard.locator(":scope > .graph-dag-card-trigger")
        try await expect(trigger).toHaveCount(1)
        try await expect(anchorCard).toHaveAttribute("data-title-writing-mode", "vertical-lr")

        // Open anchor modal via keyboard on the trigger, switch to LTR English record.
        try await trigger.focus()
        try await page.keyboard.press("Enter")
        let anchorModal = page.locator("dialog#graph-anchor-modal[open]")
        try await expect(anchorModal).toHaveCount(1)
        let recordInput = anchorModal.getByRole(.combobox, name: "Record")
        try await recordInput.fill(ltrTarget.suffix)
        let ltrOption = anchorModal.locator("#graph-record-listbox [role='option']").filter(hasText: ltrTarget.title)
        try await expect(ltrOption.first, timeout: .seconds(10)).toBeVisible()
        try await ltrOption.first.click()
        try await anchorModal.locator("[data-dialog-close='true']").click()
        try await expect(anchorModal).toHaveCount(0)

        // Trigger must survive, vertical writing-mode must be removed, LTR + blue hue applied.
        try await expect(trigger).toHaveCount(1)
        #expect(try await anchorCard.getAttribute("data-title-writing-mode") == nil)
        try await expect(anchorCard).toHaveAttribute("data-title-dir", "ltr")
        try await expect(anchorCard).toHaveAttribute("data-family-hue", "blue")

        // Reopen by keyboard after the change, click Clear, and close modal.
        try await trigger.focus()
        try await page.keyboard.press("Enter")
        try await expect(anchorModal).toHaveCount(1)
        try await anchorModal.locator("[data-graph-anchor-clear='true']").click()
        try await anchorModal.locator("[data-dialog-close='true']").click()
        try await expect(anchorModal).toHaveCount(0)

        // Trigger must still survive after Clear with all script/hue attributes cleared.
        try await expect(trigger).toHaveCount(1)
        #expect(try await anchorCard.getAttribute("data-title-writing-mode") == nil)
        #expect(try await anchorCard.getAttribute("data-title-dir") == nil)
        #expect(try await anchorCard.getAttribute("data-family-hue") == nil)
        try await expect(trigger).toHaveAttribute("aria-label", "Choose anchor record")
        // Verify keyboard reopen still works after Clear.
        try await trigger.focus()
        try await page.keyboard.press("Enter")
        try await expect(anchorModal).toHaveCount(1)
        try await page.keyboard.press("Escape")
        try await expect(anchorModal).toHaveCount(0)

        // 2. RTL (ara, yellow hue) pinned result -> switch to LTR (eng, blue hue).
        try await page.openHydrated(Self.query(["mention-of"], record: rtlPath))
        try await expect(trigger).toHaveCount(1)
        try await expect(anchorCard).toHaveAttribute("data-title-dir", "rtl")
        try await expect(anchorCard).toHaveAttribute("data-family-hue", "yellow")
        try await trigger.focus()
        try await page.keyboard.press("Enter")
        try await expect(anchorModal).toHaveCount(1)
        try await recordInput.fill(ltrTarget.suffix)
        try await expect(ltrOption.first, timeout: .seconds(10)).toBeVisible()
        try await ltrOption.first.click()
        try await anchorModal.locator("[data-dialog-close='true']").click()
        try await expect(anchorModal).toHaveCount(0)
        try await expect(trigger).toHaveCount(1)
        try await expect(anchorCard).toHaveAttribute("data-title-dir", "ltr")
        try await expect(anchorCard).toHaveAttribute("data-family-hue", "blue")
        try await page.expectNoErrors()
      }
      try await cleanUp()
    } catch {
      do { try await cleanUp() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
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
