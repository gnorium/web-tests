import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The testament form is the record page in edit mode (user, 2026-09-28):
/// the work first, then the tree's one new node, its Carrier first, then its
/// levels' fields in one stack, unheaded (user, 2026-10-01)—an edition's
/// Publication, a copy's Acquisition (holding institution, call number,
/// copy label) and its Production, a Digitization—each level's description
/// fields first (`TestamentLabel`, user, 2026-10-03): a publication's
/// and a digitization's agents and date before its place, a Production's
/// event as an imprint gives it (place, agents, date); the carrier saying which of
/// Publication and Production shows; no card, no level or group named, no
/// Creation, no type check. An overture's Revise page is its record as its
/// page draws it, each testament's row open on those fields. A level dated
/// before the
/// work is warned of as it is
/// typed, never refused. On Submit Testament nothing is submitted (the
/// submit event is dispatched by hand, which runs the form's script but
/// never posts); the revise test posts a revision of its own scratch
/// overture and removes both. Needs a signed-in account, made for the test
/// and removed after.
///
/// `GNORIUM_SCREENSHOT_DIR` set, it saves what it sees there.
@Suite("Testament levels")
struct TestamentLevelsTests {
  static let form = "/mission-control/submit/testament"

  @Test(arguments: gnorium.engines, Layout.allCases)
  func theWorkThenItsLevels(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    do {
      try await run(engine: engine, layout: layout, admin: admin)
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  private func shoot(_ page: Page, _ name: String, _ layout: Layout) async throws {
    guard let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] else { return }
    try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("levels-\(layout)-\(name).png"))
  }

  /// Chosen as a reader chooses in a long list: the menu opened, the
  /// option's name typed into its search, the match clicked.
  private func choose(_ value: String, _ display: String, in dropdown: Locator) async throws {
    try await dropdown.locator(".dropdown-trigger").click()
    try await dropdown.locator(".dropdown-search-input .search-input").fill(display)
    try await dropdown.locator(".dropdown-option[data-value='\(value)']").filter(visible: true).first.click()
  }

