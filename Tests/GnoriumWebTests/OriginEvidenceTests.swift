import Foundation
import Testing
import WebTests
import WebTestsTesting

/// An origin's evidence (design-notes/origin-evidence.md, user 2026-11-01):
/// on an overture's Revise page an origin's "+ Citation" asks for a Citation box,
/// filled by selecting a sentence and its form in the permitted
/// testament’s reader. Suggest stores the anchor, the thread’s line
/// names it "Origin 2 › Support 1 › Citation 1", and the revision's page
/// draws the quote under its origin. A madrigal carrying that origin:
/// Permit refuses it while its quote names no permitted testament's page;
/// with the quote in place it publishes it, and the record's page draws
/// the quote under its origin.
///
/// Indexes the scratch testament only in the private quotes service
/// shared by this test run and its server.
@Suite("Origin evidence", .serialized)
struct OriginEvidenceTests {
  static let words = "Whole quartos of scratch evidence stand on this page."

  static func tei(image: String) -> String {
    let text = words.dropLast().split(separator: " ").enumerated().map { i, word in
      #"<w xml:id="w1.\#(i + 1)">\#(word)</w>"#
    }.joined(separator: " ")
    return #"<TEI><text><body><pb n="1" facs="\#(image)/full/1300,/0/default.jpg"/><p><s>\#(text)<pc>.</pc></s></p></body></text></TEI>"#
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aQuoteIsAddedToAnOriginAndPermitted(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    guard let quotes = WebTestServer.target.quotes else {
      try Test.cancel("This test needs the managed server and gnorium-python's .venv for a private quote index.")
    }
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    let path = "/origin-evidence-\(suffix).json"
    let fixture = try await FixtureServer.imagedManifest(at: path)
    defer { fixture.stop() }
    let source = fixture.baseURL + path
    let image = source + "/page-1"
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    var reading: ScratchReading?
    var revisedOverture: ScratchOverture?
    func clean() {
      if let revisedOverture {
        _ = try? TestAdmin.query(
          """
          BEGIN;
          DELETE FROM locutions WHERE locutable_id = '\(revisedOverture.overtureID)';
          DELETE FROM revisions WHERE revisable_id = '\(revisedOverture.overtureID)';
          COMMIT;
          """)
        revisedOverture.remove()
      }
      if let reading {
        let record = reading.work.recordID
        _ = try? TestAdmin.query(
          """
          BEGIN;
          DELETE FROM locutions WHERE locutable_id = '\(reading.madrigalID)';
          DELETE FROM revisions WHERE revisable_id = '\(reading.madrigalID)';
          DELETE FROM inferred_citation_jobs WHERE record_id = '\(record)';
          DELETE FROM biblio_record_origin_quote_roles WHERE quote_id IN (SELECT id FROM biblio_record_origin_quotes
            WHERE origin_id IN (SELECT id FROM biblio_record_origins WHERE biblio_record_id = '\(record)'));
          DELETE FROM biblio_record_origin_quotes WHERE origin_id IN
            (SELECT id FROM biblio_record_origins WHERE biblio_record_id = '\(record)');
          DELETE FROM biblio_record_origin_relations WHERE origin_id IN
            (SELECT id FROM biblio_record_origins WHERE biblio_record_id = '\(record)');
          DELETE FROM biblio_record_origins WHERE biblio_record_id = '\(record)';
          DELETE FROM biblio_record_vignettes WHERE biblio_record_id = '\(record)'
            AND id <> '\(reading.work.versionID)';
          COMMIT;
          """)
        reading.remove()
      }
      if let testament {
        _ = try? TestAdmin.query(
          """
          DELETE FROM survey_frames WHERE witness_id = (SELECT bibliographic_figurant_id FROM bibliographic_overtures
            WHERE id = '\(testament.reading.work.overtureID)');
          """)
      }
      testament?.remove()
    }
    do {
      // The testament quoted: permitted, its version indexed.
      let quoted = try ScratchTestament(owner: admin, tei: Self.tei(image: image), sourceURL: source)
      testament = quoted
      let witness = try TestAdmin.query(
        "SELECT upper(bibliographic_figurant_id::text) FROM bibliographic_overtures WHERE id = '\(quoted.reading.work.overtureID)';"
      ).trimmingCharacters(in: .whitespacesAndNewlines)
      try await quotes.index([
        "biblio_record_id": quoted.reading.work.recordID, "version_id": quoted.versionID,
        "testament_id": witness, "language_code": "eng",
        "permitted_at": ISO8601DateFormatter().string(from: Date()), "permitter_id": try admin.column("id"),
        "images": [["image_id": image, "tei_xml": Self.tei(image: image)]],
      ])
      // Its image 1, as its survey numbers it, read in its permitted
      // version: what a quote's image number is found on.
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO survey_frames (id, witness_id, ordinal, label, frame_url)
          VALUES (gen_random_uuid(), '\(witness)', 1, '1', '\(image)/full/1300,/0/default.jpg');
        UPDATE biblio_record_vignettes SET page_readings_json = json_build_object('\(image)', gen_random_uuid())::text
          WHERE id = '\(quoted.versionID)';
        COMMIT;
        """)

      // The overture revised: two typed origins, the second to be quoted.
      let scratch = try ScratchOverture(owner: admin, sealed: false)
      revisedOverture = scratch
      func step(_ title: String) -> String {
        #"{"id":"\#(UUID().uuidString)","relations":["based_on"],"typed":{"title":"\#(title)","voices":[]},"origins":[]}"#
      }
      _ = try TestAdmin.query(
        """
        UPDATE bibliographic_overtures
          SET origins_json = '[\(step("Web tests source one")),\(step("Web tests source two"))]',
            provider = 'British Library'
          WHERE id = '\(scratch.overtureID)';
        """)
      let overture = scratch.path
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated("\(overture)/revise")
        let field = page.locator("[data-revise-form] .origin-field-view")
        let rows = field.locator("[data-origin-row='true']")
        try await expect(rows).toHaveCount(2)
        let second = rows.nth(1)
        let secondKey = try #require(try await second.getAttribute("data-origin-key"))
        // Open the second origin step's modal from the live DAG.
        try await field.locator(".origin-dag-node[data-origin-step-key='\(secondKey)']").click()
        try await expect(second.locator("dialog.origin-field-modal")).toHaveAttribute("open")
        // Open Supported by inside the step modal if closed.
        let supSummary = second.locator(".supported-by-accordion > .accordion-details > .accordion-summary").first
        let add = second.locator(".supported-by-actions .supported-by-add")
        if !(try await add.isVisible()) { try await supSummary.click() }
        try await expect(add).toHaveText("Support")
        try await expect(add).toHaveAttribute("aria-label", "Add support")
        try await add.click()
        let citation = second.locator(".supported-by-list > .supported-by-group")
        let card = citation.locator(".evidence-source-view")
        try await expect(card).toHaveCount(1)
        // Its record field in place (it is asked for as the box comes),
        // so nothing moves under the next press.
        try await expect(card.locator(".quote-passage-record .origin-record-field-view"), timeout: .seconds(15))
          .toHaveCount(1)
        // Removed by its own "− Citation", added again.
        try await citation.locator(".quote-passage-actions .quote-passage-citation-remove").click()
        try await expect(card).toHaveCount(0)
        try await add.click()
        try await expect(card).toHaveCount(1)
        try await expect(card.locator(".quote-passage-record .origin-record-field-view"), timeout: .seconds(15))
          .toHaveCount(1)
        try await expect(rows.nth(0).locator(".supported-by-citation")).toHaveCount(0)
        // Support uses Citation. The quote's own accordion uses Source.
        try await expect(card.locator(".source-accordion-view .accordion-title").first).toHaveText("Citation")
        // Once the source has been permitted the server refuses a typed
        // copy. Select the actual record and mark a word on its page.
        _ = try await card.evaluate(
          """
          (box) => {
            const record = box.querySelector(".quote-passage-record input[name$='-record']");
            record.value = '\(quoted.reading.work.recordID)';
            record.dispatchEvent(new Event("change", { bubbles: true }));
            return true;
          }
          """)
        let reader = card.locator(".quote-passage-reader .artifact-markup")
        try await expect(reader.locator(".tei-word[data-word-id='w1.2']"), timeout: .seconds(20)).toBeAttached()
        _ = try await reader.evaluate(
          """
          (root) => {
            const words = root.querySelectorAll(".tei-word");
            const range = document.createRange();
            range.setStartBefore(words[0]); range.setEndAfter(words[2]);
            const selection = getSelection();
            selection.removeAllRanges(); selection.addRange(range);
            root.closest(".quote-passage-reader").dispatchEvent(new PointerEvent("pointerup", { bubbles: true }));
            return true;
          }
          """)
        try await expect(card.locator("input[name$='-quote']")).toHaveValue(Self.words)
        try await page.addForm(in: card, from: ".quote-passage-reader .artifact-markup .tei-word[data-word-id='w1.2']")
        try await expect(reader.locator(".tei-word[data-highlight='title']")).toHaveText("quartos")
        try await second.locator(".origin-field-done-step").click()
        try await expect(second.locator("dialog.origin-field-modal")).not.toHaveAttribute("open")
        try await page.expectNoHorizontalOverflow()
        if let folder = ProcessInfo.processInfo.environment["NOTE_SCREENSHOTS"] {
          _ = try await field.evaluate("(el) => el.scrollIntoView({ block: 'center' })")
          try await page.screenshot(
            to: URL(fileURLWithPath: folder).appendingPathComponent("origin-quote-revise-\(layout).png"))
        }
        try await page.locator("button[type='submit']").filter(hasText: "Suggest").click()
        try await expect(page, timeout: .seconds(20)).toHaveURL("the overture at its locution") { url in
          url.path == overture && (url.fragment ?? "").hasPrefix("revision-")
        }
        let revision = try TestAdmin.query(
          "SELECT upper(id::text) FROM revisions WHERE revisable_id = '\(scratch.overtureID)' ORDER BY created_at DESC LIMIT 1;"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!revision.isEmpty, "no revision was filed")
        // Read into an anchor in the permitted testament, never kept typed.
        let content = try TestAdmin.query("SELECT content_json FROM revisions WHERE id = '\(revision)';")
        #expect(content.contains(quoted.versionID), "the quote is not anchored: \(content)")
        #expect(!content.contains(Self.words), "the typed words were kept: \(content)")
        #expect(content.contains("\"forms\""), "its form carried onto its anchor: \(content)")

        // The thread's line: "Origin 2 › Support 1".
        let line = page.locator(".thread-event-changed").last
        try await expect(line).toBeVisible()
        let text = try await line.evaluate("(el) => el.textContent.replace(/\\s+/g, ' ')")
        let said = text.string ?? ""
        #expect(
          said.contains("Origin 2") && said.contains("Support 1") && !said.contains("Origin 1"),
          "the Changed line does not name Origin 2 › Support 1: \(said)")
        if let folder = ProcessInfo.processInfo.environment["NOTE_SCREENSHOTS"] {
          _ = try await line.evaluate("(el) => el.scrollIntoView({ block: 'center' })")
          try await page.screenshot(
            to: URL(fileURLWithPath: folder).appendingPathComponent("origin-quote-thread-\(layout).png"))
        }

        // The revision's page draws the quote inside its origin step modal.
        try await page.openHydrated("\(overture)/revisions/\(revision)")
        let quoteSlot = ".attestation-quote[data-quote-url*='card=quote']"
        let fieldsSlot = ".attestation-quote[data-quote-url*='card=fields']"
        try await expect(page.locator(".supported-by-view").locator(quoteSlot).first).toBeAttached()
        try await page.expectNoHorizontalOverflow()

        // A madrigal whose origin is the one revised.
        let origins = try TestAdmin.query(
          "SELECT content_json::json -> 'origins' FROM revisions WHERE id = '\(revision)';"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(origins.contains(quoted.versionID), "\(origins)")
        let revisedWitness = try await FixtureServer.imagedManifest(at: "/revised-\(suffix).json")
        defer { revisedWitness.stop() }
        let revisedSource = revisedWitness.baseURL + "/revised-\(suffix).json"
        let revised = try ScratchReading(
          owner: admin, tei: Self.tei(image: revisedSource + "/page-1"), sourceURL: revisedSource)
        reading = revised
        let settled = origins.replacingOccurrences(of: "'", with: "''")
        _ = try TestAdmin.query(
          "UPDATE bibliographic_madrigals SET origins_json = '\(settled)' WHERE id = '\(revised.madrigalID)';")
        let madrigal = revised.path

        // Permit refuses a quote no permitted testament holds.
        let stranger = UUID().uuidString
        _ = try TestAdmin.query(
          """
          UPDATE bibliographic_madrigals SET origins_json = replace(origins_json, '\(quoted.versionID)', '\(stranger)')
            WHERE id = '\(revised.madrigalID)';
          """)
        try await page.openHydrated(madrigal)
        try await page.locator("button[form='madrigal-permit']").click()
        try await expect(page.locator("body"), timeout: .seconds(15)).toContainText("names no testament")
        let refused = try TestAdmin.query(
          "SELECT count(*) FROM biblio_record_vignettes WHERE biblio_record_id = '\(revised.work.recordID)';"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(refused == "1", "the refused Permit published a version")

        // In place, it permits; the record's page lists it under its origin.
        _ = try TestAdmin.query(
          "UPDATE bibliographic_madrigals SET origins_json = '\(settled)' WHERE id = '\(revised.madrigalID)';"
        )
        try await page.openHydrated(madrigal)
        try await page.locator("button[form='madrigal-permit']").click()
        try await expect(page.locator(".mission-control-object-header-status-chip"), timeout: .seconds(15))
          .toHaveText("Permitted")
        try await page.openHydrated(revised.work.path)
        // Open the second origin step's modal from the DAG and verify its Supported by attestation.
        try await page.locator(".origin-view .origin-dag-node").filter(hasText: "Web tests source two").first.click()
        let openModal = page.locator(".origin-view dialog.origin-step-modal[open]")
        try await expect(openModal).toHaveCount(1)
        let evidence = openModal.locator(".supported-by-view")
        // One citation renders its source fields once, then one reader
        // for each sentence selection. Both use AttestationView.
        try await expect(evidence.locator(".supported-by-citation")).toHaveCount(1)
        try await expect(evidence.locator(fieldsSlot)).toHaveCount(1)
        let quote = evidence.locator(quoteSlot)
        try await expect(quote).toHaveCount(1)
        for selector in [".supported-by-accordion", ".supported-by-support", ".supported-by-source"] {
          let details = evidence.locator("\(selector) > .accordion-details").first
          if try await details.getAttribute("open") == nil {
            try await details.locator(":scope > .accordion-summary").click()
            try await expect(details).toHaveAttribute("data-open-finished", "true")
          }
        }
        _ = try await quote.evaluate("(box) => { box.scrollIntoView({block:'center', behavior:'instant'}); return true; }")
        try await expect(quote, timeout: .seconds(15)).toHaveAttribute("data-loaded", "true")
        try await expect(quote.locator(".artifact-view").first).toBeVisible()
        let selectedPage = quote.locator(".artifact-markup .tei-page[data-active='true']")
        try await expect(selectedPage).toHaveAttribute("data-service-id", image)
        try await expect(selectedPage.locator("[data-highlight='title']")).toHaveText("quartos")
        // Under the second origin, the first has none.
        try await expect(openModal).toContainText("Web tests source two")
        try await expect(openModal).not.toContainText("Web tests source one")
        try await expect(page.locator(".origin-view .supported-by-view").locator(quoteSlot)).toHaveCount(1)
        if let folder = ProcessInfo.processInfo.environment["NOTE_SCREENSHOTS"] {
          try await page.screenshot(
            to: URL(fileURLWithPath: folder).appendingPathComponent("origin-quote-record-\(layout).png"))
        }
        try await page.keyboard.press("Escape")
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      clean()
      try await admin.remove(after: error)
    }
    clean()
    try await admin.remove()
  }
}
