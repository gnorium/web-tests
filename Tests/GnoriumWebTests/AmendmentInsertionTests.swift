import Foundation
import Testing
import WebTests
import WebTestsTesting

/// An amendment inserts a level as an overture's fields do (user, 2026-10-03): a
/// node's "+ Testament" adds a new child at the next level after the ones it
/// has (an volume under an edition holding its copy: 1.2), and the copy
/// is moved into it by the outline's own moves. The new node's "−
/// Testament" takes it out again. Left empty it stops the amendment with
/// Submit Testament's words; filled, it names its row, and the reopened
/// object carries the tree with the volume over the copy, named for it,
/// its fields the palinode's (the object's first state, no revision), and
/// its Permit publishes that tree. An amendment is one node's act (user,
/// 2026-10-22). The scratch work's tree is made an edition › copy ›
/// digitization.
@Suite("Amendment insertion", .serialized)
struct AmendmentInsertionTests {
  @Test(arguments: gnorium.engines, Layout.allCases)
  func aVolumeIsInsertedUnderAnEdition(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin, sourceURL: fixture.baseURL + "/manifest.json")
    let record = work.recordID
    func clean() {
      // Its Palinodes are submitted input, frozen: they stay.
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM inferred_citation_jobs WHERE record_id = '\(record)';
        DELETE FROM biblio_record_vignettes WHERE biblio_record_id = '\(record)' AND id <> '\(work.versionID)';
        DELETE FROM revisions WHERE revisable_id IN
          (SELECT id FROM bibliographic_madrigals WHERE biblio_record_id = '\(record)' AND id <> '\(work.madrigalID)');
        DELETE FROM bibliographic_madrigals WHERE biblio_record_id = '\(record)' AND id <> '\(work.madrigalID)';
        COMMIT;
        """)
    }
    do {
      // A printed witness with a copy: a volume node is offered
      // for it, and its copy hangs from its edition.
      let stood = try TestAdmin.query(
        "SELECT shape_json FROM biblio_record_vignettes WHERE id = '\(work.versionID)';")
      let figurant = try #require(
        stood.firstMatch(of: /"edition-([0-9A-F-]+)"/).map { String($0.1) }, "\(stood)")
      _ = try TestAdmin.query(
        """
        UPDATE biblio_record_vignettes
          SET metadata_json = replace(replace(metadata_json, 'https://example.org/web-tests', '\(fixture.baseURL)/manifest.json'), '"class":"report"', '"class":"report","carrier":"print","copyLabel":"Copy 1"'),
            -- A copy node of its own UUID over the manifest; every node
            -- it had keeps its own.
            shape_json = jsonb_set(
              shape_json::jsonb || jsonb_build_object('copy-\(figurant)', jsonb_build_object(
                'parent', 'edition-\(figurant)', 'position', 0, 'uuid', '\(UUID().uuidString)')),
              '{manifest-\(figurant),parent}', '"copy-\(figurant)"')::text
          WHERE id = '\(work.versionID)';
        """)
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated("\(work.path)/amendments/new")
        let edition = page.locator(".outliner-item[data-outliner-id^='edition-']:not([data-testament-draft])")
        let copy = page.locator(".outliner-item[data-outliner-id^='copy-']:not([data-testament-draft])")
        let division = page.locator(".outliner-item[data-outliner-id='division-new']")
        // The tree's one row of steppers adds and takes out (user,
        // 2026-11-03).
        let stepper = TreeStepper(page, tree: "testament-outliner")
        // The witness the nodes are named for.
        let editionID = try #require(try await edition.first.getAttribute("data-outliner-id"))
        let witness = String(editionID.dropFirst("edition-".count))
        func shape() async throws -> String {
          try await page.locator("input[name='shape']").first.inputValue()
        }
        func number(_ item: Locator) -> Locator {
          item.locator(":scope > .outliner-row .record-node-number").first
        }

        // "+ Testament 1.2." under the edition, after its copy, as it looks
        // everywhere; a new node out of the outline until it is asked for.
        try await expect(division).toBeHidden()
        try await expect(page.locator("#testament-outliner .outliner-item[data-testament-draft='true']"))
          .toHaveCount(0)
        #expect(try await stepper.choose("add", "Add testament 1.2."))
        try await expect(stepper.addButton).toHaveText("Testament 1.2.")

        // A new child at the next level, after the one it has: 1.2, the
        // copy still 1.1.
        try await stepper.add("Add testament 1.2.")
        try await expect(division).toBeVisible()
        try await expect(number(division)).toHaveText("1.2")
        try await expect(number(copy)).toHaveText("1.1")
        // The amendment's one testament: the others' fields frozen, and a
        // new node offered only under it.
        try await expect(edition.locator(":scope > .outliner-row .testament-outliner-node"))
          .toHaveAttribute("data-testament-frozen", "true")
        let offered = try await stepper.choices("add")
        #expect(!offered.isEmpty && offered.allSatisfy { $0.hasPrefix("Add testament 1.2.") }, "\(offered)")
        try await expect(page.locator(".testament-outliner-hint[data-hint='add']")).toBeVisible()

        // Taken out again by "− Testament 1.2.".
        try await stepper.remove("Remove testament 1.2.")
        try await expect(division).toBeHidden()
        try await expect(stepper.addButton).toBeEnabled()
        #expect(!(try await shape()).contains("division-"))

        // In again, and the copy moved into it: picked up by its grip, moved
        // after it, put under it.
        try await stepper.add("Add testament 1.2.")
        try await expect(number(division)).toHaveText("1.2")
        let grip = copy.locator(":scope > .outliner-row .outliner-handle").first
        // The grip a medium button's target, a size down on a phone (user,
        // 2026-11-01): 40 wide, 32 on a phone.
        let gripSize = try await grip.evaluate(
          "el => { const r = el.getBoundingClientRect(); return Math.round(r.width) + 'x' + Math.round(r.height); }")
        #expect(gripSize.string == (layout == .phone ? "32x32" : "40x40"), "\(gripSize)")
        // Space picks it up: a press on its marker folds it (user, 2026-11-03).
        try await grip.press("Space")
        try await grip.press("ArrowDown")
        try await grip.press("ArrowRight")
        try await grip.press("Enter")
        try await expect(number(division)).toHaveText("1.1")
        try await expect(number(copy)).toHaveText("1.1.1")
        try await expect(division.locator(":scope > .outliner-list > .outliner-item[data-outliner-id^='copy-']"))
          .toHaveCount(1)
        let moved = try await shape()
        #expect(moved.contains("\"division-new\":{\"parent\":\"edition-\(witness)\""), "\(moved)")
        #expect(moved.contains("\"copy-\(witness)\":{\"parent\":\"division-new\""), "\(moved)")
        try await SubmissionTests.shoot(page, "amendment-volume-over-copy", from: page.locator("#testament-outliner"))

        // Submitted empty: it says what to fill in.
        try await page.locator(".record-actions button[type='submit']").click()
        try await expect(division.locator(":scope > .outliner-footer > .testament-draft-message")).toHaveText(
          "Fill in the division or its place, agents or date, or remove the division.")
        #expect(try await page.url().hasSuffix("/amendments/new"))

        // Filled: its row named by its statement, and submitted as the
        // division inserted over the copy, named for it.
        try await division.locator("[name='division_number']").first.fill("2")
        try await expect(division.locator(":scope > .outliner-row .record-node-heading .node-value-view textarea").first)
          .toHaveValue("Division 2")
        // Its one act: no other testament changed (user, 2026-10-22: one
        // node per object).
        try await page.expectNoHorizontalOverflow()
        try await page.locator(".record-actions button[type='submit']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the reopened madrigal") {
          $0.path.hasPrefix("/mission-control/madrigals/bibliographic/")
        }
        let stored = try TestAdmin.query(
          """
          SELECT shape_json FROM bibliographic_madrigals
            WHERE biblio_record_id = '\(record)' AND id <> '\(work.madrigalID)';
          """
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(stored.contains("\"division-\(witness)\":{\"parent\":\"edition-\(witness)\""), "\(stored)")
        #expect(stored.contains("\"copy-\(witness)\":{\"parent\":\"division-\(witness)\""), "\(stored)")
        #expect(stored.contains("\"edition-\(witness)\""))
        // Its fields are the palinode's, the object's first state: no
        // revision is filed for them (user, 2026-10-31).
        let filed = try TestAdmin.query(
          "SELECT metadata_json FROM bibliographic_palinodes WHERE biblio_record_id = '\(record)';")
        #expect(filed.contains("\"divisionNumber\":\"2\""), "\(filed)")
        let revisions = try TestAdmin.query("SELECT count(*) FROM revisions WHERE revisable_id IN (SELECT id FROM bibliographic_madrigals WHERE biblio_record_id = '\(record)' AND id <> '\(work.madrigalID)');").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(revisions == "0", "the fields are the object's first state")
        try await page.locator("button[form='madrigal-permit']").click()
        try await expect(page.locator(".mission-control-object-header-status-chip"), timeout: .seconds(15)).toHaveText("Permitted")
        let published = try TestAdmin.query("SELECT shape_json FROM biblio_record_vignettes WHERE biblio_record_id = '\(record)' ORDER BY created_at DESC LIMIT 1;").trimmingCharacters(in: .whitespacesAndNewlines)
        // One Permit publishes the reviewed tree: its every node in the
        // place the object holds it, each parent node now keeping its own
        // fields (seeded from its witness, the inserted division's its
        // own: gnorium-server 4de37a73).
        func places(_ json: String) throws -> [String: NSDictionary] {
          let nodes = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
          return nodes.mapValues { node in node.filter { $0.key != "fields" } as NSDictionary }
        }
        #expect(try places(published) == places(stored), "\(published) vs \(stored)")
        #expect(published.contains("\"divisionNumber\":\"2\""), "\(published)")
        let count = try TestAdmin.query("SELECT count(*) FROM biblio_record_vignettes WHERE biblio_record_id = '\(record)';").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(count == "2", "The amendment has one new published version")
        try await page.expectNoErrors()
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      clean()
      work.remove()
      try await admin.remove(after: error)
    }
    clean()
    work.remove()
    try await admin.remove()
  }

  /// Editing an edition's external note while its initial container selector
  /// request is still in flight must keep the edition selected, sibling nodes
  /// frozen, the note dirty, and Submit targeting the edition form once the
  /// delayed container response arrives.
  @Test(arguments: [BrowserEngine.chrome])
  func lateContainerHydrationPreservesEarlierEditionNoteEdit(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            window.__heldContainerResolvers = [];
            window.__holdContainer = true;
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (window.__holdContainer && url.includes('/container')) {
                return new Promise((resolve, reject) => {
                  window.__heldContainerResolvers.push(() => realFetch(input, init).then(resolve, reject));
                });
              }
              return realFetch(input, init);
            };
          })()
          """)
        try await page.openHydrated("\(work.path)/amendments/new")