  private func run(engine: BrowserEngine, layout: Layout, admin: TestAdmin) async throws {
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
      try await page.openHydrated(Self.form)
      let form = page.locator(".submit-testament-form")
      try await shoot(page, "top", layout)

      // The work, whole and first; then the levels, in the tree's order,
      // each level's description fields first: an edition's statement, its
      // agents and date, then its place (its Forms are derived, never typed); a copy's Acquisition, then
      // its Production as an imprint gives it (place, agents, date); a
      // digitization's provider, agents and date, then its place and its own
      // fields; its URL in its Source accordion after them.
      let order = try await form.evaluate(
        """
        (form) => {
          const at = (selector) => form.querySelector(selector);
          const chain = [
            // Voices in identity order (user, 2026-11-03): after its class.
            '#work-language', '#work-title', '#work-class', "[data-item-list='work-voice']", "[data-item-list='work-place']",
            "[name='year']", "[data-item-list='work-genre']", '#testament-carrier',
            ".activity-statement-view[data-as-namespace='publication']", '#work-edition',
            "[data-item-list='as-publication']", "[name='as-publication-year']", "[data-item-list='as-publication-place']",
            '#testament-copy-label', ".activity-statement-view[data-as-namespace='production']",
            ".activity-statement-view[data-as-namespace='reproduction']", "[name='provider-dropdown']",
            "[data-item-list='as-reproduction']", "[data-item-list='as-reproduction-place']",
            // The leaf's URL in its Metadata again (user, 2026-11-11).
            '#testament-source-url', '#testament-digitization-license',
          ];
          for (let i = 1; i < chain.length; i++) {
            const a = at(chain[i - 1]), b = at(chain[i]);
            if (!a || !b) return 'missing ' + (a ? chain[i] : chain[i - 1]);
            if (!(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING)) return chain[i] + ' before ' + chain[i - 1];
          }
          for (const kind of ['publication', 'production', 'reproduction']) {
            const block = at(`.activity-statement-view[data-as-namespace='${kind}']`);
            const place = `[data-item-list='as-${kind}-place']`, agents = `[data-item-list='as-${kind}']`;
            const year = `[name='as-${kind}-year']`;
            const parts = (kind === 'production' ? [place, agents, year] : [agents, year, place])
              .map((s) => block.querySelector(s));
            if (parts.some((p) => !p)) return kind + ' lacks a part';
            if (!(parts[0].compareDocumentPosition(parts[1]) & Node.DOCUMENT_POSITION_FOLLOWING)
              || !(parts[1].compareDocumentPosition(parts[2]) & Node.DOCUMENT_POSITION_FOLLOWING)) return kind + ' out of order';
          }
          return 'ok';
        }
        """
      ).string
      #expect(order == "ok", "\(order ?? "")")
      // No card, no rule: the levels' groups are fields of the one node.
      try await expect(form.locator(".bibliographic-level-divider, .accordion-divider"))
        .toHaveCount(0)
      let draft = form.locator("[data-submission-draft='true']")
      // The carrier shows the one event it calls for: a print its
      // Publication, a manuscript its Production; a Digitization always.
      let carrier = form.locator(".dropdown-view:has(#testament-carrier)")
      let block = { (kind: String) in draft.locator(".activity-statement-view[data-as-namespace='\(kind)']") }
      // (Chosen once each: choosing the chosen value again clears it.)
      try await choose("manuscript", "Manuscript", in: carrier)
      try await expect(block("production")).toBeVisible()
      try await expect(block("publication")).toBeHidden()
      try await choose("print", "Print", in: carrier)
      try await expect(block("publication")).toBeVisible()
      try await expect(block("production")).toBeHidden()
      try await expect(block("reproduction")).toBeVisible()
      // No group is headed: the fields say what they are.
      try await expect(draft.locator(".metadata-group-title")).toHaveCount(0)
      try await expect(form.locator("[data-as-namespace='creation']")).toHaveCount(0)
      try await expect(form.locator(".section-legend").filter(hasText: "Provision")).toHaveCount(0)

      // The copy's Acquisition, whatever the carrier.
      let acquisition = draft.locator(".testament-metadata-acquisition")
      try await expect(acquisition).toBeVisible()
      try await expect(form.locator("#testament-copy-label")).toBeVisible()
      try await expect(acquisition.locator("input[name='holding-institution-dropdown']")).toHaveCount(1)
      try await expect(acquisition.locator(".section-legend").filter(hasText: "Call number")).toBeVisible()
      try await expect(form.locator("input[name='as-production-place-item1-text-input']")).toHaveCount(1)

      // The date check: a publication before the work is warned of under
      // its date, and the warning goes when the date is mended.
      _ = try await form.evaluate(
        """
        (form) => {
          for (const id of ['#work-year-qualifier', '#as-publication-year-qualifier']) {
            const input = form.querySelector(id);
            input.value = 'exact';
            input.dispatchEvent(new Event('change', { bubbles: true }));
          }
          return true;
        }
        """)
      try await form.locator("input[name='year']").fill("1600")
      let publicationYear = form.locator("input[name='as-publication-year']")
      try await expect(publicationYear).toBeVisible()
      try await publicationYear.fill("1590")
      let warning = form.locator(
        ".activity-statement-date-check[data-date-check='publication'] .field-validation-message-view[data-status='warning']")
      try await expect(warning).toBeVisible()
      try await expect(warning).toContainText("Earlier than the work's date")
      // Under the publication's own date.
      let yearBox = try await publicationYear.boundingBox()
      let warningBox = try await warning.boundingBox()
      #expect((yearBox?.maxY ?? .infinity) <= (warningBox?.minY ?? 0), "the warning is not under the date")
      _ = try await warning.evaluate("(el) => { el.scrollIntoView({ block: 'center' }); return true; }")
      try await shoot(page, "warning", layout)
      try await publicationYear.fill("1610")
      try await expect(warning).toHaveCount(0)

      // What the form posts: active nodes first (publication, production,
      // reproduction), then held default-out nodes (division, impression,
      // issue) as empty slots; the server canonicalizes and sorts by rank.
      let posted = try await form.evaluate(
        """
        (form) => {
          // The page's own check would stop an unfinished form's submit
          // before its script writes the JSON: this reads the script alone.
          form.removeAttribute('novalidate');
          form.dispatchEvent(new Event('submit', { cancelable: true }));
          return form.querySelector(".testament-metadata-view[data-editable='true'] .activity-statements-json").value;
        }
        """
      ).string ?? ""
      let statements = try JSONSerialization.jsonObject(with: Data(posted.utf8)) as? [[String: Any]] ?? []
      #expect(
        statements.map { $0["kind"] as? String }
          == ["publication", "production", "reproduction", "division-publication", "manufacture", "distribution"])
      #expect(statements.first?["year"] as? Int == 1610)
      #expect(statements.allSatisfy { $0["type"] == nil }, "No creation, no provision tag.")

