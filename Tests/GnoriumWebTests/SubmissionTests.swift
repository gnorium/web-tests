import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Submit Testament and Submit Sentiment are the record page in edit mode
/// (user, 2026-09-28): the record field at the head (its placeholder, its
/// label, until one is chosen), the record's fields, then the chronicle tree with the new
/// nodes, open, their fields in their Metadata, each row named by its own
/// fields as they are typed ("—" until then; no level name). A new
/// testament is drawn as the nodes it will become (user, 2026-10-01): a
/// printed one edition › copy › digitization, the copy removable with its
/// "− Testament" (the digitization then under the edition) and put back
/// with the edition's "+ Testament", each node's controls its last row; a
/// manuscript copy › digitization. A copy node left empty
/// blocks submit ("Fill in the copy, its holding institution or its identifier, or remove the copy."). Submit Testament makes
/// records: a chosen biblio-record is one the testament already has, its
/// Submit waits, disabled, and the record's "Submit Amendment" carries what
/// was typed into that record's amendment, the new nodes added to its tree:
/// under an edition a copy and its digitization, the edition's carrier
/// taken, its own edition node out and unposted; nothing goes under a
/// digitization. A new sentiment is founded on a quote in its Source box (its
/// testament's Source URL, its image number, its sentence); a chosen lexico-record takes it by its
/// amendment, as a chosen biblio-record does. A manuscript's citations are its
/// copy's. A biblio-record's page offers its amendment; a lexico-record's, its submission
/// with the record chosen; signed out, each says so in an alert. Each case
/// is submitted, and its evidence and overture read back from the database.
/// A throwaway admin owns the scratch records and every row submitted,
/// removed after.
@Suite("Submission", .serialized)
struct SubmissionTests {
  static let testamentForm = "/mission-control/submit/testament"
  static let sentimentForm = "/mission-control/submit/sentiment"

  /// A screenshot for a person to look at, on a desktop page: the page made
  /// tall enough to hold the tree from `top`, then put back.
  static func shoot(_ page: Page, _ name: String, from top: Locator) async throws {
    guard try await top.evaluate("(el) => window.innerWidth >= 1000").bool == true else { return }
    try await page.setViewport(width: 1400, height: 2400)
    // The nodes' Metadata shut for the picture, so the tree reads as rows.
    _ = try await top.evaluate(
      """
      (el) => {
        el.querySelectorAll('.record-node-metadata').forEach((m) => {
          const d = m.closest('details');
          if (d && d.open) { d.open = false; d.dataset.shotClosed = 'true'; }
        });
        el.scrollIntoView({block: 'start'});
        return true;
      }
      """)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("web-tests-artifacts/\(name)-\(UUID().uuidString.prefix(4)).png")
    try await page.screenshot(to: url)
    print("web-tests: screenshot \(url.path)")
    _ = try await top.evaluate(
      """
      (el) => {
        el.querySelectorAll('details[data-shot-closed]').forEach((d) => { d.open = true; delete d.dataset.shotClosed; });
        return true;
      }
      """)
    try await page.setViewport(.desktop)
  }

  // MARK: - Submit Testament