        let editionNode = page.locator(".testament-outliner-node[data-testament-node^='edition-']").first
        let workNode = page.locator("[data-testament-node='work']").first
        let editionFormID = try #require(try await editionNode.getAttribute("data-testament-form"))

        // Open the edition row if collapsed so its external Note textarea is interactable.
        let editionSummary = editionNode.locator(":scope > .record-node-view > .accordion-view > .accordion-details > .accordion-summary")
        if (try await editionNode.locator(":scope > .record-node-view > .accordion-view > .accordion-details").getAttribute("data-expanded")) == "false" {
          try await editionSummary.click()
        }
        let noteArea = page.locator("textarea[form='\(editionFormID)'][name='edition_note']")
        try await noteArea.fill("Edited while container request was pending.")

        // Edition becomes the amendment subject, work freezes, Submit targets editionFormID.
        try await expect(workNode, timeout: .seconds(10)).toHaveAttribute("data-testament-frozen", "true")
        let submitBtn = page.locator(".record-actions button[type='submit']")
        try await expect(submitBtn).toHaveAttribute("form", editionFormID)

        // Release the delayed initial container response(s).
        let released = try await page.evaluate(
          """
          (() => {
            window.__holdContainer = false;
            const list = window.__heldContainerResolvers.splice(0);
            for (const fn of list) fn();
            return list.length;
          })()
          """, as: Int.self)
        #expect(released >= 1, "Initial container request should have been held and released")
        try await Task.sleep(for: .milliseconds(600))