      try await page.expectNoErrors()
      try await page.expectArtifactsUnclipped()
    }
  }

  /// A Reference's identifier links where its scheme resolves it, as it is
  /// typed (user, 2026-11-08): an open-link icon inside the identifier's
  /// field that opens the URL in a new tab (user, 2026-11-10), right after
  /// the identifier and not at the field's end (user, 2026-11-11: there
  /// "it just gets missed"); gone as the identifier is cleared, and for a
  /// scheme with no resolver. A row added by "+ Reference" links as the
  /// first does, and its tooltips show as the first's do (user,
  /// 2026-11-11: "none of the reference tooltips work on hover").
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aReferenceLinksWhereItsSchemeResolvesIt(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    do {
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated(Self.form)
        let form = page.locator(".submit-testament-form")
        try await choose("print", "Print", in: form.locator(".dropdown-view:has(#testament-carrier)"))
        let live = ":not([data-item-template] *)"
        let row = form.locator("[data-item-list='citation-number'] [data-item-section='true']\(live)").first
        let scheme = row.getByRole(.combobox, name: "Scheme")
        let identifier = row.locator("input[name='citation-number-item1-text-input']")
        let link = row.locator(".identifier-link-view")
        try await expect(link).toBeHidden()
        try await scheme.fill("HathiTrust")
        try await expect(row.locator("input[name='citation-number-item1-dropdown']")).toHaveValue("hathitrust")
        try await identifier.fill(" 001234567 ")
        let url = "https://catalog.hathitrust.org/Record/001234567"
        try await expect(link).toBeVisible()
        try await expect(link.locator("a")).toHaveAttribute("href", url)
        try await expect(link.locator("a")).toHaveAttribute("target", "_blank")
        // Right after the identifier: 8 from where its text ends, far from the field's end.
        let gaps = try await page.evaluate("""
          (() => {
            const row = document.querySelector("[data-item-list='citation-number'] [data-item-section='true']:not([data-item-template] *)");
            const input = row.querySelector("input[name='citation-number-item1-text-input']");
            const link = row.querySelector(".identifier-link-view").getBoundingClientRect();
            const style = getComputedStyle(input);
            const canvas = document.createElement("canvas").getContext("2d");
            canvas.font = `${style.fontWeight} ${style.fontSize} ${style.fontFamily}`;
            const box = input.getBoundingClientRect();
            const textEnd = box.left + parseFloat(style.borderLeftWidth) + parseFloat(style.paddingLeft) + canvas.measureText(input.value).width;
            return JSON.stringify({after: Math.round(link.left - textEnd), toEnd: Math.round(box.right - link.right)});
          })()
          """).string ?? ""
        let gap = try JSONSerialization.jsonObject(with: Data(gaps.utf8)) as? [String: Int] ?? [:]
        #expect(abs((gap["after"] ?? -100) - 8) <= 2, "The icon is not right after the identifier: \(gaps)")
        // At the field's end it stood 13 from the edge; a phone's field leaves it less room than a desktop's.
        #expect((gap["toEnd"] ?? 0) > 24, "The icon is still at the field's end: \(gaps)")
        try await expect(row.locator(".link-external, .link-external-icon")).toHaveCount(0)
        // Cleared, it goes; a scheme with no resolver links nothing.
        try await identifier.fill("")
        try await expect(link).toBeHidden()
        try await scheme.fill("STC")
        try await identifier.fill("22275")
        try await expect(link).toBeHidden()
        // Its scheme picked again, it comes back at once.
        try await scheme.fill("HathiTrust")
        try await expect(link.locator("a")).toHaveAttribute("href", "https://catalog.hathitrust.org/Record/22275")
        // A row added by "+ Reference" links as the first does.
        try await form.locator("[data-item-list='citation-number'] .item-add-btn").first.click()
        let added = form.locator("[data-item-list='citation-number'] [data-item-section='true']\(live)").nth(1)
        try await added.getByRole(.combobox, name: "Scheme").fill("OCLC")
        try await added.locator("input[name='citation-number-item2-text-input']").fill("12345678")
        try await expect(added.locator(".identifier-link-view a"))
          .toHaveAttribute("href", "https://www.worldcat.org/oclc/12345678")
        // Its tooltips are its own: a row cloned from a bound template is bound again.
        let bubble = page.locator(".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content")
        // Its Scheme's and its Identifier's (its scheme's Information is closed, its own hidden).
        for trigger in [
          added.locator(".combobox-label .tooltip-trigger").first,
          added.locator(".text-input-view:has(input[name='citation-number-item2-text-input']) .tooltip-trigger").first,
        ] {
          try await trigger.hover()
          try await expect(bubble).toBeVisible()
          try await page.mouse.move(x: 0, y: 0)
          try await expect(bubble).toHaveCount(0)
        }
        try await page.expectNoHorizontalOverflow()
        try await page.expectNoErrors()
      }
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  /// A manuscript's overture, revised: no edition, its Production shown
  /// and posted as it stands, its Acquisition shown and posted.
  @Test(arguments: gnorium.engines, Layout.allCases)
  func aRevisedManuscriptKeepsItsProductionAndItsAcquisition(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let submission = UUID().uuidString
    let figurant = UUID().uuidString
    let overture = UUID().uuidString
    func remove() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM revisions WHERE revisable_id = '\(overture)';
        DELETE FROM bibliographic_overtures WHERE id = '\(overture)';
        UPDATE bibliographic_figurants SET discarded_at = now(), discarded_by = '\(admin.username)' WHERE id = '\(figurant)';
        COMMIT;
        """)
    }
    do {
      let user = try admin.column("id")
      let statements = """
        [{"kind":"production","places":["Web tests scriptorium"],"agents":[{"role":"scribe","name":"Web Tests Scribe"}],"year":1601}]
        """
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO submissions (id, user_id) VALUES ('\(submission)', '\(user)');
        INSERT INTO bibliographic_figurants (id, batch_id, source_url, source_type, language, processing_status, title, class, year)
          VALUES ('\(figurant)', '\(submission)', 'https://example.org/web-tests/levels', 'iiif-manifest', 'eng', 'pending',
            'Web tests levels \(overture.prefix(8))', 'manuscript', 1623);
        INSERT INTO bibliographic_overtures (id, batch_id, bibliographic_figurant_id, source_url, source_type, language, processing_status, title, class,
          year_qualifier, era, year, provider, holding_institution, copy_label, call_number_json, activity_statements_json, carrier)
          VALUES ('\(overture)', '\(submission)', '\(figurant)', 'https://example.org/web-tests/levels', 'iiif-manifest', 'eng', 'pending',
            'Web tests levels \(overture.prefix(8))', 'manuscript', 'exact', 'anno_domini', 1623, 'folger_shakespeare_library',
            'folger_shakespeare_library', 'Web tests copy 9', '{"scheme":"stc","identifier":"22273"}', '\(statements)', 'manuscript');
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated("/mission-control/overtures/bibliographic/\(overture)/revise")
        // The overture's record as its page draws it, its testaments' rows
        // open on their fields: the manuscript's Production shows, its
        // Publication does not.
        // On Revise, metadata accordions start collapsed (`a80a7fd6a`);
        // expand the manuscript row's Metadata accordion to inspect its fields.
        let form = page.locator(".revise-bibliographic-object")
        try await form.locator(".record-node-view .metadata-accordion > .accordion-details > .accordion-summary").first.click()
        let copy = form.locator(".activity-statement-view[data-as-namespace='production']")
        try await expect(copy).toBeVisible()
        try await expect(form.locator(".activity-statement-view[data-as-namespace='publication']")).toBeHidden()
        let acquisition = form.locator(".testament-metadata-acquisition")
        let label = form.locator("#testament-copy-label")
        try await expect(label).toBeVisible()
        try await expect(label).toHaveValue("Web tests copy 9")
        try await expect(acquisition.locator("input[name='call_number_value']")).toHaveValue("22273")
        try await expect(acquisition.locator("input[name='holding_institution']")).toHaveValue("folger_shakespeare_library")
        try await expect(copy.locator("input[name='as-production-place-item1-text-input']")).toHaveValue("Web tests scriptorium")
        try await shoot(page, "revise-manuscript", layout)
        try await label.fill("Web tests copy 10")

        try await form.locator(".revision-form button[type='submit']").click()
        // The post answers with a redirect off the form.
        var left = false
        for _ in 0..<60 where !left {
          left = !(try await page.url()).contains("/revise")
          if !left { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(left, "The revision was not posted.")
      }
      let content = try TestAdmin.query(
        "SELECT content_json FROM revisions WHERE revisable_id = '\(overture)' ORDER BY created_at DESC LIMIT 1")
      let json = try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] ?? [:]
      #expect(json["copyLabel"] as? String == "Web tests copy 10", "Its copy label is posted and kept.")
      #expect(json["holdingInstitution"] as? String == "folger_shakespeare_library")
      #expect((json["callNumber"] as? [String: Any])?["identifier"] as? String == "22273", "Its call number is kept.")
      let kept = (json["activityStatements"] as? [[String: Any]] ?? []).first { $0["kind"] as? String == "production" }
      #expect(kept?["places"] as? [String] == ["Web tests scriptorium"], "Its production is posted as it stands.")
      #expect(kept?["year"] as? Int == 1601)
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }
}
