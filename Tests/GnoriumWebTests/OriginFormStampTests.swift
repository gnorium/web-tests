import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The Origin field on Submit Testament: its date is the work date model (an
/// exact date offers Month and Day, posted in `origins-json`); the tree's
/// "+ Origin 2.", "+ Origin 2.1." and "+ Support" stamp their rows from the page's templates,
/// so each is there within one frame of the click, its own date with a Month
/// and a Day; and a native name in another script never waits on Noto's
/// symbol faces.
@Suite("Origin form stamps")
struct OriginFormStampTests {
  static let form = "/mission-control/submit/bibliographic/testament"

  /// What a click leaves within one animation frame: rows added.
  static func addedWithinAFrame(_ selector: String, _ rows: String) -> String {
    """
    new Promise((done) => {
      const count = () => document.querySelectorAll(\(rows)).length;
      const before = count();
      document.querySelector(\(selector)).click();
      requestAnimationFrame(() => done(count() - before));
    })
    """
  }

  @Test(arguments: gnorium.engines)
  func originsHaveMonthAndDayAndAddAtOnce(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      _ = try await page.evaluate("localStorage.removeItem('gnorium:draft:' + location.pathname)")
      try await page.openHydrated(Self.form)
      let field = page.locator(".origin-field-view").first
      let rows = field.locator("[data-origin-row='true']")
      try await expect(rows).toHaveCount(0)
      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(1)
      let row = rows.first
      let modal = row.locator("dialog.origin-field-modal")
      try await expect(modal).toHaveAttribute("open")
      let key = try #require(try await row.getAttribute("data-origin-key"))

      // An exact date offers a Month and a Day, as a work's date does.
      let date = row.locator(".form-date-view")
      try await expect(date.locator(".form-date-month-group")).toHaveCount(1)
      try await expect(date.locator(".form-date-day-group")).toHaveCount(1)
      let qualifier = date.locator(".dropdown-view:has(#\(key)-year-qualifier)")
      try await qualifier.locator(".dropdown-trigger").click()
      try await qualifier.locator(".dropdown-option[data-value='exact']").filter(visible: true).first.click()
      try await expect(date.locator(".form-date-month-group")).toBeVisible()
      try await expect(date.locator(".form-date-day-group")).toBeVisible()
      try await row.locator("#\(key)-title").fill("Web tests origin dated")
      try await row.locator("input[name='\(key)-year']").fill("1754")
      let month = date.locator(".dropdown-view:has(#\(key)-month)")
      try await month.locator(".dropdown-trigger").click()
      try await month.locator(".dropdown-option[data-value='january']").filter(visible: true).first.click()
      try await row.locator("input[name='\(key)-day']").fill("28")
      let json = field.locator("input[name='origins-json']")
      let posted = try await json.inputValue()
      #expect(posted.contains("\"month\":\"january\",\"day\":28"))
      try await row.locator(".origin-field-done-step").click()
      try await expect(modal).not.toHaveAttribute("open")

      // "+ Origin" stamps a second step within one frame of the click, with its
      // own Month and Day.
      let added = try await page.evaluate(
        Self.addedWithinAFrame(
          "'.origin-field-view .origin-field-add-root'",
          "'.origin-field-view [data-origin-row=\"true\"]'"), as: Int.self)
      #expect(added == 1)
      try await expect(rows).toHaveCount(2)
      let second = try #require(try await rows.nth(1).getAttribute("data-origin-key"))
      #expect(second != key)
      try await expect(rows.nth(1).locator("dialog.origin-field-modal")).toHaveAttribute("open")
      try await expect(rows.nth(1).locator("input[name='\(second)-day']")).toHaveCount(1)
      try await expect(rows.nth(1).locator("input[name='\(second)-month']")).toHaveCount(1)
      // Its controls bound: its date's qualifier works.
      let secondQualifier = rows.nth(1).locator(".dropdown-view:has(#\(second)-year-qualifier)")
      try await secondQualifier.locator(".dropdown-trigger").click()
      try await secondQualifier.locator(".dropdown-option[data-value='exact']").filter(visible: true).first.click()
      try await expect(rows.nth(1).locator(".form-date-day-group")).toBeVisible()

      // "+ Origin" inside step 2's "Origins of this step" stamps a child step
      // within one frame too, with "—" (never "origin") on its unset edge; closing
      // a freshly added node while completely empty discards the blank stub.
      let nested = try await page.evaluate(
        Self.addedWithinAFrame(
          "'.origin-field-view [data-origin-key=\"\(second)\"] .origin-field-add-child'",
          "'.origin-field-view [data-origin-row=\"true\"]'"), as: Int.self)
      #expect(nested == 1)
      try await expect(rows).toHaveCount(3)
      try await expect(field.locator(".origin-dag-edge-label").filter(hasText: "—").first).toBeAttached()
      try await rows.nth(2).locator(".origin-field-done-step").click()
      try await expect(rows).toHaveCount(2)

      // Reopen the first step from the live DAG and stamp a Support card.
      try await field.locator(".origin-dag-node[data-origin-step-key='\(key)']").click()
      try await expect(modal).toHaveAttribute("open")
      // No supports yet: the empty list takes no gap above "+ Support".
      try await expect(row.locator(".supported-by-list")).toHaveCSS("display", "none")
      // "+ Support": a card at once, its claim the step, its Source accordion
      // of fields, its record field asked for; its quote under them.
      let quotes = try await page.evaluate(
        Self.addedWithinAFrame(
          "'.origin-field-view [data-origin-key=\"\(key)\"] .supported-by-add'",
          "'.origin-field-view .supported-by-citation'"), as: Int.self)
      #expect(quotes == 1)
      let citation = row.locator(".supported-by-citation").first
      let source = citation.locator(".evidence-source-view")
      try await expect(source.locator(".source-accordion-view .accordion-title").first).toHaveText("Citation")
      try await expect(source.locator(".quote-passage-record .origin-record-field-view"), timeout: .seconds(15))
        .toHaveCount(1)
      let card = source.locator(".quote-passage-quotes > .quote-passage-quote").first
      try await expect(card.locator(":scope > .quote-passage-reader")).toHaveCount(1)
      // No quote asks a Certainty (user, 2026-11-11): the step's own says it (voices keep their own certainty).
      try await expect(source.locator("input[name$='-certainty']:not([name*='-voice-'])")).toHaveCount(0)
      try await expect(source.locator(".source-accordion-view .quote-passage-quote")).toHaveCount(1)
      // Remove citation removes its support card.
      let remove = citation.locator(".quote-passage-actions .quote-passage-citation-remove")
      try await expect(remove).toHaveText("Citation")
      try await remove.click()
      try await expect(field.locator(".supported-by-citation")).toHaveCount(0)

      // Node actions sit in the modal body; Done sits alone as a large button in the modal footer.
      try await expect(row.locator(".origin-field-modal-body .origin-field-step-actions .origin-field-remove-step"))
        .toHaveCount(1)
      try await expect(row.locator(".origin-field-modal-body .origin-field-step-actions .origin-field-add-child"))
        .toHaveCount(1)
      try await expect(row.locator(".modal-dialog-footer .origin-field-done-step.button-size-large")).toHaveCount(1)
      try await expect(row.locator(".modal-dialog-footer .origin-field-remove-step")).toHaveCount(0)
      try await row.locator(".origin-field-done-step").click()
    }
  }

  /// Wave 24.3 #5: switching a step with child nodes to a targetless relation
  /// (`coinage`) omits its hidden descendants from the live DAG, matching the
  /// serialized `origins-json`.
  @Test(arguments: gnorium.engines)
  func targetlessOriginHidesChildNodesFromLiveDAG(engine: BrowserEngine) async throws {
    let lexicoForm = "/mission-control/submit/lexicographic/sentiment"
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(lexicoForm)
      _ = try await page.evaluate("localStorage.removeItem('gnorium:draft:' + location.pathname)")
      try await page.openHydrated(lexicoForm)
      let field = page.locator(".origin-field-view").first
      let rows = field.locator("[data-origin-row='true']")
      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(1)
      let parent = rows.first
      let parentKey = try #require(try await parent.getAttribute("data-origin-key"))
      try await parent.locator("#\(parentKey)-form").fill("Parent root")
      try await parent.locator(".origin-field-add-child").click()
      try await expect(rows).toHaveCount(2)
      let child = rows.nth(1)
      let childKey = try #require(try await child.getAttribute("data-origin-key"))
      try await child.locator("#\(childKey)-form").fill("Grandparent root")
      try await child.locator(".origin-field-done-step").click()
      try await expect(field.locator(".origin-dag-node[data-origin-step-key='\(childKey)']")).toHaveCount(1)
      try await field.locator(".origin-dag-node[data-origin-step-key='\(parentKey)']").click()
      try await expect(parent.locator("dialog.origin-field-modal")).toHaveAttribute("open")
      let relation = parent.locator(".origin-field-relation")
      try await relation.locator(".dropdown-trigger").click()
      try await relation.locator(".dropdown-option[data-value='coinage']").filter(visible: true).first.click()
      try await parent.locator(".origin-field-done-step").click()
      try await expect(field.locator(".origin-dag-node[data-origin-step-key='\(childKey)']")).toHaveCount(0)
      let posted = try await field.locator("input[name='origins-json']").inputValue()
      #expect(!posted.contains("Grandparent root"))
    }
  }

  /// A native name in another script never waits on Noto's symbol faces:
  /// their ranges leave it out, so nothing is left to load for it.
  @Test(arguments: gnorium.engines)
  func nativeNamesWaitOnNoSymbolFace(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      let ready = try await page.evaluate(
        "document.fonts.check('16px \"Noto Sans Symbols\", \"Noto Sans Symbols 2\"', 'हिन्दी 中文 العربية ქართული')",
        as: Bool.self)
      #expect(ready)
    }
  }
}
