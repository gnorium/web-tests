import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A word inside a phrase (`<phr>`) opens the phrase's gloss first (user,
/// 2026-09-29, 2026-10-08): headed by the record a link over its words puts
/// it to, linked; its Term (as printed, lemma, class, language); the record
/// at a glance; then Words, each word an accordion with every row of its own
/// gloss, the one opened expanded. Phone and desktop, the page never wider
/// than the screen (user, 2026-11-03: a reader's footer scrolls inside
/// itself, a flat tree wraps).
/// Scratch rows made and removed by SQL.
@Suite("Gloss phrases", .serialized)
struct GlossPhraseTests {
  static let idiomService = "https://example.org/iiif/webtests-phrase"
  static let idiomTEI = """
    <TEI><text><body><pb n="1" facs="\(idiomService)/full/1300,/0/default.jpg"/>\
    <p><s><w lemma="he" class="pronoun">He</w> <phr xml:id="webtests-phrase" class="idiom" lemma="kick the bucket">\
    <w lemma="kick" class="verb" msd="Tense=Past">kicked</w> <w lemma="the" class="article">the</w> \
    <w lemma="bucket" class="noun">bucket</w></phr><pc>.</pc></s></p></body></text></TEI>
    """

  /// A word inside a phrase opens the phrase first: its type and lemma and
  /// the record a link over its words puts it to, then Words, each word an
  /// accordion, the one opened expanded.
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aWordOfAPhraseOpensThePhrase(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    var testament: ScratchTestament?
    var idiom: ScratchWord?
    var assignment: ScratchAssignment?
    func clean() async throws {
      assignment?.remove()
      idiom?.remove()
      testament?.remove()
      try await admin.remove()
    }
    do {
      let scratch = try ScratchTestament(owner: admin, tei: Self.idiomTEI)
      testament = scratch
      let word = try ScratchWord(owner: admin)
      idiom = word
      // The phrase's sentiment, assigned by its xml:id.
      assignment = try ScratchAssignment(
        owner: admin, testament: scratch, word: word, image: Self.idiomService, wordID: "webtests-phrase",
        surface: "kicked the bucket", lemma: "kick the bucket", wordClass: "idiom")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated(scratch.reading.work.path)
        _ = try await page.evaluate(
          """
          (() => { document.querySelector("[data-reader-url*='\(scratch.versionID)']").closest('.record-node')
            .querySelector(':scope > .accordion-details > .accordion-summary').click(); return true; })()
          """)
        // Its words are clicked once it has opened: while it grows, what
        // it holds moves under the pointer.
        try await expect(page.locator(".accordion-details[data-motion='enter-to']")).toHaveCount(0)
        let reader = page.locator(".artifact-view .tei-view").first
        try await reader.locator(".tei-word[data-line='1'][data-word='3']").click()
        // A popover on a wide screen, the sheet over the pane on a narrow one (user, 2026-11-01).
        let sheet = page.locator(".gloss-sheet")
        try await expect(sheet).toHaveAttribute("data-state", "open")
        // Clicking any word inside a `<phr>` highlights ALL member words of the phrase in blue.
        try await expect(reader.locator(".tei-word[data-gloss-active='true']")).toHaveTexts(["kicked", "the", "bucket"])
        let title = sheet.locator(".gloss-sheet-title")
        try await expect(title.locator(".breadcrumb-label-text")).toHaveText(word.title)
        try await expect(title.locator("a.record-label-title")).toHaveAttribute("href", word.path)
        let details = sheet.locator(".gloss-view")
        try await expect(details.locator(".node-value-view[data-current='true'] .node-value-text:not([data-native])"))
          .toHaveText("A leaf sense.")
        // Its words, the one opened expanded, each with its own gloss.
        let rows = details.locator(".gloss-word-row")
        try await expect(rows).toHaveCount(3)
        try await expect(rows.locator(".accordion-summary")).toHaveTexts(["kicked", "the", "bucket"])
        try await expect(rows.nth(1).locator(".gloss-word")).toBeVisible()
        try await expect(rows.nth(0).locator(".gloss-word")).toBeHidden()
        // Each word what a reader reads of it (user, 2026-11-09): its lemma
        // and its class; the phrase's markup is the phrase's card, never its rows.
        try await expect(rows.nth(1).locator(".datum-label")).toHaveTexts(["Lemma", "Class", "Lexico-record"])
        try await expect(rows.nth(1).locator(".datum-value")).toHaveTexts(["the", "Article", "—"])
        // A popover at most 320 tall (user, 2026-11-01): its body scrolls,
        // its header with its close button stays.
        if layout == .desktop {
          let fits = try await sheet.evaluate(
            """
            sheet => {
              const panel = sheet.querySelector('.sheet-panel');
              const body = sheet.querySelector('.dialog-sheet-body');
              const close = sheet.querySelector('.dialog-sheet-close');
              const height = panel.getBoundingClientRect().height;
              const top = close.getBoundingClientRect().top;
              body.scrollTop = body.scrollHeight;
              const scrolled = body.scrollTop > 0;
              const still = close.getBoundingClientRect().top === top;
              const wide = panel.getBoundingClientRect().width >= 320;
              return [height <= 320, scrolled, still, wide].join(',');
            }
            """)
          #expect(fits.string == "true,true,true,true", "\(fits)")
          // Native CSS Anchor Positioning: browser-composited scroll tracking with
          // zero inline top/left writes from WASM scroll listeners.
          let anchoredLock = try await page.evaluate(
            """
            (async () => {
              const sheet = document.querySelector('.gloss-sheet');
              const word = document.querySelector(".artifact-view .tei-view .tei-word[data-line='1'][data-word='3']");
              if (!sheet || !word) return 'missing';
              const anchored = sheet.getAttribute('data-anchored') === 'true';
              const noInlineCoords = () => sheet.style.top === '' && sheet.style.left === '';
              const gap = () => {
                const s = sheet.getBoundingClientRect(), w = word.getBoundingClientRect();
                const below = Math.abs((s.top - w.bottom) - 8);
                const above = Math.abs((w.top - s.bottom) - 8);
                return Math.min(below, above);
              };
              const gBefore = gap();
              const startY = window.scrollY;
              window.scrollBy({ top: startY > 40 ? -40 : 40, behavior: 'instant' });
              await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
              const moved = Math.abs(window.scrollY - startY);
              const gAfter = gap();
              const inlineClean = noInlineCoords();
              window.scrollTo({ top: startY, behavior: 'instant' });
              return JSON.stringify({ anchored, inlineClean, moved, gBefore: Math.round(gBefore * 100) / 100, gAfter: Math.round(gAfter * 100) / 100 });
            })()
            """)
          let lockStr = anchoredLock.string ?? ""
          #expect(lockStr.contains("\"anchored\":true"), "\(lockStr)")
          #expect(lockStr.contains("\"inlineClean\":true"), "\(lockStr)")
          let lockData = try JSONSerialization.jsonObject(with: Data(lockStr.utf8)) as? [String: Any]
          let gBefore = (lockData?["gBefore"] as? Double) ?? 999
          let gAfter = (lockData?["gAfter"] as? Double) ?? 999
          #expect(gBefore < 2 && gAfter < 2, "Expected 8px CSS-anchored gap with zero inline styles: \(lockStr)")
        }
        try await page.expectNoHorizontalOverflow()
        // Closing via the × button clears all multi-word phrase highlights.
        try await sheet.locator(".dialog-sheet-close").click()
        try await expect(sheet).toHaveAttribute("data-state", "closed")
        try await expect(reader.locator(".tei-word[data-gloss-active='true']")).toHaveCount(0)
        // Re-opening and closing via Escape also clears all highlights.
        try await reader.locator(".tei-word[data-line='1'][data-word='3']").click()
        try await expect(sheet).toHaveAttribute("data-state", "open")
        try await expect(reader.locator(".tei-word[data-gloss-active='true']")).toHaveCount(3)
        try await page.keyboard.press("Escape")
        try await expect(sheet).toHaveAttribute("data-state", "closed")
        try await expect(reader.locator(".tei-word[data-gloss-active='true']")).toHaveCount(0)
        try await page.expectNoErrors(ignoring: ["Failed to fetch"])
      }
    } catch {
      do { try await clean() } catch let removal {
        throw WebTestError("\(error)\n…and cleaning up failed too: \(removal)")
      }
      throw error
    }
    try await clean()
  }
}