        // Edition must stay selected, work stays frozen, note stays dirty, Submit targets editionFormID.
        try await expect(workNode).toHaveAttribute("data-testament-frozen", "true")
        try await expect(editionNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(noteArea).toHaveValue("Edited while container request was pending.")
        try await expect(submitBtn).toHaveAttribute("form", editionFormID)
        try await page.expectNoErrors()
      }
    } catch {
      work.remove()
      try await admin.remove(after: error)
    }
    work.remove()
    try await admin.remove()
  }

  /// A canceled amendment submission that injected `data-draft-rows` hidden
  /// inputs must not leave the outliner permanently dirty once the user
  /// restores all edited fields to their original values.
  @Test(arguments: [BrowserEngine.chrome])
  func canceledSubmissionRestoresCleanOutlinerAfterRevertingEdits(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin, sourceURL: fixture.baseURL + "/manifest.json")
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated("\(work.path)/amendments/new")
        let editionNode = page.locator(".testament-outliner-node[data-testament-node^='edition-']").first
        let workNode = page.locator("[data-testament-node='work']").first
        let editionFormID = try #require(try await editionNode.getAttribute("data-testament-form"))

        if (try await editionNode.locator(":scope > .record-node-view > .accordion-view > .accordion-details").getAttribute("data-expanded")) == "false" {
          try await editionNode.locator(":scope > .record-node-view > .accordion-view > .accordion-summary").click()
        }
        let noteArea = page.locator("textarea[form='\(editionFormID)'][name='edition_note']")
        try await noteArea.fill("Temporary edit before canceled submit")
        try await expect(workNode, timeout: .seconds(10)).toHaveAttribute("data-testament-frozen", "true")

        // Trigger a submit that injects `data-draft-rows` in capture phase and
        // is canceled at the form level (as pending container validation does).
        let carriedCount = try await page.evaluate(
          """
          (() => {
            const form = document.getElementById('\(editionFormID)');
            if (!form) return 0;
            const cancel = (e) => { e.preventDefault(); };
            form.addEventListener('submit', cancel, { once: true });
            form.dispatchEvent(new Event('submit', { cancelable: true, bubbles: true }));
            return form.querySelectorAll("input[type='hidden'][data-draft-rows]").length;
          })()
          """, as: Int.self)
        #expect(carriedCount >= 1, "Capture-phase submit should have carried hidden data-draft-rows inputs")

        // Revert the edit back to original empty note.
        try await noteArea.fill("")
        try await expect(workNode, timeout: .seconds(10)).toHaveAttribute("data-testament-frozen", "false")
        try await expect(editionNode).toHaveAttribute("data-testament-frozen", "false")
        try await page.expectNoErrors()
      }
    } catch {
      work.remove()
      try await admin.remove(after: error)
    }
    work.remove()
    try await admin.remove()
  }

  /// Opening a collapsed Support accordion on an existing origin step after
  /// draft restoration populated a dynamically added citation must keep both
  /// the restored record and node without issuing a stale empty-record fetch.
  @Test(arguments: [BrowserEngine.chrome])
  func openingCollapsedSupportAccordionPreservesRestoredCitationSource(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let source = try ScratchWork(owner: admin, sourceURL: fixture.baseURL + "/manifest.json")
    let target = try ScratchWork(owner: admin, sourceURL: fixture.baseURL + "/manifest.json")
    let originStepUUID = UUID().uuidString
    func cleanOrigins() {
      _ = try? TestAdmin.query("DELETE FROM biblio_record_origins WHERE biblio_record_id = '\(target.recordID)';")
    }
    do {
      // Seed an existing origin step on `target` so its Supported by accordion begins closed.
      _ = try TestAdmin.query(
        """
        WITH step AS (
          INSERT INTO biblio_record_origins (id, step_id, biblio_record_id, parent_id, position, target_record_id, typed_json, created_at)
            VALUES (gen_random_uuid(), '\(originStepUUID)', '\(target.recordID)', NULL, 0, '\(source.recordID)', NULL, now())
            RETURNING id)
        INSERT INTO biblio_record_origin_relations (id, origin_id, position, relation)
          SELECT gen_random_uuid(), id, 0, 'translation_of' FROM step;
        """)
      let sourceShape = try TestAdmin.query("SELECT shape_json FROM biblio_record_vignettes WHERE id = '\(source.versionID)';")
      let editionKey = try #require(
        sourceShape.firstMatch(of: /"edition-[0-9A-F-]+":\{[^}]*"uuid":"([0-9A-F-]+)"/).map { String($0.1) }, "\(sourceShape)")

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        let amendPath = "\(target.path)/amendments/new"
        try await page.openHydrated(amendPath)
        try await page.clearActionGateDraft()
        try await page.openHydrated(amendPath)

        let existingOriginKey = try #require(
          try await page.locator(".origin-field-view [data-origin-row='true']").first.getAttribute("data-origin-key"))
        let supportListKey = "\(existingOriginKey)-supported-by"
        let recordFieldName = "\(supportListKey)-sup1-source-record"

        // Seed a kept draft with a dynamically reconstructed citation under the
        // closed Support accordion pointing to `source` and its `editionKey`.
        try await page.writeActionGateDraft(
          #"{"_version":"\#(target.versionID)","rows:supports":"\#(supportListKey)|sup1=","rows:quote-sources":"\#(recordFieldName)|\#(source.recordID)|\#(editionKey)"}"#)

        // Instrument quote-record fetches on reload to verify no empty-record fetch fires when opened.
        try await page.addInitScript(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            window.__emptyQuoteRecordFetches = [];
            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (url.includes('name=\(recordFieldName)') && !url.includes('record=')) {
                window.__emptyQuoteRecordFetches.push(url);
              }
              return realFetch(input, init);
            };
          })()
          """)
        try await page.openHydrated(amendPath)

        // Wait for draft restoration to populate the restored record & node while accordion stays closed.
        let recordInput = page.locator("input[name='\(recordFieldName)']")
        let nodeInput = page.locator("input[name='\(recordFieldName)-node']")
        try await expect(recordInput, timeout: .seconds(15)).toHaveValue(source.recordID)
        try await expect(nodeInput, timeout: .seconds(15)).toHaveValue(editionKey)

        // Open the origin modal and expand its collapsed Supported by accordion.
        _ = try await page.evaluate(
          """
          (() => {
            const view = document.querySelector(".supported-by-view[data-supported-by-key='\(supportListKey)']");
            const summary = view && view.querySelector('.accordion-summary');
            if (summary) summary.click();
            return !!summary;
          })()
          """, as: Bool.self)
        try await Task.sleep(for: .milliseconds(600))

        // Both restored record and node survive and no empty-record request superseded them.
        try await expect(recordInput).toHaveValue(source.recordID)
        try await expect(nodeInput).toHaveValue(editionKey)
        let emptyFetches = try await page.evaluate("window.__emptyQuoteRecordFetches.length", as: Int.self)
        #expect(emptyFetches == 0, "Opening a restored collapsed citation must not issue a stale empty-record fetch")

        try await page.clearActionGateDraft()
        try await page.expectNoErrors()
      }
    } catch {
      cleanOrigins()
      target.remove()
      source.remove()
      try await admin.remove(after: error)
    }
    cleanOrigins()
    target.remove()
    source.remove()
    try await admin.remove()
  }
}