  @Test(arguments: gnorium.engines, Layout.allCases)
  func aTestamentIsItsNewNodesInItsRecordsTree(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    // Each testament's source a manifest the server can read.
    let path = "/web-tests-submission-\(suffix)"
    let fixtures = try await FixtureServer.manifests(at: ["\(path)/new", "\(path)/placed"])
    defer { fixtures.stop() }
    let source = fixtures.baseURL + path
    func clean() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM bibliographic_overtures WHERE bibliographic_figurant_id IN
          (SELECT id FROM bibliographic_figurants WHERE source_url LIKE '\(source)%');
        UPDATE bibliographic_figurants SET discarded_at = now(), discarded_by = '\(admin.username)'
          WHERE source_url LIKE '\(source)%' AND discarded_at IS NULL;
        COMMIT;
        """)
    }
    do {
      // The scratch work's testament is a print, as a permit writes it.
      _ = try TestAdmin.query(
        """
        UPDATE biblio_record_vignettes
          SET metadata_json = replace(metadata_json, '"edition":"First edition"', '"edition":"First edition","carrier":"print"')
          WHERE id = '\(work.versionID)';
        """)
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await newTestament(page, suffix: suffix, source: source)
        try await placedTestament(page, work: work, source: source)
        // The fixture manifests' page images are nowhere: the viewer's asks for them fail.
        try await page.expectNoErrors(ignoring: ["/web-tests-submission-"])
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

  /// Sets a dropdown by its hidden input, as a pick does.
  private func set(_ page: Page, _ values: [(String, String)]) async throws {
    let pairs = values.map { "['\($0.0)', '\($0.1)']" }.joined(separator: ", ")
    _ = try await page.evaluate(
      """
      (() => {
        for (const [id, value] of [\(pairs)]) {
          const input = document.getElementById(id);
          input.value = value;
          input.dispatchEvent(new Event('change'));
        }
      })()
      """)
  }

  private func choose(_ dropdown: Locator, _ value: String) async throws {
    try await dropdown.locator(".dropdown-trigger").click()
    try await dropdown.locator(".dropdown-option[data-value='\(value)']").filter(visible: true).first.click()
  }

  /// A new testament's node, and its own row's parts.
  private func node(_ scope: Locator, _ level: String) -> Locator {
    scope.locator(".outliner-item[data-outliner-id='\(level)-new']")
  }

  private func row(_ scope: Locator, _ level: String) -> Locator {
    node(scope, level).locator(":scope > .outliner-row")
  }

  /// A new testament's node's own row: what stopped a submit, at the end
  /// of its body (user, 2026-11-03). Its adding and removing are the
  /// tree's one row of steppers (`TreeStepper`).
  private func footer(_ scope: Locator, _ level: String) -> Locator {
    node(scope, level).locator(":scope > .outliner-footer")
  }

  /// A new record: its fields to fill in, its tree the new testament's
  /// nodes, each named as its fields are typed; the copy removed and put
  /// back, left empty refused; submitted without it, an evidence and its
  /// overture with no record chosen and no copy.
  private func newTestament(_ page: Page, suffix: String, source: String) async throws {
    try await page.openHydrated(Self.testamentForm)
    let form = page.locator(".submit-testament-form")
    try await expect(page).toHaveTitle("Submit Testament | Mission Control | Gnorium")
    // The record page's column: the header, its rule, the record field
    // reading its label, the fields, then the tree.
    try await expect(form.locator(".record-view .record-identity .form-header-view")).toHaveCount(1)
    let field = form.locator(".record-choice-field-view")
    try await expect(field.locator(".dropdown-selected-text")).toHaveText("Biblio-record")
    let apparatus = form.locator("#metadata")
    try await expect(apparatus.locator("input[name='title']")).toBeEnabled()
    let tree = form.locator(".submit-testament-tree")
    // Every level starts in (user, 2026-10-03): edition › impression ›
    // issue › copy › digitization, numbered as the record page numbers.
    for (level, number) in [
      ("edition", "1"), ("impression", "1.1"), ("issue", "1.1.1"), ("copy", "1.1.1.1"), ("manifest", "1.1.1.1.1"),
    ] {
      try await expect(node(tree, level)).toHaveAttribute("data-outliner-removed", "false")
      try await expect(row(tree, level).locator(".record-node-number").first).toHaveText(number)
      try await expect(row(tree, level).locator(".record-node-heading .node-value-view textarea").first).toHaveValue("")
    }
    // No card and no level named: its fields in its open Metadata.
    try await expect(row(tree, "edition").locator(".metadata-accordion-view .accordion-details").first)
      .toHaveAttribute("data-expanded", "true")

    // The work.
    let name = "Web tests submission \(suffix)"
    try await set(page, [("work-language", "eng"), ("work-class", "report")])
    try await apparatus.locator("input[name='title']").fill(name)
    try await apparatus.locator(
      "[data-item-list='work-voice'] [data-item-section='true']:not([data-item-template] *) .text-input-input"
    ).first.fill("Web Tests Author \(suffix)")

    // A manuscript: no edition, impression or issue node; its copy the top,
    // the carrier and its making there, not removable; its citations its
    // copy's.
    let carrier = tree.locator(".dropdown-view:has(#testament-carrier)")
    let citations = "[data-item-list='citation-number']"
    try await choose(carrier, "manuscript")
    try await expect(node(tree, "edition")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(node(tree, "impression")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(node(tree, "issue")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(row(tree, "copy").locator(".record-node-number").first).toHaveText("1")
    try await expect(row(tree, "copy").locator("#testament-carrier")).toHaveCount(1)
    let steps = TreeStepper(in: form, tree: TreeStepper.submission)
    #expect(!(try await steps.choices("remove")).contains("Remove testament 1."), "a manuscript's copy may go")
    try await expect(
      row(tree, "copy").locator(".testament-metadata-references[data-references-slot='production'] \(citations)")
    ).toBeVisible()
    // Printed: its edition back, the carrier and publication there; the
    // copy's making gone; the edition named as it is typed.
    try await choose(carrier, "print")
    try await expect(node(tree, "edition")).toHaveAttribute("data-outliner-removed", "false")
    let edition = row(tree, "edition")
    try await expect(edition.locator("#testament-carrier")).toHaveCount(1)
    try await expect(
      edition.locator(
        ".activity-statement-view[data-as-namespace='publication'] [data-references-slot='publication'] \(citations)")
    ).toBeVisible()
    try await expect(row(tree, "copy").locator(".activity-statement-view[data-as-namespace='production']"))
      .toBeHidden()
    try await edition.locator("input[name='edition']").fill("Second edition")
    try await expect(edition.locator(".record-node-heading .node-value-view textarea").first).toHaveValue("Second edition")
    let manifest = row(tree, "manifest")
    try await manifest.locator(".combobox-view:has(input[name='provider-dropdown']) .text-input-input")
      .fill("British Library")
    try await manifest.locator("input[name='source-url']").fill("\(source)/new")
    // An open work: Gnorium takes no other (TestamentRights).
    try await set(page, [("testament-rights-statement", "noc_us")])
    // Clicked once the page has stopped growing: the record field has
    // answered the work typed (no record matches it, so no note: the
    // empty field says it), and the testament the Source URL
    // names opens over Submit, moving what is under it.
    try await expect(field.locator(".record-choice-field-slot"), timeout: .seconds(20))
      .toHaveAttribute("aria-busy", "false")
    try await expect(form.locator(".record-choice-note")).toHaveCount(0)
    try await expect(form.locator(".testament-draft-reader .artifact-view"), timeout: .seconds(20)).toBeVisible()

    // Printed again, the impression and issue the manuscript took come back
    // in their places; each is taken out by "− Testament" stepped to it,
    // the nodes under it standing where it stood. The copy left empty:
    // refused on it, nothing sent.
    try await expect(row(tree, "copy").locator(".record-node-number").first).toHaveText("1.1.1.1")
    try await steps.remove(node: node(tree, "impression"), noun: "testament")
    try await expect(node(tree, "impression")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(row(tree, "issue").locator(".record-node-number").first).toHaveText("1.1")
    try await steps.remove(node: node(tree, "issue"), noun: "testament")
    try await expect(node(tree, "issue")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(row(tree, "copy").locator(".record-node-number").first).toHaveText("1.1")
    let submit = form.locator(".record-actions button[type='submit']")
    try await submit.click()
    // At the end of the node's own body, under its heading (user,
    // 2026-11-03).
    try await expect(footer(tree, "copy").locator(":scope > .testament-draft-message"))
      .toHaveText("Fill in the copy, its holding institution or its identifier, or remove the copy.")
    let under = try await node(tree, "copy").evaluate(
      """
      (item) => { const m = item.querySelector(':scope > .outliner-footer > .testament-draft-message').getBoundingClientRect();
        const r = item.querySelector(':scope > .outliner-row').getBoundingClientRect();
        return m.top >= r.bottom - 1; }
      """
    ).bool
    #expect(under == true, "the message under the node's own row")
    try await expect(page).toHaveURL("the form") { $0.path == Self.testamentForm }
    // Removed: the digitization stands where the copy stood.
    try await steps.remove(node: node(tree, "copy"), noun: "testament")
    try await expect(node(tree, "copy")).toHaveAttribute("data-outliner-removed", "true")
    try await expect(manifest.locator(".record-node-number").first).toHaveText("1.1")
    // The digitization is optional as the others are (user, 2026-11-02):
    // taken out, the edition its leaf. "+ Testament" under each node puts
    // back the next level out, the digitization last; the levels between
    // taken out again, it stands where it stood.
    try await steps.remove(node: node(tree, "manifest"), noun: "testament")
    try await expect(node(tree, "manifest")).toHaveAttribute("data-outliner-removed", "true")
    for (under, next) in [("1", "impression"), ("1.1", "issue"), ("1.1.1", "copy"), ("1.1.1.1", "manifest")] {
      try await steps.add("Add testament \(under).1.")
      try await expect(node(tree, next)).toHaveAttribute("data-outliner-removed", "false")
    }
    for level in ["impression", "issue", "copy"] {
      try await steps.remove(node: node(tree, level), noun: "testament")
      try await expect(node(tree, level)).toHaveAttribute("data-outliner-removed", "true")
    }
    try await expect(manifest.locator(".record-node-number").first).toHaveText("1.1")

    // "+ Testament 1.2." adds a new child of the edition at the next
    // level, after the one it has, never pushing 1.1 down (user,
    // 2026-10-03). Every node is a testament: the icon and the noun, the
    // words for assistive technology; no node has a + of its own.
    #expect(try await steps.choose("add", "Add testament 1.2."))
    try await expect(steps.addButton).toHaveText("Testament 1.2.")
    try await expect(tree.locator(".testament-draft-add-child")).toHaveCount(0)
    try await steps.addButton.click()
    try await expect(node(tree, "impression")).toHaveAttribute("data-outliner-removed", "false")
    try await expect(row(tree, "impression").locator(".record-node-number").first).toHaveText("1.2")
    try await expect(manifest.locator(".record-node-number").first).toHaveText("1.1")
    try await Self.shoot(page, "submit-testament-added-1.2", from: tree)
    // Empty: refused. Filled but with nothing under it: one testament, one
    // digitization, the one leaf.
    try await submit.click()
    try await expect(footer(tree, "impression").locator(":scope > .testament-draft-message"))
      .toHaveText("Fill in the impression or its place, agents or date, or remove the impression.")
    try await row(tree, "impression").locator("input[name='impression']").fill("Second impression")
    try await expect(row(tree, "impression").locator(".record-node-heading .node-value-view textarea").first).toHaveValue("Second impression")
    try await submit.click()
    try await expect(footer(tree, "impression").locator(":scope > .testament-draft-message"))
      .toHaveText("Shift the next testament under the impression, or remove the impression.")
    try await expect(page).toHaveURL("the form") { $0.path == Self.testamentForm }

    // Restructured by the outline's moves: the digitization picked up,
    // moved after the impression and put under it.
    let grip = manifest.locator(".outliner-handle").first
    // Space picks it up: a press on its marker folds it (user, 2026-11-03).
    try await grip.press("Space")
    try await grip.press("ArrowDown")
    try await grip.press("ArrowRight")
    try await grip.press("Enter")
    try await expect(row(tree, "impression").locator(".record-node-number").first).toHaveText("1.1")
    try await expect(manifest.locator(".record-node-number").first).toHaveText("1.1.1")
    try await Self.shoot(page, "submit-testament-dragged", from: tree)

    // Once the move has settled: a click while the rows slide lands
    // wherever Submit was a frame ago.
    _ = try await page.evaluate(
      "Promise.all(document.getAnimations().filter(a => a.effect?.getTiming().iterations !== Infinity).map(a => a.finished.catch(() => null))).then(() => 1)", as: Int.self)
    try await submit.click()
    try await expect(page, timeout: .seconds(15)).toHaveURL("the Mission Control page") {
      $0.path == "/mission-control"
    }
    let row = try TestAdmin.query(
      """
      SELECT e.title || '|' || coalesce(e.carrier, '') || '|' || coalesce(e.edition, '') || '|'
        || coalesce(e.copy_label, '') || '|' || coalesce(upper(e.chosen_biblio_record_id::text), '') || '|' || count(o.id)
        FROM bibliographic_figurants e LEFT JOIN bibliographic_overtures o ON o.bibliographic_figurant_id = e.id
        WHERE e.source_url = '\(source)/new' GROUP BY e.id;
      """
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(row == "\(name)|print|Second edition|||1", "\(row)")
  }

  /// A chosen record: the form's Submit waits, disabled, and the record's
  /// "Submit Amendment" carries what was typed into its amendment, the new
  /// testament's nodes added at the top of its tree after its edition;
  /// added under the edition by its +, a copy and its digitization taking
  /// the edition's carrier, the copy removable (the digitization then under
  /// the edition, whose + puts it back); under a digitization it is refused.
  /// Submitted: the record's own fields, the inherited carrier and the
  /// placement ride on the evidence and its overture.
  private func placedTestament(_ page: Page, work: ScratchWork, source: String) async throws {
    try await page.openHydrated(Self.testamentForm)
    let form = page.locator(".submit-testament-form")
    let field = form.locator(".record-choice-field-view")
    let dropdown = field.locator(".dropdown-view")
    let typed = form.locator(".submit-testament-tree")
    try await choose(typed.locator(".dropdown-view:has(#testament-carrier)"), "print")
    try await row(typed, "edition").locator("input[name='edition']").fill("Kept aside")

    try await dropdown.locator(".dropdown-trigger").click()
    try await dropdown.locator(".dropdown-search-input .search-input").fill(work.suffix)
    try await dropdown.locator(
      ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(work.recordID)']"
    ).click()
    try await expect(field.locator("input[name='biblio-record']")).toHaveValue(work.recordID)
    let amend = field.locator("[data-record-choice-amendment] .record-choice-amendment-button")
    try await expect(amend, timeout: .seconds(15)).toBeVisible()
    try await expect(form.locator(".record-actions button[type='submit']")).toBeDisabled()
    try await amend.click()
    try await expect(page, timeout: .seconds(15)).toHaveURL("the record's amendment") {
      $0.path == "\(work.path)/amendments/new"
    }
    // Reached by a click, not opened: its controls answer once the client
    // has bound them. The node value boxes come drawn with their values,
    // so wait for the hydration that marks them (the tree's controls are
    // bound in the same pass).
    try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
    try await expect(page.locator(".testament-outliner-view .node-value-view").first, timeout: .seconds(20))
      .toHaveAttribute("data-node-value-hydrated", "true")

    // Its edition fixed (1), the new testament's nodes after it (2),
    // carried in.
    let tree = page.locator(".testament-outliner-view")
    let edition = row(tree, "edition")
    try await expect(node(tree, "edition")).toHaveAttribute("data-outliner-removed", "false")
    try await expect(edition.locator(".record-node-number").first).toHaveText("2")
    try await expect(row(tree, "copy").locator(".record-node-number").first).toHaveText("2.1")
    try await expect(row(tree, "manifest").locator(".record-node-number").first).toHaveText("2.1.1")
    // The record's own nodes still move while the new ones stand: one moved
    // into a new level is that level inserted over it (gnorium-web a5dd799d9).
    try await expect(tree.locator(".outliner-item:not([data-testament-draft]) .outliner-handle").first)
      .toBeEnabled()
    try await expect(tree.locator("input[name='placement-version']")).toHaveValue(work.versionID)
    try await expect(edition.locator("input[name='edition']")).toHaveValue("Kept aside")
    try await expect(edition.locator(".record-node-heading .node-value-view textarea").first).toHaveValue("Kept aside")

    // One testament an amendment: while it is in, the tree's "+
    // Testament" offers no place among the record's own nodes. Its edition
    // taken out by "− Testament 2.", its copy and digitization stand at the
    // top, and the copy moves under the record's edition: a copy and its
    // digitization, the edition's carrier taken.
    let steps = TreeStepper(page, tree: "testament-outliner")
    let offered = try await steps.choices("add")
    #expect(!offered.contains { $0.hasPrefix("Add testament 1.") }, "\(offered)")
    try await steps.remove("Remove testament 2.")
    try await expect(node(tree, "edition")).toHaveAttribute("data-outliner-removed", "true")
    let copy = row(tree, "copy")
    let number = copy.locator(".record-node-number").first
    try await expect(number).toHaveText("2")
    let grip = copy.locator(".outliner-handle").first
    // Space picks it up: a press on its marker folds it (user, 2026-11-03).
    try await grip.press("Space")
    try await grip.press("ArrowRight")
    try await grip.press("Enter")
    try await expect(number).toHaveText("1.2")
    try await expect(row(tree, "manifest").locator(".record-node-number").first).toHaveText("1.2.1")
    try await expect(copy.locator(".testament-metadata-acquisition")).toBeVisible()
    try await expect(row(tree, "manifest").locator(".activity-statement-view[data-as-namespace='reproduction']"))
      .toBeVisible()
    try await expect(tree.locator("#new-testament-carrier")).toBeDisabled()
    // Named by its copy label as it is typed.
    try await copy.locator("input[name='copyLabel']").fill("Copy 2")
    try await expect(copy.locator(".record-node-heading .node-value-view textarea").first).toHaveValue("Copy 2")
    // Under the digitization above it: refused, in the tree's words.
    let handle = copy.locator(".outliner-handle").first
    try await handle.press("Space")
    try await handle.press("ArrowRight")
    try await expect(tree.locator(".outliner-feedback .alert-content"))
      .toHaveText("Nothing can go under a digitization: its frames attest it.")
    try await handle.press("Escape")
    try await expect(number).toHaveText("1.2")

    // Submitted: its own edition, kept aside, is not posted.
    let manifest = row(tree, "manifest")
    try await manifest.locator(".combobox-view:has(input[name='provider-dropdown']) .text-input-input")
      .fill("British Library")
    try await manifest.locator("input[name='source-url']").fill("\(source)/placed")
    try await set(page, [("new-testament-rights-statement", "noc_us")])
    // The testament it names read in its own node, below its Metadata, as
    // on Submit Testament (user, 2026-11-01).
    let reader = manifest.locator(".testament-draft-reader")
    try await expect(reader.locator(".artifact-view"), timeout: .seconds(20)).toBeVisible()
    let placed = try await reader.evaluate(
      """
      (el) => {
        const metadata = el.closest(".submission-tree-node").querySelector(".metadata-accordion-view");
        return !!(metadata.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
      }
      """)
    #expect(placed == .bool(true), "the amendment's reader is not below its digitization's Metadata")
    try await expect(page.locator(".testament-draft-reader")).toHaveCount(1)
    try await page.locator("button[type='submit'][form='amendment-new']").click()
    try await expect(page, timeout: .seconds(15)).toHaveURL("the Mission Control page") {
      $0.path == "/mission-control"
    }
    let evidence = try TestAdmin.query(
      "SELECT upper(id::text) FROM bibliographic_figurants WHERE source_url = '\(source)/placed';"
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(!evidence.isEmpty, "No evidence.")
    let row = try TestAdmin.query(
      """
      SELECT e.title || '|' || coalesce(e.carrier, '') || '|' || coalesce(e.copy_label, '') || '|'
        || coalesce(e.edition, '') || '|' || upper(e.chosen_biblio_record_id::text) || '|' || upper(o.chosen_biblio_record_id::text)
        FROM bibliographic_figurants e JOIN bibliographic_overtures o ON o.bibliographic_figurant_id = e.id
        WHERE e.source_url = '\(source)/placed';
      """
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let record = work.recordID
    #expect(row == "\(work.title)|print|Copy 2||\(record)|\(record)", "\(row)")
    let placement = try TestAdmin.query(
      "SELECT placement_json FROM bibliographic_figurants WHERE source_url = '\(source)/placed';")
    let shape = try JSONSerialization.jsonObject(with: Data(placement.utf8)) as? [String: [String: Any]] ?? [:]
    let placedCopy = shape.first { $0.key == "copy-\(evidence)" }
    let placedManifest = shape.first { $0.key == "manifest-\(evidence)" }
    #expect((placedCopy?.value["parent"] as? String)?.hasPrefix("edition-") == true, "\(placement)")
    #expect((placedCopy?.value["position"] as? Int) == 1, "\(placement)")
    #expect((placedManifest?.value["parent"] as? String) == placedCopy?.key, "\(placement)")
    #expect(shape.keys.contains("edition-\(evidence)") == false)
  }

  // MARK: - From a record's page

  /// A record's page offers its one road in—Submit Amendment, on a biblio-record's
  /// and a lexico-record's alike, which opens the record's amendment: a
  /// button over the page with the pencil (user, 2026-11-08), no link in the
  /// sidebar. Signed out, the button is there all the same and says so in an
  /// alert, as the form's Submit does; no page explains it in prose.
  @Test(arguments: gnorium.engines, Layout.allCases)
  func aRecordsPageOpensItsSubmissionWithItChosen(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let word = try ScratchWord(owner: admin)
    do {
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        for (path, label) in [(work.path, "Submit Amendment"), (word.path, "Submit Amendment")] {
          try await page.openHydrated(path)
          // Its one action: on a phone full width, wider content-width
          // (user, 2026-09-30).
          let shape = try await page.locator(".record-actions .action-gate-actions").evaluate(
            """
            (g) => {
              const w = g.closest('.record-actions').getBoundingClientRect().width;
              const rs = [...g.querySelectorAll(':scope > * .button-view')].map((b) => b.getBoundingClientRect());
              const full = rs.every((r) => Math.abs(r.width - w) < 2);
              const narrow = rs.every((r) => r.width < w / 2);
              return rs.length + (full ? ':full' : narrow ? ':content' : ':mixed');
            }
            """
          ).string ?? ""
          if layout == .phone {
            #expect(shape == "1:full", "\(label)'s page: its action full width on a phone, not \(shape)")
          } else {
            #expect(shape == "1:content", "\(label)'s page: its action content-width, not \(shape)")
          }
          try await expect(page.locator(".record-actions a .pencil-icon-view")).toHaveCount(1)
          try await expect(page.locator(".record-sidebar-view a").filter(hasText: label)).toHaveCount(0)
          try await page.locator(".record-actions a").filter(hasText: label).click()
        }
        // The word's amendment.
        try await expect(page, timeout: .seconds(15)).toHaveURL("the word's amendment") {
          $0.path == "\(word.path)/amendments/new"
        }
        // The work's amendment.
        try await page.openHydrated(work.path)
        try await page.locator(".record-actions a").filter(hasText: "Submit Amendment").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the record's amendment") {
          $0.path == "\(work.path)/amendments/new"
        }
        try await expect(page.locator(".testament-outliner-view")).toHaveCount(1)
        try await page.expectNoErrors()
        try await page.expectNoHorizontalOverflow()
      }
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(work.path)
        // Signed out, the amendment's form opens all the same (user,
        // 2026-10-22); only its Submit needs a person.
        try await page.locator(".record-actions a").filter(hasText: "Submit Amendment").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the record's amendment, signed out") {
          $0.path == "\(work.path)/amendments/new"
        }
        try await expect(page.locator(".testament-outliner-view")).toHaveCount(1)
        // Pressed once the gate holds the Submit: reached by a link, the page
        // is not waited on as `openHydrated` waits, and a press before the
        // client binds posts the form natively (a 401 still in flight, which
        // aborted the next navigation).
        try await expect(page.locator(".action-gate-view[data-gate-bound='true']")).toHaveCount(1)
        try await page.locator(".action-gate-view button[type='submit']").click()
        try await expect(page.locator(".action-gate-view .alert-content")).toContainText("Signing in is needed")
        #expect(URL(string: try await page.url())?.path == "\(work.path)/amendments/new")
        try await page.openHydrated(Self.sentimentForm)
        // The gate's alert is drawn with the page, hidden until its action
        // is pressed (`ActionGateView`, user 2026-10-16): not shown yet.
        let gate = page.locator(".record-actions .action-gate-alert")
        try await expect(gate).toBeHidden()
        try await page.locator(".record-actions button[type='submit']").click()
        try await expect(gate).toBeVisible()
        try await expect(page.locator(".record-actions .alert-content")).toContainText("Signing in is needed to submit this sentiment.")
        #expect(URL(string: try await page.url())?.path == Self.sentimentForm)
        // Its link opens sign-in in a new tab, back to this form.
        try await expect(page.locator(".record-actions .action-gate-alert a")).toHaveAttribute("target", "_blank")
      }
    } catch {
      word.remove()
      work.remove()
      try await admin.remove(after: error)
    }
    word.remove()
    work.remove()
    try await admin.remove()
  }

  // MARK: - Submit Sentiment

  @Test(arguments: gnorium.engines, Layout.allCases)
  func aSentimentIsOneNewNodeInItsRecordsTree(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let word = try ScratchWord(owner: admin)
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    // The testament its quote is on: a manifest the server can read.
    let fixtures = try await FixtureServer.threePageManifest()
    defer { fixtures.stop() }
    let source = fixtures.baseURL + "/manifest.json"
    func clean() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM lexicographic_overtures WHERE lexicographic_figurant_id IN
          (SELECT id FROM lexicographic_figurants WHERE title_form_json::json ->> 'title' = 'webtestsnew\(suffix)'
            OR chosen_lexico_record_id = '\(word.recordID)');
        DELETE FROM bibliographic_overtures WHERE bibliographic_figurant_id IN
          (SELECT id FROM bibliographic_figurants WHERE source_url = '\(source)');
        UPDATE bibliographic_figurants SET discarded_at = now(), discarded_by = '\(admin.username)'
          WHERE source_url = '\(source)' AND discarded_at IS NULL;
        COMMIT;
        """)
    }
    do {
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await newSentiment(page, suffix: suffix, source: source)
        try await placedSentiment(page, word: word)
        try await page.expectNoErrors()
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      clean()
      word.remove()
      try await admin.remove(after: error)
    }
    clean()
    word.remove()
    try await admin.remove()
  }

  /// A sentiment with no quotes (user, 2026-11-05): an unattested sense (a
  /// word known only from glossaries, a reconstructed meaning), filed with
  /// its value and usage alone, as a testament with no digitization is
  /// filed from its metadata alone. Its Quote card and its Source box go
  /// with "− Quote" and "− Source", the first one's too ("+ Quote" and "+
  /// Source" put them back); submitted, its overture's Commit is refused
  /// with why (nothing to calibrate) and its Permit is people's; what it
  /// derives from quotes, its forms and its date, reads "—" on its overture
  /// and on its record page.
  @Test(arguments: [BrowserEngine.chrome])
  func aSentimentMayHaveNoQuotes(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let title = "webtestsbare\(String(UUID().uuidString.prefix(8)).lowercased())"
    func clean() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM lexico_record_vignettes WHERE lexico_record_id IN (SELECT id FROM lexico_records WHERE title = '\(title)');
        DELETE FROM sentiments WHERE lemma = '\(title)';
        DELETE FROM lexicographic_overtures WHERE lexicographic_figurant_id IN
          (SELECT id FROM lexicographic_figurants WHERE title_form_json::json ->> 'title' = '\(title)');
        DELETE FROM url_histories WHERE entity_id IN (SELECT id FROM lexico_records WHERE title = '\(title)');
        CREATE TEMP TABLE gone_lemmas AS SELECT lemma_id FROM lexico_records WHERE title = '\(title)';
        DELETE FROM lexico_records WHERE title = '\(title)';
        DELETE FROM lemmas WHERE id IN (SELECT lemma_id FROM gone_lemmas);
        DELETE FROM sentiment_inventories WHERE lemma = '\(title)';
        COMMIT;
        """)
    }
    do {
      try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine), cookies: [admin.cookie]) {
        page in
        try await page.openHydrated(Self.sentimentForm)
        let form = page.locator(".submit-sentiment-form")
        try await form.locator(".submit-sentiment-apparatus input[name='title']").fill(title)
        try await set(page, [("type", "noun"), ("usage-register", "formal")])
        try await form.locator("textarea[name='value']").fill("What the unattested word means")
        let sources = form.locator(".quote-sources-view")
        let boxes = sources.locator(".quote-source")
        try await expect(boxes).toHaveCount(1)
        let box = boxes.first
        // Its one Quote card's "− Quote", and "+ Quote" puts one back.
        let cards = box.locator(".quote-passage-quotes > .quote-passage-quote")
        try await expect(cards).toHaveCount(1)
        let removeQuote = box.locator(".quote-passage-actions .quote-passage-last-quote-remove")
        try await expect(removeQuote).toBeVisible()
        try await expect(removeQuote).toHaveText("Quote")
        try await removeQuote.click()
        try await expect(cards).toHaveCount(0)
        try await box.locator(".quote-passage-quote-add").click()
        try await expect(cards).toHaveCount(1)
        // Left in place and empty, the box posts nothing: it names no quote.
        let posted = try await form.evaluate(
          """
          (f) => [...new FormData(f)].filter(([k, v]) => k.startsWith('quote-s1-') && String(v).trim() !== '')
            .map(([k]) => k).join(',')
          """
        ).string ?? "?"
        #expect(posted == "", "an empty Source box posts \(posted)")
        // Its one Source box's "− Source": the list empty, "+ Source" left.
        let removeSource = box.locator(".quote-passage-source-remove")
        try await expect(removeSource).toBeVisible()
        try await expect(removeSource).toHaveAttribute("aria-label", "Remove source")
        try await removeSource.click()
        try await expect(boxes).toHaveCount(0)
        try await expect(sources.locator("input[name='quote-keys']")).toHaveValue("")
        try await expect(sources.locator(".quote-sources-add-btn")).toBeVisible()
        // Its Forms, none: one empty frozen Form card, its placeholder.
        try await expect(form.locator("#sentiment-derived-form-0")).toHaveValue("")
        try await expect(form.locator("#sentiment-derived-form-0")).toHaveAttribute("placeholder", "Form")
        try await form.locator(".record-actions button[type='submit']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("its overture's page") {
          $0.path.hasPrefix("/mission-control/overtures/lexicographic/")
        }
        // Filed with its value and usage alone.
        let sentiment = try TestAdmin.query(
          "SELECT sentiment_json FROM lexicographic_figurants WHERE title_form_json::json ->> 'title' = '\(title)'")
        #expect(sentiment.contains(#""register":["formal"]"#), "\(sentiment)")
        #expect(!sentiment.contains(#""quotes""#), "\(sentiment)")
        // Its date, unknown: nothing on its row (user, 2026-11-09: "either
        // show year date or nothing"); its forms, its placeholder, as every
        // empty frozen field reads, never "—" (user, 2026-11-05).
        let row = page.locator(".outliner-item[data-outliner-id] .record-node-heading").first
        try await expect(row.locator(".node-value-date")).toHaveCount(0)
        try await expect(row).not.toContainText("Date")
        let forms = page.locator(".sentiment-view .derived-forms-view").first
        try await expect(forms.locator("input")).toHaveValue("")
        try await expect(forms.locator("input")).toHaveAttribute("placeholder", "Forms")
        try await expect(forms).not.toContainText("—")
        // No quotes, so no roster to tick.
        try await expect(page.locator("#arbitration-evidence")).toHaveCount(0)
        // Commit refused: nothing to calibrate until a quote is added.
        let commit = try await page.evaluate(
          """
          (async () => { const form = document.getElementById('commit-form');
            const r = await fetch(form.action, { method: 'POST', body: new URLSearchParams(new FormData(form)) });
            return r.status + ' ' + await r.text(); })()
          """
        ).string ?? ""
        #expect(commit.hasPrefix("400"), "\(commit)")
        // The need alone, never how to meet it (user, 2026-11-05).
        #expect(commit.contains("A sentiment is calibrated once it has a range."), "\(commit)")
        #expect(!commit.contains("Revise") && !commit.contains("arbitration"), "\(commit)")
        // Permit is people's: an admin permits it as it stands.
        let permit = page.locator("button[form='overture-permit']").first
        try await expect(permit).toBeVisible()
        try await permit.click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("its record's page") {
          $0.path.hasPrefix("/lexico-records/")
        }
        // Its date and its forms on the record page too: no date, its
        // forms' placeholder.
        try await expect(page.locator(".outliner-item[data-outliner-id] .record-node-heading .node-value-date"))
          .toHaveCount(0)
        let recordForms = page.locator(".sentiment-view .derived-forms-view").first
        try await expect(recordForms.locator("input")).toHaveAttribute("placeholder", "Forms")
        try await expect(recordForms).not.toContainText("—")
        // Its usage carried into the record.
        try await expect(page.locator(".sentiment-view").first).toContainText("formal")
        // Its row in the Lexico-records list: its date "—".
        try await page.openHydrated("/lexico-records?q=\(title)")
        let listed = page.locator("tr").filter(hasText: title).first
        try await expect(listed).toContainText("—")
        try await page.expectNoErrors(ignoring: ["/commit"])
      }
    } catch {
      clean()
      try await admin.remove(after: error)
    }
    clean()
    try await admin.remove()
  }

  /// A new record: its language, title and type typed, its tree the new
  /// sentiment alone, "—": its description is the machine's, never typed
  /// (user, 2026-10-09); a label chosen; submitted, an evidence and its
  /// overture with no record chosen.
  private func newSentiment(_ page: Page, suffix: String, source: String) async throws {
    try await page.openHydrated(Self.sentimentForm)
    try await expect(page).toHaveTitle("Submit Sentiment | Mission Control | Gnorium")
    let form = page.locator(".submit-sentiment-form")
    try await expect(form.locator(".record-choice-field-view .dropdown-selected-text")).toHaveText("Lexico-record")
    let tree = form.locator(".submit-sentiment-tree")
    try await expect(tree.locator(".record-node-view")).toHaveCount(1)
    let draft = tree.locator("[data-submission-draft='true']")
    let title = draft.locator(".record-node-heading .node-value-view textarea").first
    try await expect(title).toHaveValue("")
    let apparatus = form.locator(".submit-sentiment-apparatus")
    // Its first attestation's fields, bare (no group headings: user,
    // 2026-11-03).
    try await expect(apparatus).toContainText("Testament")
    try await apparatus.locator("input[name='title']").fill("webtestsnew\(suffix)")
    try await set(page, [("type", "noun")])
    try await expect(draft.locator("#description, textarea[name='description']")).toHaveCount(0)
    try await set(page, [("usage-register", "formal")])
    try await expect(title).toHaveValue("")
    // Its value, founded on a quote in its Source box: its testament's
    // Source URL (an open work), the image it is on and its sentence
    // (SubmitSentimentController), pending until that testament is read.
    try await form.locator("textarea[name='value']").fill("What the web tests word means")
    let box = form.locator(".quote-sources-view .quote-source").first
    try await box.locator("input[name='quote-s1-source-url']").fill(source)
    // The image on screen and the sentence typed in its reader's text pane
    // (user, 2026-11-02), and its form, a word of it picked and added with
    // "+ Form" (user, 2026-11-03: every quote holds one, by its word's
    // place and surface), as the reader fills them.
    _ = try await box.evaluate(
      """
      (b) => { b.querySelector("input[name='quote-s1-start-frame']").value = '1';
        b.querySelector("input[name='quote-s1-quote']").value = 'A web tests quote.';
        b.querySelector("input[name='quote-s1-forms']").value = '[[[{"surface":"web","word":2}]]]';
        // A source Gnorium lacks gives its Title, Language and Class
        // (user, 2026-11-02), as its box asks once its URL is read, and its
        // Provider (user, 2026-11-08: never inferred).
        for (const [k, v] of [['title', 'Web tests source'], ['language', 'eng'], ['class', 'report'],
                              ['provider', 'Web tests library']]) {
          const f = b.querySelector(`[name='quote-s1-source-url-${k}']`); f.disabled = false; f.value = v; }
        return true; }
      """)
    try await set(page, [("quote-s1-rights-statement", "noc_us")])
    try await form.locator(".record-actions button[type='submit']").click()
    try await expect(page, timeout: .seconds(15)).toHaveURL("its overture's page") {
      $0.path.hasPrefix("/mission-control/overtures/lexicographic/")
    }
    let row = try TestAdmin.query(
      """
      SELECT (e.title_form_json::json ->> 'title') || '|' || coalesce(upper(e.chosen_lexico_record_id::text), '') || '|'
        || count(o.id)
        FROM lexicographic_figurants e LEFT JOIN lexicographic_overtures o ON o.lexicographic_figurant_id = e.id
        WHERE e.title_form_json::json ->> 'title' = 'webtestsnew\(suffix)' GROUP BY e.id;
      """
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(row == "webtestsnew\(suffix)||1", "\(row)")
    let sentiment = try TestAdmin.query(
      "SELECT sentiment_json FROM lexicographic_figurants WHERE title_form_json::json ->> 'title' = 'webtestsnew\(suffix)'")
    #expect(sentiment.contains(#""register":["formal"]"#), "\(sentiment)")
    // Its quote pending: its Source URL, image 1 and its sentence, its
    // form kept by its word's place and surface.
    #expect(sentiment.contains(#""images":[1]"#) && sentiment.contains(#""pending""#), "\(sentiment)")
    #expect(sentiment.contains(#""surface":"web""#), "its form: \(sentiment)")
    #expect(!sentiment.contains("default.jpg"), "an image URL was kept: \(sentiment)")
  }

  /// A chosen record: its fields as its page shows them, in place of the
  /// editable ones; its tree its own (a branch and its leaf), the new
  /// sentiment after the branch; placed under the branch, after the leaf;
  /// under the leaf, refused. Submitted: the record's own title, the choice
  /// and the placement ride on the evidence and its overture.
  private func placedSentiment(_ page: Page, word: ScratchWord) async throws {
    try await page.openHydrated(Self.sentimentForm)
    let form = page.locator(".submit-sentiment-form")
    let field = form.locator(".record-choice-field-view")
    let dropdown = field.locator(".dropdown-view")
    // Picked once the field's first answer has redrawn it.
    try await expect(field.locator(".record-choice-field-slot"), timeout: .seconds(20))
      .toHaveAttribute("aria-busy", "false")
    try await dropdown.locator(".dropdown-trigger").click()
    try await dropdown.locator(".dropdown-search-input .search-input").fill(word.title)
    let found = dropdown.locator(
      ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(word.recordID)']")
    try await expect(found, timeout: .seconds(20)).toBeVisible()
    try await found.click()
    try await expect(field.locator("input[name='lexico-record']")).toHaveValue(word.recordID)
    try await form.locator("textarea[name='value']").fill("What the placed word means")
    try await form.locator("[name='sentiment-note']").fill("A note carried into the amendment.")
    try await set(page, [("usage-register", "literary,poetic")])
    // A record that exists takes the sentiment by its amendment: the
    // form's Submit waits, disabled, and "Submit Amendment" carries what was
    // typed there (Submit Sentiment makes new records only).
    let amend = field.locator("[data-record-choice-amendment] .record-choice-amendment-button")
    try await expect(amend, timeout: .seconds(15)).toBeVisible()
    try await expect(form.locator(".record-actions button[type='submit']")).toBeDisabled()
    try await amend.click()
    try await expect(page, timeout: .seconds(15)).toHaveURL("the word's amendment") {
      $0.path == "\(word.path)/amendments/new"
    }
    // What was typed carried into the new sentiment's fields; nothing
    // refused.
    let carried = page.locator("textarea[name='new-sentiment-value']")
    try await expect(carried).toBeVisible()
    try await expect(carried).toHaveValue("What the placed word means")
    try await expect(page.locator("[name='new-sentiment-note']")).toHaveValue("A note carried into the amendment.")
    try await expect(page.locator("#new-sentiment-register")).toHaveValue("literary,poetic")
    try await expect(page.locator(".submit-lexicographic-amendment-refusal .alert-view")).toHaveCount(0)
  }
}
