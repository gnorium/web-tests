import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Every list of a form's own (`FormItemsView`) comes back from a kept draft
/// with its values (user, 2026-11-05: a Submit Testament draft came back
/// after a deploy with its Class and Script but no voice Name and no
/// genres): Submit Testament's voices (one with its role), genres (one
/// chosen, one typed), domains, a copy's former owner (its certainty and its
/// period's start) and an origin step's voices; Submit Sentiment's
/// pronunciations; a biblio-record amendment's voices and genres; a
/// lexico-record amendment's pronunciations. A combobox's field shows its
/// value whichever way the value came back: from the draft, or put back by
/// a browser that restores a page's form state (a tab reopened or brought
/// back, a history entry), which writes a hidden value before the page
/// hydrates and never the combobox's own field (`autocomplete="off"`);
/// `restored` writes them at DOMContentLoaded as such a browser does. A
/// draft kept before a deploy (its values alone, no rows recorded) comes
/// back the same, and is never written over before it has. Signed out on
/// Submit Testament and Submit Sentiment; a throwaway admin owns the
/// amendments' scratch records. Chrome headless.
@Suite("Draft lists", .serialized)
struct DraftListsTests {
  static let testamentForm = "/mission-control/submit/bibliographic/testament"
  static let sentimentForm = "/mission-control/submit/lexicographic/sentiment"

  // MARK: - Helpers

  /// A list's own rows.
  static func rows(_ scope: Locator, _ list: String) -> Locator {
    scope.locator("[data-item-list='\(list)'] > [data-item-section='true']")
  }

  /// The field named `name` (a combobox's or a dropdown's hidden value, a
  /// text field).
  static func field(_ page: Page, _ name: String) -> Locator {
    page.locator("input[name='\(name)']")
  }

  /// The text a combobox whose value is `name` shows.
  static func shown(_ page: Page, _ name: String) -> Locator {
    page.locator(".combobox-view:has(input[name='\(name)']) input[data-combobox-input='true']")
  }

  /// The text a dropdown whose value is `name` shows.
  static func chosen(_ page: Page, _ name: String) -> Locator {
    page.locator(".dropdown-view:has(input[name='\(name)']) .dropdown-selected-text").first
  }

  /// `value` chosen in the dropdown whose value is `name`, through its
  /// option, once its menu stands open.
  static func pick(_ page: Page, _ name: String, _ value: String) async throws {
    let dropdown = page.locator(".dropdown-view:has(input[name='\(name)'])").first
    let option = dropdown.locator(".dropdown-option[data-value='\(value)']")
    for _ in 0..<3 {
      if try await field(page, name).inputValue() == value { break }
      if !(try await option.filter(visible: true).first.isVisible()) {
        try await dropdown.locator(".dropdown-trigger").click()
      }
      try await option.filter(visible: true).first.click()
    }
    try await expect(field(page, name)).toHaveValue(value)
  }

  /// The draft kept for this page once it holds every one of `texts`.
  static func kept(_ page: Page, holding texts: [String]) async throws -> String {
    var kept = ""
    for _ in 0..<24 {
      kept = try await page.evaluate("localStorage.getItem('gnorium:draft:' + location.pathname) || ''", as: String.self)
      if texts.allSatisfy({ kept.contains($0) }) { break }
      try await Task.sleep(for: .milliseconds(250))
    }
    return kept
  }

  static func dropDraft(_ page: Page) async throws {
    _ = try await page.evaluate("localStorage.removeItem('gnorium:draft:' + location.pathname)")
  }

  /// At DOMContentLoaded, before the page hydrates, each named hidden field
  /// given its value, as a browser that restores a page's form state does.
  static func restoring(_ page: Page, _ values: [(String, String)]) async throws {
    let entries = values.map { name, value in
      "['\(name)', \(String(data: try! JSONEncoder().encode(value), encoding: .utf8)!)]"
    }.joined(separator: ",")
    try await page.addInitScript(
      """
      document.addEventListener('DOMContentLoaded', () => {
        for (const [name, value] of [\(entries)]) {
          const input = document.querySelector(`input[type='hidden'][name='${name}']`);
          if (input) input.value = value;
        }
      });
      """)
  }

