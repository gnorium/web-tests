import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Submit Testament keeps its draft in `localStorage` as it is typed
/// (`ActionGateView.keepsDraft`), and a reload puts back the form as it was
/// left: not only the values, but the rows the page added and removed
/// (`DraftRows`)—Origin steps at every depth, two Voices, two Genres, a
/// step's two Relations—numbered as before, and a testament node taken out
/// stays out. Signed out: the form is drawn and kept the same, and nothing
/// is posted.
@Suite("Submit Testament draft")
struct SubmitTestamentDraftTests {
  static let form = "/mission-control/submit/testament"

  @Test(arguments: gnorium.engines)
  func aReloadPutsBackTheRows(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()
      try await page.openHydrated(Self.form)

      let field = page.locator(".origin-field-view")
      let rows = field.locator("[data-origin-row='true']")
      let title = { (key: String) in field.locator("input[name='\(key)-title']") }
      let section = { (list: String) in page.locator("[data-item-list='\(list)'] > [data-item-section='true']") }
      let typed = { (list: String, index: Int) in
        section(list).nth(index).locator(".combobox-view input[type='text']").first
      }

      // Two voices, two genres.
      try await typed("work-voice", 0).fill("Web tests Voice One")
      try await page.locator("[data-item-list='work-voice'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(section("work-voice")).toHaveCount(2)
      try await typed("work-voice", 1).fill("Web tests Voice Two")
      try await typed("work-genre", 0).fill("Web tests genre one")
      try await page.locator("[data-item-list='work-genre'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(section("work-genre")).toHaveCount(2)
      try await typed("work-genre", 1).fill("Web tests genre two")

      // Origins 1, 2 (with 2.1 under it) and 3 via live DAG modals.
      let testaments = TreeStepper(page, tree: "submission-tree-outliner")
      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(1)
      let first = try #require(try await rows.nth(0).getAttribute("data-origin-key"))
      try await title(first).fill("Web tests origin one")
      try await rows.nth(0).locator(".origin-field-done-step").click()

      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(2)
      let second = try #require(try await rows.nth(1).getAttribute("data-origin-key"))
      try await title(second).fill("Web tests origin two")
      // Two relations on origin 2.
      let relation = rows.nth(1).locator(".origin-field-relation")
      try await relation.locator(".dropdown-trigger").click()
      try await relation.locator(".dropdown-option[data-value='translation_of']").filter(visible: true).first.click()
      try await relation.locator(".dropdown-option[data-value='abridgment_of']").filter(visible: true).first.click()
      try await page.keyboard.press("Escape")
      try await expect(field.locator("input[name='\(second)-relation']"))
        .toHaveValue("translation_of,abridgment_of")
      // Nested origin 2.1 under origin 2 via "+ Origin" inside origin 2's modal.
      try await rows.nth(1).locator(".origin-field-add-child").click()
      try await expect(rows).toHaveCount(3)
      let nested = try #require(try await rows.nth(2).getAttribute("data-origin-key"))
      try await title(nested).fill("Web tests origin two one")
      try await rows.nth(2).locator(".origin-field-done-step").click()

      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(4)
      let third = try #require(try await rows.nth(3).getAttribute("data-origin-key"))
      try await title(third).fill("Web tests origin three")
      try await rows.nth(3).locator(".origin-field-done-step").click()

      // Default-out nodes (division, impression, issue) start removed; remove
      // the copy (1.1, level 5) and confirm the digitization (level 6) shifts to 1.1.
      let division = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='2']")
      let impression = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='3']")
      let issue = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='4']")
      try await expect(division).toHaveAttribute("data-outliner-removed", "true")
      try await expect(impression).toHaveAttribute("data-outliner-removed", "true")
      try await expect(issue).toHaveAttribute("data-outliner-removed", "true")
      let copyNode = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='5']")
      try await testaments.remove("Remove testament 1.1.")
      try await expect(copyNode).toHaveAttribute("data-outliner-removed", "true")

      // Kept a moment after the last change.
      try await expect(page.locator("html"), timeout: .seconds(5)).toHaveAttribute("data-wasm-status", "started")
      var kept = ""
      for _ in 0..<20 {
        kept = try await page.readActionGateDraft()
        if kept.contains("rows:testament") && kept.contains("Web tests origin three") { break }
        try await Task.sleep(for: .milliseconds(250))
      }
      #expect(kept.contains("rows:origins-biblio-record"), "the draft records the origin steps")

      _ = try await page.reload()
      try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")

      // Every step back, by its own key, wired under its parent and drawn in the live DAG.
      try await expect(rows, timeout: .seconds(15)).toHaveCount(4)
      try await expect(title(first)).toHaveValue("Web tests origin one")
      try await expect(title(second)).toHaveValue("Web tests origin two")
      try await expect(title(nested)).toHaveValue("Web tests origin two one")
      try await expect(title(third)).toHaveValue("Web tests origin three")
      try await expect(rows.nth(2)).toHaveAttribute("data-origin-parent", second)
      try await expect(field.locator("input[name='\(second)-relation']")).toHaveValue("translation_of,abridgment_of")
      try await expect(relation.locator(".dropdown-selected-text")).toContainText("Abridgment")
      try await expect(field.locator(".graph-dag-view")).toContainText("Web tests origin two one")
      try await expect(field.locator(".graph-dag-edge-label").filter(hasText: "translation and abridgment")).toHaveCount(1)

      // The voices and genres, each row back with its value.
      try await expect(section("work-voice")).toHaveCount(2)
      try await expect(page.locator("input[name='work-voice-item1-text-input']")).toHaveValue("Web tests Voice One")
      try await expect(page.locator("input[name='work-voice-item2-text-input']")).toHaveValue("Web tests Voice Two")
      try await expect(typed("work-voice", 1)).toHaveValue("Web tests Voice Two")
      try await expect(section("work-genre")).toHaveCount(2)
      try await expect(page.locator("input[name='work-genre-item1-text-input']")).toHaveValue("Web tests genre one")
      try await expect(page.locator("input[name='work-genre-item2-text-input']")).toHaveValue("Web tests genre two")

      // The copy stays out alongside the default-out levels; the digitization is 1.1 now.
      try await expect(division).toHaveAttribute("data-outliner-removed", "true")
      try await expect(impression).toHaveAttribute("data-outliner-removed", "true")
      try await expect(issue).toHaveAttribute("data-outliner-removed", "true")
      try await expect(copyNode).toHaveAttribute("data-outliner-removed", "true")
      let digitization = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='6']")
      try await expect(digitization).toHaveAttribute("data-outliner-removed", "false")
      try await expect(digitization.locator(":scope > .outliner-row .record-node-number")).toHaveText("1.1")
      #expect(try await testaments.choices("remove").contains("Remove testament 1.1."))

      try await page.clearActionGateDraft()
    }
  }

  /// The Carrier comes back from a kept draft chosen, its control showing
  /// it and not only its value (user, 2026-11-03). A browser that restores
  /// the page's form state (a tab reopened or brought back, a history
  /// entry; Firefox on a reload) puts the hidden value back before the page
  /// hydrates: the draft's value was then already there, and the control
  /// kept the "Carrier" the page drew while the Publication the choice
  /// reveals came back with its place. `restored` writes the value at
  /// DOMContentLoaded, as such a browser does.
  @Test(arguments: gnorium.engines, [false, true])
  func aReloadShowsTheCarrierChosen(engine: BrowserEngine, restored: Bool) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()
      try await page.openHydrated(Self.form)

      let carrier = page.locator(".dropdown-view:has(#testament-carrier)")
      let publication = page.locator(".activity-statement-view[data-as-namespace='publication']").first
      let place = publication.locator("input[name='as-publication-place-item1-text-input']")
      try await carrier.locator(".dropdown-trigger").click()
      try await carrier.locator(".dropdown-option[data-value='print']").click()
      try await expect(carrier.locator(".dropdown-selected-text")).toHaveText("Print")
      try await expect(publication).toBeVisible()
      try await place.fill("London, England")

      var kept = ""
      for _ in 0..<20 {
        kept = try await page.readActionGateDraft()
        if kept.contains("\"carrier\":\"print\"") && kept.contains("London, England") { break }
        try await Task.sleep(for: .milliseconds(250))
      }
      #expect(kept.contains("\"carrier\":\"print\""), "the draft keeps the Carrier")

      if restored {
        try await page.addInitScript(
          "document.addEventListener('DOMContentLoaded', () => { const c = document.getElementById('testament-carrier'); if (c) c.value = 'print'; });"
        )
      }
      _ = try await page.reload()
      try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")

      try await expect(place, timeout: .seconds(15)).toHaveValue("London, England")
      try await expect(publication).toBeVisible()
      try await expect(page.locator("#testament-carrier")).toHaveValue("print")
      try await expect(carrier.locator(".dropdown-selected-text")).toHaveText("Print")
      try await expect(carrier.locator(".dropdown-selected-text")).toHaveAttribute("data-selected", "true")
      try await expect(carrier.locator(".dropdown-option[data-value='print']")).toHaveAttribute("data-selected", "true")

      try await page.clearActionGateDraft()
    }
  }

  /// A draft that does not read (rows naming keys no selector may hold,
  /// levels that do not exist, a truncated object) never breaks the page:
  /// it hydrates, the rows stay as the server drew them, and the form works.
  @Test(arguments: gnorium.engines)
  func aBrokenDraftKeepsThePage(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.writeActionGateDraft(
        #"{"rows:origins-biblio-record":"|origin-1'];x|||\n|a|b|c|d|e\nzz","rows:testament":"9:3,abc","title":"Kept", "x":"#)
      try await page.openHydrated(Self.form)
      let field = page.locator(".origin-field-view")
      try await expect(field.locator("[data-origin-row='true']")).toHaveCount(0)
      // Division, impression, and issue start out by default (`SubmissionTreeView.testamentChain`).
      try await expect(page.locator(".outliner-item[data-testament-draft='true'][data-outliner-removed='true']"))
        .toHaveCount(3)
      try await field.locator(".origin-field-add-root").click()
      try await expect(field.locator("[data-origin-row='true']")).toHaveCount(1)
      try await page.clearActionGateDraft()
    }
  }

  /// A Submit the server turns back draws the form again with every entry
  /// posted, and the rows the page had added come back from them
  /// (`DraftRows.carry`): the origins at every depth, numbered as left, the
  /// voices, the Carrier chosen as it was, and the testament node taken out
  /// stays out. Signed out, the
  /// server refuses the post ("Sign in…"); the form's own submit listeners
  /// run as for a real Submit, then the form posts.
  @Test(arguments: gnorium.engines)
  func aRefusedSubmitPutsBackTheRows(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()
      try await page.openHydrated(Self.form)

      let field = page.locator(".origin-field-view")
      let rows = field.locator("[data-origin-row='true']")
      let title = { (key: String) in field.locator("input[name='\(key)-title']") }
      let voices = page.locator("[data-item-list='work-voice'] > [data-item-section='true']")

      try await voices.nth(0).locator(".combobox-view input[type='text']").first.fill("Web tests Voice One")
      try await page.locator("[data-item-list='work-voice'] > [data-item-add-btn='true'] .item-add-btn").click()
      try await expect(voices).toHaveCount(2)
      try await voices.nth(1).locator(".combobox-view input[type='text']").first.fill("Web tests Voice Two")
      let testaments = TreeStepper(page, tree: "submission-tree-outliner")
      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(1)
      let first = try #require(try await rows.nth(0).getAttribute("data-origin-key"))
      try await title(first).fill("Web tests origin one")
      try await rows.nth(0).locator(".origin-field-done-step").click()

      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(2)
      let second = try #require(try await rows.nth(1).getAttribute("data-origin-key"))
      try await title(second).fill("Web tests origin two")
      try await rows.nth(1).locator(".origin-field-add-child").click()
      try await expect(rows).toHaveCount(3)
      let nested = try #require(try await rows.nth(2).getAttribute("data-origin-key"))
      try await title(nested).fill("Web tests origin two one")
      try await rows.nth(2).locator(".origin-field-done-step").click()

      try await field.locator(".origin-field-add-root").click()
      try await expect(rows).toHaveCount(4)
      let third = try #require(try await rows.nth(3).getAttribute("data-origin-key"))
      try await title(third).fill("Web tests origin three")
      try await rows.nth(3).locator(".origin-field-done-step").click()
      let carrier = page.locator(".dropdown-view:has(#testament-carrier)")
      try await carrier.locator(".dropdown-trigger").click()
      try await carrier.locator(".dropdown-option[data-value='print']").click()
      // The volume (1.1) first: the level right under an edition.
      try await testaments.remove("Remove testament 1.1.")
      try await expect(page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='2']"))
        .toHaveAttribute("data-outliner-removed", "true")
      try await testaments.remove("Remove testament 1.1.")
      let impression = page.locator(".outliner-item[data-testament-draft='true'][data-draft-level='3']")
      try await expect(impression).toHaveAttribute("data-outliner-removed", "true")
      // No kept draft to fall back on: only the post brings them back.
      try await Task.sleep(for: .milliseconds(600))
      try await page.clearActionGateDraft()

      _ = try await page.evaluate(
        """
        (() => {
          const form = document.querySelector('form.submit-testament-form');
          form.dispatchEvent(new Event('submit', { cancelable: true, bubbles: true }));
          HTMLFormElement.prototype.submit.call(form);
          return true;
        })()
        """)
      try await expect(page.locator(".submit-testament-posted"), timeout: .seconds(20)).toHaveCount(1)
      try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".alert-view").filter(hasText: "Sign in to submit a testament.")).toHaveCount(1)

      try await expect(rows, timeout: .seconds(15)).toHaveCount(4)
      try await expect(title(first)).toHaveValue("Web tests origin one")
      try await expect(title(second)).toHaveValue("Web tests origin two")
      try await expect(title(nested)).toHaveValue("Web tests origin two one")
      try await expect(title(third)).toHaveValue("Web tests origin three")
      try await expect(rows.nth(2)).toHaveAttribute("data-origin-parent", second)
      try await expect(field.locator(".graph-dag-view")).toContainText("Web tests origin two one")
      try await expect(voices).toHaveCount(2)
      try await expect(page.locator("input[name='work-voice-item2-text-input']")).toHaveValue("Web tests Voice Two")
      try await expect(page.locator("#testament-carrier")).toHaveValue("print")
      try await expect(carrier.locator(".dropdown-selected-text")).toHaveText("Print")
      try await expect(impression).toHaveAttribute("data-outliner-removed", "true")

      try await page.clearActionGateDraft()
    }
  }

  /// Cross-tab draft updates stay implicit: another tab writing the same
  /// ActionGate draft key never raises a conflict alert, leaves in-progress
  /// edits in this tab undisturbed, and the next local edit writes directly
  /// to the shared key with no conflict fork key.
  @Test(arguments: gnorium.engines)
  func crossTabDraftUpdateStaysImplicitWithNoConflictBanner(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()
      try await page.openHydrated(Self.form)

      let voiceInput = page.locator("[data-item-list='work-voice'] > [data-item-section='true']")
        .nth(0).locator(".combobox-view input[type='text']").first
      try await voiceInput.fill("Local tab voice")

      var kept = ""
      for _ in 0..<20 {
        kept = try await page.readActionGateDraft()
        if kept.contains("Local tab voice") { break }
        try await Task.sleep(for: .milliseconds(250))
      }
      #expect(kept.contains("Local tab voice"))

      _ = try await page.evaluate("""
        (() => {
          const key = \(Page.actionGateDraftKeyJS);
          const payload = JSON.stringify({ _draftRev: 'other-tab-rev', 'work-voice-item1-text-input': 'Other tab voice' });
          localStorage.setItem(key, payload);
          window.dispatchEvent(new StorageEvent('storage', {
            key,
            newValue: payload,
            storageArea: localStorage,
          }));
          return true;
        })()
        """, as: Bool.self)
      try await Task.sleep(for: .milliseconds(200))

      try await expect(voiceInput).toHaveValue("Local tab voice")
      try await expect(page.locator(".action-gate-draft-conflict")).toHaveCount(0)

      try await voiceInput.fill("Local tab voice refined")
      var updated = ""
      for _ in 0..<20 {
        updated = try await page.readActionGateDraft()
        if updated.contains("Local tab voice refined") { break }
        try await Task.sleep(for: .milliseconds(250))
      }
      #expect(updated.contains("Local tab voice refined"))
      try await expect(page.locator(".action-gate-draft-conflict")).toHaveCount(0)
      let conflictKeyCount = try await page.evaluate(
        "Object.keys(localStorage).filter((k) => k.includes(':conflict:')).length",
        as: Int.self)
      #expect(conflictKeyCount == 0)

      try await page.clearActionGateDraft()
    }
  }

  /// Submitting an unchanged stale tab must preserve a newer divergent draft
  /// saved in another tab across both refused submissions and acknowledged
  /// successful landings.
  @Test(arguments: [BrowserEngine.chrome])
  func staleTabSubmitPreservesNewerDraftFromAnotherTab(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium) { tabA in
      try await tabA.openHydrated(Self.form)
      try await tabA.clearActionGateDraft()
      try await tabA.openHydrated(Self.form)

      let voiceA = tabA.locator("[data-item-list='work-voice'] > [data-item-section='true']")
        .nth(0).locator(".combobox-view input[type='text']").first
      try await voiceA.fill("Draft X from Tab A")
      var savedX = ""
      for _ in 0..<20 {
        savedX = try await tabA.readActionGateDraft()
        if savedX.contains("Draft X from Tab A") { break }
        try await Task.sleep(for: .milliseconds(200))
      }
      #expect(savedX.contains("Draft X from Tab A"))

      // Tab B opens in the same browser context (shared localStorage, separate sessionStorage).
      let tabB = try await tabA.context.newPage()
      tabB.defaultTimeout = gnorium.defaultTimeout
      try await tabB.setViewport(.desktop)
      try await tabB.openHydrated(Self.form)
      let voiceB = tabB.locator("[data-item-list='work-voice'] > [data-item-section='true']")
        .nth(0).locator(".combobox-view input[type='text']").first
      try await expect(voiceB, timeout: .seconds(15)).toHaveValue("Draft X from Tab A")

      // Tab B edits and persists newer Draft Y while Tab A stays unchanged on X.
      try await voiceB.fill("Draft Y newer from Tab B")
      var savedY = ""
      for _ in 0..<20 {
        savedY = try await tabB.readActionGateDraft()
        if savedY.contains("Draft Y newer from Tab B") { break }
        try await Task.sleep(for: .milliseconds(200))
      }
      #expect(savedY.contains("Draft Y newer from Tab B"))

      // 1. Stale Tab A submits unchanged X and is refused (signed out): Y must survive.
      _ = try await tabA.evaluate(
        """
        (() => {
          const form = document.querySelector('form.submit-testament-form');
          const gate = document.querySelector('.action-gate-view');
          if (gate) {
            for (const a of gate.querySelectorAll('.action-gate-alert')) a.remove();
          }
          form.dispatchEvent(new Event('submit', { cancelable: true, bubbles: true }));
          HTMLFormElement.prototype.submit.call(form);
          return true;
        })()
        """)
      try await expect(tabA.locator(".submit-testament-posted"), timeout: .seconds(20)).toHaveCount(1)
      try await expect(tabA.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
      let afterRefusal = try await tabB.readActionGateDraft()
      #expect(afterRefusal.contains("Draft Y newer from Tab B"), "Refused stale-tab submit must not overwrite Tab B's draft")

      // 2. Simulate an acknowledged successful landing after stale Tab A submits X:
      //    reopen Tab A on X while Tab B holds Y, trigger bubble-phase dropDraft,
      //    inject matching gnorium-draft-ack on reload, and verify Y survives ack.
      try await tabA.writeActionGateDraft(savedX)
      try await tabA.openHydrated(Self.form)
      try await expect(voiceA, timeout: .seconds(15)).toHaveValue("Draft X from Tab A")
      try await tabB.writeActionGateDraft(savedY)
      let ackToken = try await tabA.evaluate(
        """
        (() => {
          const form = document.querySelector('form.submit-testament-form');
          const gate = document.querySelector('.action-gate-view');
          if (gate) {
            for (const a of gate.querySelectorAll('.action-gate-alert')) a.remove();
          }
          form.dispatchEvent(new Event('submit', { cancelable: true, bubbles: true }));
          const input = document.querySelector("input[name='draft_ack_token']");
          return sessionStorage.getItem('gnorium:draft-submitted-token') || (input ? input.value : '');
        })()
        """, as: String.self)
      #expect(!ackToken.isEmpty)
      let beforeAck = try await tabB.readActionGateDraft()
      #expect(beforeAck.contains("Draft Y newer from Tab B"), "Stale-tab dropDraft must leave Tab B's draft intact")

      // Simulate landing on a destination document acknowledging Tab A's token.
      try await tabA.addInitScript(
        """
        document.addEventListener('DOMContentLoaded', () => {
          let meta = document.querySelector("meta[name='gnorium-draft-ack']");
          if (!meta) {
            meta = document.createElement('meta');
            meta.name = 'gnorium-draft-ack';
            document.head.appendChild(meta);
          }
          meta.content = '\(ackToken)';
        });
        """)
      _ = try await tabA.reload()
      try await expect(tabA.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
      let afterAck = try await tabB.readActionGateDraft()
      #expect(afterAck.contains("Draft Y newer from Tab B"), "Acknowledged stale-tab submission must not delete Tab B's newer draft")

      try await tabB.clearActionGateDraft()
    }
  }

  /// Signing in while an account draft already exists for the same form must
  /// preserve both the anonymous and account drafts until the user chooses
  /// which to retain, pausing autosave so neither payload is silently lost.
  @Test(arguments: [BrowserEngine.chrome])
  func signInPreservesExistingAccountDraftOnConflict(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()
      try await page.openHydrated(Self.form)

      let voiceInput = page.locator("[data-item-list='work-voice'] > [data-item-section='true']")
        .nth(0).locator(".combobox-view input[type='text']").first
      try await voiceInput.fill("Anonymous draft voice")
      var anonSaved = ""
      for _ in 0..<20 {
        anonSaved = try await page.readActionGateDraft()
        if anonSaved.contains("Anonymous draft voice") { break }
        try await Task.sleep(for: .milliseconds(200))
      }
      #expect(anonSaved.contains("Anonymous draft voice"))

      let acctScope = "acct-0123456789abcdef0123456789abcdef"
      // Seed an existing divergent account draft and mock /auth/status returning signedIn + acctScope.
      let seeded = try await page.evaluate(
        """
        (() => {
          const anonKey = \(Page.actionGateDraftKeyJS);
          const acctKey = anonKey.replace(':anon:', ':\(acctScope):');
          const anonObj = JSON.parse(localStorage.getItem(anonKey) || '{}');
          const acctObj = { ...anonObj, _draftRev: 'acct-existing-rev', 'work-voice-item1-text-input': 'Account saved voice' };
          localStorage.setItem(acctKey, JSON.stringify(acctObj));
          const realFetch = window.fetch.bind(window);
          window.fetch = function(input, init) {
            const url = typeof input === 'string' ? input : (input && input.url) || '';
            if (url.includes('/auth/status')) {
              return Promise.resolve(new Response(
                JSON.stringify({ signedIn: true, draftScope: '\(acctScope)' }),
                { status: 200, headers: { 'Content-Type': 'application/json' } }
              ));
            }
            return realFetch(input, init);
          };
          window.dispatchEvent(new Event('focus'));
          return { anonKey, acctKey };
        })()
        """)
      let anonKey = try #require(seeded["anonKey"].string)
      let acctKey = try #require(seeded["acctKey"].string)

      let banner = page.locator(".action-gate-draft-conflict")
      try await expect(banner, timeout: .seconds(10)).toBeVisible()

      // Even if the user types while conflict is unresolved, autosave stays paused
      // and neither draft in localStorage is silently overwritten.
      try await voiceInput.fill("Anonymous draft voice extra")
      try await Task.sleep(for: .milliseconds(600))
      let acctDuringConflict = try await page.evaluate("localStorage.getItem('\(acctKey)') || ''", as: String.self)
      let anonDuringConflict = try await page.evaluate("localStorage.getItem('\(anonKey)') || ''", as: String.self)
      #expect(acctDuringConflict.contains("Account saved voice"), "Account draft must not be overwritten before conflict resolution")
      #expect(anonDuringConflict.contains("Anonymous draft voice"), "Anonymous draft must not be discarded before conflict resolution")

      // Resolving with "Load account draft" restores the account draft and switches scope.
      try await banner.locator("[data-conflict-action='load-account']").click()
      try await expect(banner).toHaveCount(0)
      try await expect(voiceInput, timeout: .seconds(15)).toHaveValue("Account saved voice")
      let acctAfterLoad = try await page.evaluate("localStorage.getItem('\(acctKey)') || ''", as: String.self)
      #expect(acctAfterLoad.contains("Account saved voice"))

      _ = try await page.evaluate("(() => { localStorage.removeItem('\(anonKey)'); localStorage.removeItem('\(acctKey)'); return true; })()")
    }
  }

  /// An edit typed into a named field between critical and secondary hydration
  /// on a form with no existing saved draft must be saved once hydration finishes
  /// and restored on return.
  @Test(arguments: [BrowserEngine.chrome])
  func earlyEditDuringInitialHydrationPersistsAcrossReload(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated(Self.form)
      try await page.clearActionGateDraft()

      // Hold zero-delay secondary hydration timers until we dispatch a real user
      // edit right after critical hydration binds ActionGateHydration.
      try await page.addInitScript(
        """
        (() => {
          if (location.search.includes('early-hydration-pause=1')) {
            const realSetTimeout = window.setTimeout.bind(window);
            window.__pausedZeroTimers = [];
            window.__pauseZeroTimers = true;
            window.setTimeout = function(fn, delay, ...args) {
              if (window.__pauseZeroTimers && (!delay || delay === 0)) {
                const entry = { fn, args };
                window.__pausedZeroTimers.push(entry);
                return window.__pausedZeroTimers.length;
              }
              return realSetTimeout(fn, delay, ...args);
            };
            window.__flushPausedTimers = () => {
              window.__pauseZeroTimers = false;
              const queued = window.__pausedZeroTimers.splice(0);
              for (const item of queued) {
                try { item.fn(...item.args); } catch (e) { console.error(e); }
              }
            };
          }
        })()
        """)
      try await page.openHydrated("\(Self.form)?early-hydration-pause=1")

      // Critical hydration ran (WASM started), while secondary hydration is held.
      // Dispatch a real input on a named field before secondary hydration runs.
      let pausedCount = try await page.evaluate(
        """
        (() => {
          const input = document.querySelector("input[name='work-voice-item1-text-input']");
          if (!input) return -1;
          input.value = 'Early hydration edit';
          input.dispatchEvent(new Event('input', { bubbles: true }));
          const count = (window.__pausedZeroTimers || []).length;
          window.__flushPausedTimers();
          return count;
        })()
        """, as: Int.self)
      #expect(pausedCount >= 1, "Secondary hydration timer should have been paused before releasing")

      // Wait for restored/completed draft flush, then trigger pagehide and reload cleanly.
      var kept = ""
      for _ in 0..<20 {
        kept = try await page.readActionGateDraft()
        if kept.contains("Early hydration edit") { break }
        try await Task.sleep(for: .milliseconds(200))
      }
      #expect(kept.contains("Early hydration edit"), "Early edit during initial hydration must be saved")

      try await page.openHydrated(Self.form)
      let voice = page.locator("input[name='work-voice-item1-text-input']")
      try await expect(voice, timeout: .seconds(15)).toHaveValue("Early hydration edit")
      try await page.clearActionGateDraft()
    }
  }

  /// Syntactically valid maximum 32-bit integer identifiers in restored drafts
  /// for origins, quote sources, and supports must never overflow wasm32
  /// allocation counters when adding or removing rows afterward.
  @Test(arguments: [BrowserEngine.chrome])
  func maximumIntegerRestoredRowIdentifiersKeepRowControlsFunctional(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium) { page in
      // 1. Submit Testament: max-int origin + support identifiers.
      try await page.openHydrated(Self.form)
      try await page.writeActionGateDraft(
        #"{"rows:origins-biblio-record":"|origin-n2147483647|||","rows:supports":"supported-by-0|sup2147483647=title"}"#)
      try await page.openHydrated(Self.form)

      let originField = page.locator(".origin-field-view")
      try await originField.locator(".origin-field-add-root").click()
      let originRows = originField.locator("[data-origin-row='true']")
      try await expect(originRows).toHaveCount(1)
      try await originRows.nth(0).locator(".origin-field-remove-step").click()
      try await expect(originRows).toHaveCount(0)

      let workSupports = page.locator(".supported-by-view[data-supported-by-key='supported-by-0']").first
      if (try await workSupports.locator(".accordion-details").first.getAttribute("data-expanded")) == "false" {
        try await workSupports.locator(".accordion-summary").first.click()
      }
      let beforeSupports = try await workSupports.locator(".supported-by-citation").count()
      try await workSupports.locator(".supported-by-actions .supported-by-add").click()
      try await expect(workSupports.locator(".supported-by-citation")).toHaveCount(beforeSupports + 1)
      try await page.expectNoErrors()
      try await page.clearActionGateDraft()

      // 2. Submit Sentiment: max-int quote-source identifier.
      let sentimentForm = "/mission-control/submit/sentiment"
      try await page.openHydrated(sentimentForm)
      try await page.writeActionGateDraft(
        #"{"rows:quote-lists":"quote|quote-s1,quote-sn2147483647"}"#)
      try await page.openHydrated(sentimentForm)

      let sources = page.locator(".submit-sentiment-form .quote-sources-view")
      let boxes = sources.locator(".quote-source")
      let beforeBoxes = try await boxes.count()
      try await sources.locator(".quote-sources-add-btn").click()
      try await expect(boxes).toHaveCount(beforeBoxes + 1)
      try await boxes.last.locator(".quote-passage-source-remove").click()
      try await expect(boxes).toHaveCount(beforeBoxes)
      try await page.expectNoErrors()
      try await page.clearActionGateDraft()
    }
  }
}