  // MARK: - Submit Testament

  @Test(arguments: [BrowserEngine.chrome], [false, true])
  func submitTestamentsListsComeBack(engine: BrowserEngine, restored: Bool) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.testamentForm)
      try await Self.dropDraft(page)
      try await page.openHydrated(Self.testamentForm)
      let body = page.locator("body")

      // Two voices, the second a translator.
      try await Self.shown(page, "work-voice-item1-text-input").fill("Web tests Voice One")
      try await page.locator("[data-item-list='work-voice'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(Self.rows(body, "work-voice")).toHaveCount(2)
      try await Self.shown(page, "work-voice-item2-text-input").fill("Web tests Voice Two")
      try await Self.pick(page, "work-voice-item2-dropdown", "translator")
      // Two genres: one of the list's, by its name; one typed.
      try await Self.shown(page, "work-genre-item1-text-input").fill("Comedy")
      try await expect(Self.field(page, "work-genre-item1-text-input")).toHaveValue("comedy")
      // Its open option list would take the Add button's click.
      try await page.keyboard.press("Escape")
      try await page.locator("[data-item-list='work-genre'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(Self.rows(body, "work-genre")).toHaveCount(2)
      try await Self.shown(page, "work-genre-item2-text-input").fill("Web tests typed genre")
      // A domain.
      try await Self.pick(page, "work-domain-item1-text-input", "classA")
      // A former owner of the copy: its name, its certainty, its start.
      try await Self.field(page, "former-owner-item1-text-input").fill("Web tests Owner")
      try await Self.pick(page, "former-owner-item1-certainty", "probable")
      try await Self.field(page, "former-owner-item1-start-year").fill("1821")
      // Origin 1's voice (via live Origin DAG modal).
      let originField = page.locator(".origin-field-view")
      try await originField.locator(".origin-field-add-root").click()
      let originRow = originField.locator("[data-origin-row='true']").first
      try await expect(originRow, timeout: .seconds(10)).toBeAttached()
      let originKey = try #require(try await originRow.getAttribute("data-origin-key"))
      try await Self.field(page, "\(originKey)-voice-item1-text-input").fill("Web tests Origin Voice")
      try await originRow.locator(".origin-field-done-step").click()

      let kept = try await Self.kept(
        page, holding: ["Web tests Origin Voice", "\"work-domain-item1-text-input\":\"classA\"", "probable", "rows:"])
      #expect(kept.contains("Web tests typed genre") && kept.contains("1821"), "the draft keeps every list: \(kept)")

      if restored {
        try await Self.restoring(
          page,
          [
            ("work-voice-item1-text-input", "Web tests Voice One"), ("work-genre-item1-text-input", "comedy"),
            ("work-domain-item1-text-input", "classA"), ("former-owner-item1-certainty", "probable"),
          ])
      }
      _ = try await page.reload()
      try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")

      // The voices, each row its value and its field showing it.
      try await expect(Self.rows(body, "work-voice"), timeout: .seconds(15)).toHaveCount(2)
      try await expect(Self.field(page, "work-voice-item1-text-input")).toHaveValue("Web tests Voice One")
      try await expect(Self.shown(page, "work-voice-item1-text-input")).toHaveValue("Web tests Voice One")
      try await expect(Self.field(page, "work-voice-item2-text-input")).toHaveValue("Web tests Voice Two")
      try await expect(Self.shown(page, "work-voice-item2-text-input")).toHaveValue("Web tests Voice Two")
      try await expect(Self.field(page, "work-voice-item2-dropdown")).toHaveValue("translator")
      try await expect(Self.chosen(page, "work-voice-item2-dropdown")).toHaveText("Translator")
      // The genres: the list's one by its name, the typed one as typed.
      try await expect(Self.rows(body, "work-genre")).toHaveCount(2)
      try await expect(Self.field(page, "work-genre-item1-text-input")).toHaveValue("comedy")
      try await expect(Self.shown(page, "work-genre-item1-text-input")).toHaveValue("Comedy")
      try await expect(Self.field(page, "work-genre-item2-text-input")).toHaveValue("Web tests typed genre")
      try await expect(Self.shown(page, "work-genre-item2-text-input")).toHaveValue("Web tests typed genre")
      // The domain, the former owner, the origin's voice.
      try await expect(Self.field(page, "work-domain-item1-text-input")).toHaveValue("classA")
      try await expect(Self.chosen(page, "work-domain-item1-text-input")).toContainText("General works")
      try await expect(Self.field(page, "former-owner-item1-text-input")).toHaveValue("Web tests Owner")
      try await expect(Self.field(page, "former-owner-item1-certainty")).toHaveValue("probable")
      try await expect(Self.chosen(page, "former-owner-item1-certainty")).toHaveText("Probable")
      try await expect(Self.field(page, "former-owner-item1-start-year")).toHaveValue("1821")
      try await expect(Self.field(page, "\(originKey)-voice-item1-text-input")).toHaveValue("Web tests Origin Voice")

      try await Self.dropDraft(page)
      try await page.expectNoErrors()
    }
  }

  /// A draft kept before a deploy holds the values alone, by the names the
  /// fields still have, and no rows (`rows:<part>`): its lists grow from
  /// the values, and it is not written over before it is back.
  @Test(arguments: [BrowserEngine.chrome], [false, true])
  func aDraftKeptBeforeTheDeployComesBack(engine: BrowserEngine, restored: Bool) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.testamentForm)
      try await Self.dropDraft(page)
      _ = try await page.evaluate(
        #"localStorage.setItem('gnorium:draft:' + location.pathname, JSON.stringify({"title": "Web tests kept title", "type": "play", "script": "Latn", "work-voice-item1-dropdown": "author", "work-voice-item1-text-input": "William Shakespeare", "work-voice-item2-dropdown": "translator", "work-voice-item2-text-input": "Web tests Voice Two", "work-genre-item1-text-input": "tragedy", "work-genre-item2-text-input": "Web tests typed genre"}))"#
      )
      if restored {
        // The tab brought back: the page's parsed fields put back by the
        // browser, the rows the page added nowhere to go.
        try await Self.restoring(
          page,
          [
            ("type", "play"), ("script", "Latn"), ("work-voice-item1-text-input", "William Shakespeare"),
            ("work-genre-item1-text-input", "tragedy"),
          ])
      }
      try await page.openHydrated(Self.testamentForm)
      let body = page.locator("body")

      try await expect(Self.field(page, "title"), timeout: .seconds(15)).toHaveValue("Web tests kept title")
      try await expect(Self.field(page, "type")).toHaveValue("play")
      try await expect(Self.chosen(page, "type")).toHaveText("Play")
      try await expect(Self.field(page, "script")).toHaveValue("Latn")
      try await expect(Self.chosen(page, "script")).toContainText("Latin")
      try await expect(Self.rows(body, "work-voice")).toHaveCount(2)
      try await expect(Self.shown(page, "work-voice-item1-text-input")).toHaveValue("William Shakespeare")
      try await expect(Self.field(page, "work-voice-item1-text-input")).toHaveValue("William Shakespeare")
      try await expect(Self.shown(page, "work-voice-item2-text-input")).toHaveValue("Web tests Voice Two")
      try await expect(Self.field(page, "work-voice-item2-dropdown")).toHaveValue("translator")
      try await expect(Self.rows(body, "work-genre")).toHaveCount(2)
      try await expect(Self.shown(page, "work-genre-item1-text-input")).toHaveValue("Tragedy")
      try await expect(Self.field(page, "work-genre-item1-text-input")).toHaveValue("tragedy")
      try await expect(Self.shown(page, "work-genre-item2-text-input")).toHaveValue("Web tests typed genre")

      // Kept again, in today's shape, with every value it came back with.
      try await Self.field(page, "title").fill("Web tests kept title, typed again")
      let kept = try await Self.kept(page, holding: ["typed again", "rows:"])
      #expect(kept.contains("William Shakespeare") && kept.contains("Web tests Voice Two"), "the voices kept: \(kept)")
      #expect(kept.contains("\"work-genre-item1-text-input\":\"tragedy\""), "the genre kept: \(kept)")
      #expect(kept.contains("Web tests typed genre"), "the typed genre kept: \(kept)")

      try await Self.dropDraft(page)
      try await page.expectNoErrors()
    }
  }

  // MARK: - Submit Sentiment

  @Test(arguments: [BrowserEngine.chrome])
  func submitSentimentsPronunciationsComeBack(engine: BrowserEngine) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.sentimentForm)
      try await Self.dropDraft(page)
      try await page.openHydrated(Self.sentimentForm)
      let form = page.locator(".submit-sentiment-form")

      try await Self.pick(page, "pronunciation-item1-dropdown", "received_pronunciation")
      try await Self.field(page, "pronunciation-item1-text-input").fill("/ˈæŋkə/")
      try await form.locator("[data-item-list='pronunciation'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(Self.rows(form, "pronunciation")).toHaveCount(2)
      try await Self.field(page, "pronunciation-item2-text-input").fill("[ˈæŋkə]")
      _ = try await Self.kept(page, holding: ["[ˈæŋkə]"])

      _ = try await page.reload()
      try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
      try await expect(Self.rows(form, "pronunciation"), timeout: .seconds(15)).toHaveCount(2)
      try await expect(Self.field(page, "pronunciation-item1-dropdown")).toHaveValue("received_pronunciation")
      try await expect(Self.chosen(page, "pronunciation-item1-dropdown")).toHaveText("Received Pronunciation")
      try await expect(Self.field(page, "pronunciation-item1-text-input")).toHaveValue("/ˈæŋkə/")
      try await expect(Self.field(page, "pronunciation-item2-text-input")).toHaveValue("[ˈæŋkə]")

      try await Self.dropDraft(page)
      try await page.expectNoErrors()
    }
  }

  // MARK: - The amendments

  @Test(arguments: [BrowserEngine.chrome])
  func anAmendmentsListsComeBack(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let word = try ScratchWord(owner: admin)
    func clean() async throws {
      work.remove()
      word.remove()
      try await admin.remove()
    }
    do {
      try await withPage(engine, gnorium, cookies: [admin.cookie]) { page in
        // A biblio-record's: a second voice and a typed genre on its work.
        try await page.openHydrated("\(work.path)/amendments/new")
        try await Self.dropDraft(page)
        try await page.openHydrated("\(work.path)/amendments/new")
        let workFields = page.locator(".submit-bibliographic-amendment-work")
        let add = workFields.locator("[data-item-list='work-voice'] > [data-item-add-btn='true'] .item-add-btn")
        if !(try await add.isVisible()) {
          try await workFields.locator(".accordion-summary").first.click()
        }
        try await expect(add).toBeVisible()
        let voices = try await Self.rows(workFields, "work-voice").count()
        try await add.click()
        try await expect(Self.rows(workFields, "work-voice")).toHaveCount(voices + 1)
        let added = "work-voice-item\(voices + 1)-text-input"
        try await Self.shown(page, added).fill("Web tests Amended Voice")
        try await Self.shown(page, "work-genre-item1-text-input").fill("Web tests amended genre")
        _ = try await Self.kept(page, holding: ["Web tests Amended Voice", "Web tests amended genre"])

        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(Self.rows(workFields, "work-voice"), timeout: .seconds(15)).toHaveCount(voices + 1)
        try await expect(Self.field(page, added)).toHaveValue("Web tests Amended Voice")
        try await expect(Self.shown(page, added)).toHaveValue("Web tests Amended Voice")
        try await expect(Self.field(page, "work-genre-item1-text-input")).toHaveValue("Web tests amended genre")
        try await expect(Self.shown(page, "work-genre-item1-text-input")).toHaveValue("Web tests amended genre")
        try await Self.dropDraft(page)

        // A lexico-record's: two pronunciations on its root.
        try await page.openHydrated("\(word.path)/amendments/new")
        try await Self.dropDraft(page)
        try await page.openHydrated("\(word.path)/amendments/new")
        let form = page.locator("form.submit-lexicographic-amendment-form")
        let list = form.locator("[data-item-list='pronunciation']")
        let more = list.locator(":scope > [data-item-add-btn='true'] .item-add-btn")
        if !(try await more.isVisible()) {
          try await form.locator("#record-metadata .accordion-summary").first.click()
        }
        try await expect(more).toBeVisible()
        try await Self.pick(page, "pronunciation-item1-dropdown", "received_pronunciation")
        try await Self.field(page, "pronunciation-item1-text-input").fill("/ˈæŋkə/")
        try await more.click()
        try await expect(Self.rows(form, "pronunciation")).toHaveCount(2)
        try await Self.field(page, "pronunciation-item2-text-input").fill("[ˈæŋkə]")
        _ = try await Self.kept(page, holding: ["[ˈæŋkə]"])

        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(Self.rows(form, "pronunciation"), timeout: .seconds(15)).toHaveCount(2)
        try await expect(Self.field(page, "pronunciation-item1-dropdown")).toHaveValue("received_pronunciation")
        try await expect(Self.field(page, "pronunciation-item1-text-input")).toHaveValue("/ˈæŋkə/")
        try await expect(Self.field(page, "pronunciation-item2-text-input")).toHaveValue("[ˈæŋkə]")
        try await Self.dropDraft(page)
      }
    } catch {
      try await clean()
      throw error
    }
    try await clean()
  }

  /// A biblio-record amendment with a copy holding multiple former owners and
  /// multi-citation former-owner supports never saves a draft on benign clicks,
  /// evicts legacy/wrong-version drafts on load, and survives repeated reloads
  /// of a real versioned draft without overwriting `former-owner` row IDs,
  /// splitting citations into empty `sup*` cards, or freezing sibling nodes.
  /// Also verifies the symmetric biblio/lexico amendment subtitles.
  @Test(arguments: [BrowserEngine.chrome])
  func copyFormerOwnerSupportsSurviveDraftReloadsAndStaleEviction(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let word = try ScratchWord(owner: admin)
    func clean() async throws {
      work.remove()
      word.remove()
      try await admin.remove()
    }
    do {
      // Attach a copy node with 2 former owners and 3 supports (1 dual-claim +
      // 2-citation multi-support group on owner2), matching Hamlet Q1's shape.
      let owner1 = "11111111-1111-4111-8111-111111111111"
      let owner2 = "22222222-2222-4222-8222-222222222222"
      let supA = "33333333-3333-4333-8333-333333333331"
      let supB = "33333333-3333-4333-8333-333333333332"
      let supC = "33333333-3333-4333-8333-333333333333"
      let qA = "44444444-4444-4444-8444-444444444441"
      let qB = "44444444-4444-4444-8444-444444444442"
      let qC = "44444444-4444-4444-8444-444444444443"
      let copyUUID = UUID().uuidString
      let figurant = try TestAdmin.query(
        "SELECT bibliographic_figurant_id FROM bibliographic_overtures WHERE id = '\(work.overtureID)';"
      ).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
      let copyNodeID = "copy-\(figurant)"
      let copyMetadataPatch = """
        {"formerOwners":[{"id":"\(owner1)","name":"Sir Thomas Hanmer"},{"id":"\(owner2)","name":"Sir William Bunbury"}],\
        "outgoingCitations":[\
        {"id":"\(supA)","claims":[{"field":"formerOwners","row":"\(owner1)"},{"field":"formerOwners","row":"\(owner2)"}],\
        "quotes":[{"id":"\(qA)","anchors":[],"pending":{"text":"Hanmer to Bunbury.","title":"Catalog","voices":[]}}]},\
        {"id":"\(supB)","claims":[{"field":"formerOwners","row":"\(owner2)"}],\
        "quotes":[{"id":"\(qB)","anchors":[],"pending":{"text":"Bunbury bio one.","title":"Baronetage","voices":[]}}]},\
        {"id":"\(supC)","claims":[{"field":"formerOwners","row":"\(owner2)"}],\
        "quotes":[{"id":"\(qC)","anchors":[],"pending":{"text":"Bunbury bio two.","title":"DNB","voices":[]}}]}\
        ]}
        """
      _ = try TestAdmin.query(
        """
        UPDATE bibliographic_madrigals
        SET metadata_json = (metadata_json::jsonb || '\(copyMetadataPatch)'::jsonb)::text,
            shape_json = (
              jsonb_set(
                shape_json::jsonb || jsonb_build_object('\(copyNodeID)', jsonb_build_object('parent', 'edition-\(figurant)', 'position', 0, 'uuid', '\(copyUUID)')),
                '{manifest-\(figurant),parent}', to_jsonb('\(copyNodeID)'::text)
              )
            )::text
        WHERE id = '\(work.madrigalID)';
        UPDATE biblio_record_versions v
        SET metadata_json = m.metadata_json, shape_json = m.shape_json
        FROM bibliographic_madrigals m
        WHERE v.id = '\(work.versionID)' AND m.id = '\(work.madrigalID)';
        INSERT INTO biblio_record_origins (id, biblio_record_id, position, typed_json, created_at, step_id)
        VALUES ('55555555-5555-4555-8555-555555555551', '\(work.recordID)', 0,
          '{"language":"lat","title":"Gesta Danorum","type":"chronicle"}', now(),
          '55555555-5555-4555-8555-555555555552');
        INSERT INTO biblio_record_origin_relations (id, origin_id, position, relation)
        VALUES ('55555555-5555-4555-8555-555555555553', '55555555-5555-4555-8555-555555555551', 0, 'adaptation_of');
        """)

      try await withPage(engine, gnorium, cookies: [admin.cookie]) { page in
        // 1. Subtitles on both biblio and lexico amendment pages.
        try await page.openHydrated("\(word.path)/amendments/new")
        try await expect(page.locator(".form-header-subtitle")).toHaveText(
          "Amend the lexico-record or its origin, or edit, shift, remove, or add one sentiment.")

        let amendURL = "\(work.path)/amendments/new"
        try await page.openHydrated(amendURL)
        try await Self.dropDraft(page)
        try await page.openHydrated(amendURL)
        try await expect(page.locator(".form-header-subtitle")).toHaveText(
          "Amend the biblio-record or its origin, or edit, shift, remove, or add one testament.")

        let copyNode = page.locator("[data-testament-node='\(copyNodeID)']")
        let manifestNode = page.locator("[data-testament-node='manifest-\(figurant)']")
        let workNode = page.locator("[data-testament-node='work']")
        let copySupports = copyNode.locator(".supported-by-view[data-supported-by-key='\(copyNodeID)-supported-by']")
        let copyOwners = page.locator("#\(copyNodeID)-former-owner-list > [data-item-section='true']")

        // Wait for async `.origin-field-record` fragment load to complete and
        // verify it does NOT mark `work` edited or freeze testament nodes.
        try await expect(page.locator(".origin-field-record input[name$='-record']").first, timeout: .seconds(15))
          .toBeAttached()
        try await Task.sleep(for: .milliseconds(300))

        try await expect(workNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copyNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(manifestNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copyOwners).toHaveCount(2)
        try await expect(copyOwners.nth(0)).toHaveAttribute("data-row-id", owner1)
        try await expect(copyOwners.nth(1)).toHaveAttribute("data-row-id", owner2)
        try await expect(copySupports.locator(".supported-by-group[data-support-new='true']")).toHaveCount(0)

        // 2. Benign click (opening Metadata accordion) must NOT save a draft.
        try await copyNode.locator(".accordion-summary").first.click()
        try await Task.sleep(for: .milliseconds(700))
        let afterBenignClick = try await page.evaluate(
          "localStorage.getItem('gnorium:draft:' + location.pathname) || ''", as: String.self)
        #expect(afterBenignClick.isEmpty, "benign clicks must not persist an unedited draft: \(afterBenignClick.prefix(200))")

        // 3. Stale unversioned corrupt draft (pre-fix rows:row-ids collision) is evicted cleanly on load.
        let corruptDraft = """
          {"former-owner-item1-text-input":"Sir Thomas Hanmer","former-owner-item2-text-input":"Sir William Bunbury",\
          "rows:row-ids":"former-owner|\(owner1),\(owner2)\\nformer-owner|AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA,BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB",\
          "rows:supports":"\(copyNodeID)-supported-by|\(supA)=formerOwners:\(owner1)+formerOwners:\(owner2),\(supB)=formerOwners:\(owner2),\(supC)=formerOwners:\(owner2)"}
          """
        _ = try await page.evaluate(
          "localStorage.setItem('gnorium:draft:' + location.pathname, \(String(data: try JSONEncoder().encode(corruptDraft), encoding: .utf8)!))"
        )
        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await Task.sleep(for: .milliseconds(300))
        let afterEvict = try await page.evaluate(
          "localStorage.getItem('gnorium:draft:' + location.pathname) || ''", as: String.self)
        #expect(afterEvict.isEmpty, "stale unversioned draft must be evicted on load")
        try await expect(workNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copyNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(manifestNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copySupports.locator(".supported-by-group[data-support-new='true']")).toHaveCount(0)
        try await expect(copySupports.locator(".supported-by-group")).toHaveCount(2)
        try await expect(copyOwners.nth(0)).toHaveAttribute("data-row-id", owner1)
        try await expect(copyOwners.nth(1)).toHaveAttribute("data-row-id", owner2)

        // 4. Genuine edit on work + TWO consecutive reloads must preserve copy's
        // former-owner row IDs and multi-citation supports with zero sup* splits.
        let titleInput = workNode.locator("input[name='title']").first
        if !(try await titleInput.isVisible()) {
          try await workNode.locator(".accordion-summary").first.click()
        }
        let origTitle = try await titleInput.inputValue()
        try await titleInput.fill(origTitle + " (pass 1)")
        let kept1 = try await Self.kept(page, holding: ["(pass 1)", "\"_version\":", "\(copyNodeID)-former-owner-list"])
        #expect(kept1.contains("rows:item-counts"), "draft records per-list item counts")

        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(titleInput, timeout: .seconds(15)).toHaveValue(origTitle + " (pass 1)")
        try await expect(copyOwners).toHaveCount(2)
        try await expect(copyOwners.nth(0)).toHaveAttribute("data-row-id", owner1)
        try await expect(copyOwners.nth(1)).toHaveAttribute("data-row-id", owner2)
        try await expect(copySupports.locator(".supported-by-group[data-support-new='true']")).toHaveCount(0)
        try await expect(copySupports.locator(".supported-by-group")).toHaveCount(2)
        // Work is the edited subject (not copy!): copy and manifest are frozen while work stays open.
        try await expect(workNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copyNode).toHaveAttribute("data-testament-frozen", "true")
        try await expect(manifestNode).toHaveAttribute("data-testament-frozen", "true")

        // Second reload (this was what previously wiped all 9 row-ids and spawned sup1..sup7).
        if !(try await titleInput.isVisible()) {
          try await workNode.locator(".accordion-summary").first.click()
        }
        try await titleInput.fill(origTitle + " (pass 2)")
        _ = try await Self.kept(page, holding: ["(pass 2)"])
        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
        try await expect(titleInput, timeout: .seconds(15)).toHaveValue(origTitle + " (pass 2)")
        try await expect(copyOwners).toHaveCount(2)
        try await expect(copyOwners.nth(0)).toHaveAttribute("data-row-id", owner1)
        try await expect(copyOwners.nth(1)).toHaveAttribute("data-row-id", owner2)
        try await expect(copySupports.locator(".supported-by-group[data-support-new='true']")).toHaveCount(0)
        try await expect(copySupports.locator(".supported-by-group")).toHaveCount(2)

        // Undo the edit: all nodes open again.
        if !(try await titleInput.isVisible()) {
          try await workNode.locator(".accordion-summary").first.click()
        }
        try await titleInput.fill(origTitle)
        try await expect(workNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(copyNode).toHaveAttribute("data-testament-frozen", "false")
        try await expect(manifestNode).toHaveAttribute("data-testament-frozen", "false")

        try await Self.dropDraft(page)
        try await page.expectNoErrors()
      }
    } catch {
      try await clean()
      throw error
    }
    try await clean()
  }
}
