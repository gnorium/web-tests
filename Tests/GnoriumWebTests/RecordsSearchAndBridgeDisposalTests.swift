import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Browser tests for records search synchronization, live status announcements, and bridge disposal:
/// 1. Desktop sidebar and mobile slide-drawer records search forms share
///    request sequence, debounce timer, and table ownership, keep their
///    query/radio/placeholder synced, and drop out-of-order stale responses.
/// 2. Both `/lexico-records` and `/biblio-records` render a persistent
///    visually-hidden `role="status"` live region outside `.records-results-view`
///    that announces updated counts and zero-result empty messages across swaps.
/// 3. Permanently discarded DOM nodes across repeated Unicode grid resizes,
///    logo sprite promotion, and successive records searches immediately release
///    their JS/WASM bridge handles via `forgetIfDetached()`.
@Suite("Records search, live status, and bridge disposal", .serialized)
struct RecordsSearchAndBridgeDisposalTests {
  // MARK: - Desktop vs. mobile concurrency & sibling form sync

  @Test
  func desktopAndMobileSearchShareConcurrencyAndSyncForms() async throws {
    try gnorium.requireEngine(.chrome)
    try await Self.withScratchFixtures { _, wordA, wordB in
      try await withPage(.chrome, gnorium, viewport: .init(width: 1280, height: 900)) { page in
        try await page.openHydrated("/lexico-records")
        try await Self.waitForSecondaryHydration(page)

        let desktopForm = page.locator(".container-view [data-records-search='true']")
        let mobileForm = page.locator("#navbar-slide-sidebar-slot [data-records-search='true']")
        try await expect(desktopForm).toHaveCount(1)
        try await expect(mobileForm).toHaveCount(1)

        let desktopInput = desktopForm.locator(".search-bar-input")
        let mobileInput = mobileForm.locator(".search-bar-input")

        // Desktop radio change immediately syncs mobile radio & placeholder.
        try await desktopForm.locator("input[name='field'][value='language']").check()
        try await expect(desktopInput).toHaveAttribute("placeholder", "Search language")
        try await expect(mobileForm.locator("input[name='field'][value='language']")).toBeChecked()
        try await expect(mobileInput).toHaveAttribute("placeholder", "Search language")

        try await desktopForm.locator("input[name='field'][value='title']").check()
        try await expect(desktopInput).toHaveAttribute("placeholder", "Search title")
        try await expect(mobileForm.locator("input[name='field'][value='title']")).toBeChecked()
        try await expect(mobileInput).toHaveAttribute("placeholder", "Search title")

        // Wait for any initial empty-search radio reload to settle before gating fetch.
        let initialSettled = try await page.evaluate(
          """
          (async () => {
            const deadline = performance.now() + 5000;
            while (performance.now() < deadline) {
              const form = document.querySelector('.container-view [data-records-search="true"]');
              const settled = Number(form?.getAttribute('data-records-settled') || '0');
              const pending = Number(form?.getAttribute('data-records-pending') || '0');
              if (settled >= 1 && pending === 0) return 'ok:' + settled;
              await new Promise((r) => setTimeout(r, 20));
            }
            const form = document.querySelector('.container-view [data-records-search="true"]');
            return 'timeout:settled=' + (form?.getAttribute('data-records-settled') || 'null')
              + ',pending=' + (form?.getAttribute('data-records-pending') || 'null');
          })()
          """, as: String.self)
        #expect(
          initialSettled.hasPrefix("ok:"),
          Comment(rawValue: "Initial radio reload never settled before gating fetch: \(initialSettled)"))

        // Gate Query A (older desktop search) so Query B (newer mobile search) completes first.
        let gateInstalled = try await page.evaluate(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            const queryA = \(Self.quoted(wordA.title));
            const queryB = \(Self.quoted(wordB.title));
            let releaseA = null;
            window.__wave17 = {
              queryAStarted: false,
              queryAReleased: false,
              queryBCompleted: false,
              fetchedParams: [],
              releaseA() {
                if (releaseA) {
                  window.__wave17.queryAReleased = true;
                  releaseA();
                }
              },
            };
            window.fetch = function(input, init) {
              const urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
              const parsed = new URL(urlStr, location.href);
              if (parsed.searchParams.get('fragment') === 'results') {
                const title = parsed.searchParams.get('title') || '';
                const field = parsed.searchParams.get('field') || '';
                window.__wave17.fetchedParams.push({ title, field });
                if (title === queryA) {
                  window.__wave17.queryAStarted = true;
                  const realPromise = realFetch(input, init);
                  return new Promise((resolve, reject) => {
                    releaseA = () => realPromise.then(resolve, reject);
                  });
                }
                if (title === queryB) {
                  return realFetch(input, init).then((response) => {
                    window.__wave17.queryBCompleted = true;
                    return response;
                  });
                }
              }
              return realFetch(input, init);
            };
            return true;
          })()
          """, as: Bool.self)
        #expect(gateInstalled)

        // Step 1: Type Query A on desktop; mobile input syncs immediately.
        try await desktopInput.fill(wordA.title)
        try await expect(mobileInput).toHaveValue(wordA.title)

        // Wait until desktop's 250ms debounce fires and Query A is actively in-flight.
        let startedA = try await page.evaluate(
          """
          (async () => {
            for (let i = 0; i < 60; i++) {
              if (window.__wave17.queryAStarted) return true;
              await new Promise((r) => setTimeout(r, 50));
            }
            return window.__wave17.queryAStarted;
          })()
          """, as: Bool.self)
        #expect(startedA, "desktop Query A should be in-flight before switching to mobile")

        // Step 2: Resize to phone, open slide menu, verify synced value, and search Query B.
        try await page.setViewport(width: 390, height: 844)
        try await page.locator(".sidebar-menu-btn").click()
        try await expect(page.locator(".navbar-slide-wrapper")).toHaveAttribute("data-state", "open")
        try await expect(mobileInput).toBeVisible()
        try await expect(mobileInput).toHaveValue(wordA.title)

        try await mobileInput.fill(wordB.title)
        // Mobile typing immediately syncs the desktop sidebar input.
        try await expect(desktopInput).toHaveValue(wordB.title)

        // Wait for mobile Query B to settle and swap results in.
        try await Self.expectAddress(page, "/lexico-records", ["title": wordB.title, "field": "title"])
        try await expect(page.locator(".records-count-view")).toHaveText("1 lexico-record")
        let rows = page.locator(".records-results-view tbody a[href^='/lexico-records/']")
        try await expect(rows).toHaveCount(1)
        try await expect(rows.first).toHaveText(wordB.title)
        try await expect(page.locator(".records-results-status")).toHaveText("1 lexico-record")

        // Step 3: Release the delayed older desktop Query A and await its discard callback.
        let settledBefore = try await page.evaluate(
          "Number(document.querySelector('.container-view [data-records-search=\"true\"]')?.getAttribute('data-records-settled') || '0')",
          as: Int.self)
        #expect(settledBefore >= 1, "Query B should have already settled before releasing stale Query A")
        let releasedA = try await page.evaluate(
          "(() => { window.__wave17.releaseA(); return Boolean(window.__wave17.queryAReleased); })()",
          as: Bool.self)
        #expect(releasedA, "Expected Query A gate release handle to be armed")
        let staleSettled = try await page.evaluate(
          """
          (async () => {
            const deadline = performance.now() + 5000;
            while (performance.now() < deadline) {
              const form = document.querySelector('.container-view [data-records-search="true"]');
              const current = Number(form?.getAttribute('data-records-settled') || '0');
              const pending = Number(form?.getAttribute('data-records-pending') || '0');
              if (current >= \(settledBefore + 1) && pending === 0) return 'ok:' + current;
              await new Promise((r) => setTimeout(r, 20));
            }
            const form = document.querySelector('.container-view [data-records-search="true"]');
            return 'timeout:settled=' + (form?.getAttribute('data-records-settled') || 'null')
              + ',pending=' + (form?.getAttribute('data-records-pending') || 'null');
          })()
          """, as: String.self)
        #expect(
          staleSettled.hasPrefix("ok:"),
          Comment(rawValue: "Stale Query A response never completed consumer/discard callback: \(staleSettled)"))

        try await Self.expectAddress(page, "/lexico-records", ["title": wordB.title, "field": "title"])
        try await expect(page.locator(".records-count-view")).toHaveText("1 lexico-record")
        try await expect(rows).toHaveCount(1)
        try await expect(rows.first).toHaveText(wordB.title)
        try await expect(page.locator(".records-results-status")).toHaveText("1 lexico-record")
        try await expect(desktopInput).toHaveValue(wordB.title)
        try await expect(mobileInput).toHaveValue(wordB.title)
        let carriedTitle = page.locator(".records-view .filter-bar-view input[type='hidden'][name='title']")
        try await expect(carriedTitle).toHaveCount(1)
        try await expect(carriedTitle.first).toHaveAttribute("value", wordB.title)

        // Step 4: Mobile radio change cancels desktop's pending 250ms debounce timer
        // and syncs the checked radio + placeholder back to desktop.
        let cancelledResult = try await page.evaluate(
          """
          (async () => {
            window.__wave17.fetchedParams.length = 0;
            const desktopInput = document.querySelector('.container-view [data-records-search="true"] .search-bar-input');
            const mobileRadio = document.querySelector('#navbar-slide-sidebar-slot [data-records-search="true"] input[name="field"][value="voice_names"]');
            desktopInput.value = 'wave17-cancelled-debounce';
            desktopInput.dispatchEvent(new Event('input', { bubbles: true }));
            // Immediately change field on the mobile form before 250ms expires.
            mobileRadio.checked = true;
            mobileRadio.dispatchEvent(new Event('change', { bubbles: true }));
            await new Promise((r) => setTimeout(r, 400));
            const settleDeadline = performance.now() + 5000;
            while (performance.now() < settleDeadline) {
              const form = document.querySelector('.container-view [data-records-search="true"]');
              if (Number(form?.getAttribute('data-records-pending') || '0') === 0) break;
              await new Promise((r) => setTimeout(r, 20));
            }
            return {
              sent: window.__wave17.fetchedParams.slice(),
              desktopPlaceholder: desktopInput.getAttribute('placeholder'),
              desktopVoiceChecked: document.querySelector('.container-view [data-records-search="true"] input[name="field"][value="voice_names"]').checked,
              mobileValue: document.querySelector('#navbar-slide-sidebar-slot [data-records-search="true"] .search-bar-input').value,
            };
          })()
          """)
        #expect(cancelledResult["desktopPlaceholder"].string == "Search voice names")
        #expect(cancelledResult["desktopVoiceChecked"].bool == true)
        #expect(cancelledResult["mobileValue"].string == "wave17-cancelled-debounce")
        let sentFields = (cancelledResult["sent"].array ?? []).compactMap { entry -> String? in
          guard entry["title"].string == "wave17-cancelled-debounce" else { return nil }
          return entry["field"].string
        }
        #expect(!sentFields.contains("title"), "mobile schedule should cancel desktop's pending title debounce timer")
        #expect(sentFields.contains("voice_names"), "mobile radio change should run with voice_names")

        try await page.expectNoErrors()
      }
    }
  }

  // MARK: - Persistent visually-hidden live status region

  struct StatusGeometry: Decodable {
    let inRecordsView: Bool
    let insideResultsView: Bool
    let position: String
    let width: String
    let height: String
    let overflow: String
    let initialText: String
  }

  struct StatusIdentityCheck: Decodable {
    let sameStatusNode: Bool
    let swappedResultsNode: Bool
    let focusInSearchInput: Bool
    let statusText: String
    let mutationCount: Int
  }

  @Test
  func persistentStatusRegionAnnouncesResultsOnLexicoAndBiblioRecords() async throws {
    try gnorium.requireEngine(.chrome)
    try await Self.withScratchFixtures { work, word, _ in
      try await withPage(.chrome, gnorium, viewport: .init(width: 1280, height: 900)) { page in
        let cases: [(path: String, matchTitle: String, oneCount: String, zeroCount: String, emptyText: String)] = [
          ("/lexico-records", word.title, "1 lexico-record", "0 lexico-records", "No lexico-records match these filters."),
          ("/biblio-records", work.title, "1 biblio-record", "0 biblio-records", "No biblio-records match these filters."),
        ]

        for entry in cases {
          try await page.openHydrated(entry.path)
          try await Self.waitForSecondaryHydration(page)

          let status = page.locator(".records-results-status")
          try await expect(status).toHaveCount(1)
          try await expect(status).toHaveAttribute("role", "status")
          try await expect(status).toHaveAttribute("aria-live", "polite")
          try await expect(status).toHaveAttribute("aria-atomic", "true")

          let geometry = try await page.evaluate(
            """
            (() => {
              const section = document.querySelector('section.records-content');
              const results = document.querySelector('.records-results-view');
              const status = document.querySelector('.records-results-status');
              const style = getComputedStyle(status);
              window.__wave17StatusNode = status;
              window.__wave17InitialResultsNode = results;
              window.__wave17StatusMutations = 0;
              new MutationObserver(() => { window.__wave17StatusMutations += 1; })
                .observe(status, { childList: true, characterData: true, subtree: true });
              return {
                inRecordsView: Boolean(section && section.contains(status)),
                insideResultsView: Boolean(results && results.contains(status)),
                position: style.position,
                width: style.width,
                height: style.height,
                overflow: style.overflow,
                initialText: status.textContent.trim(),
              };
            })()
            """, as: StatusGeometry.self)
          #expect(geometry.inRecordsView)
          #expect(!geometry.insideResultsView)
          #expect(geometry.position == "absolute")
          #expect(geometry.width == "1px")
          #expect(geometry.height == "1px")
          #expect(geometry.overflow == "hidden")
          #expect(geometry.initialText.isEmpty)

          let input = page.locator(".container-view [data-records-search='true'] .search-bar-input")
          try await input.click()

          // 0-result query announces both count and empty-state message while keeping focus.
          let zeroQueryA = "zzqxj-wave17-empty-a"
          try await input.fill(zeroQueryA)
          try await Self.expectAddress(page, entry.path, ["title": zeroQueryA, "field": "title"])
          try await expect(page.locator(".records-count-view")).toHaveText(entry.zeroCount)

          let expectedZeroAnnouncement = "\(entry.zeroCount). \(entry.emptyText)"
          try await expect(status).toHaveText(expectedZeroAnnouncement)

          let afterZeroA = try await Self.readStatusIdentity(page)
          #expect(afterZeroA.sameStatusNode, "\(entry.path): status node must persist across swaps")
          #expect(afterZeroA.swappedResultsNode, "\(entry.path): results subtree should be replaced")
          #expect(afterZeroA.focusInSearchInput, "\(entry.path): focus should remain in search input")
          #expect(afterZeroA.statusText == expectedZeroAnnouncement)
          let mutationsAfterZeroA = afterZeroA.mutationCount
          #expect(mutationsAfterZeroA >= 1)

          // A second 0-result query still triggers a live-region text mutation.
          let zeroQueryB = "zzqxk-wave17-empty-b"
          try await input.fill(zeroQueryB)
          try await Self.expectAddress(page, entry.path, ["title": zeroQueryB, "field": "title"])
          try await expect(status).toHaveText(expectedZeroAnnouncement)
          let afterZeroB = try await Self.readStatusIdentity(page)
          #expect(afterZeroB.sameStatusNode)
          #expect(afterZeroB.mutationCount > mutationsAfterZeroA, "\(entry.path): repeated 0-result query should mutate status region")

          // Matching 1-result query announces count alone (no empty message).
          try await input.fill(entry.matchTitle)
          try await Self.expectAddress(page, entry.path, ["title": entry.matchTitle, "field": "title"])
          try await expect(page.locator(".records-count-view")).toHaveText(entry.oneCount)
          try await expect(status).toHaveText(entry.oneCount)
          let afterMatch = try await Self.readStatusIdentity(page)
          #expect(afterMatch.sameStatusNode)
          #expect(afterMatch.focusInSearchInput)

          // Clearing restores full list and announces full count on the same status node.
          try await input.fill("")
          try await expect(page).toHaveURL(entry.path)
          let fullCount = try await page.locator(".records-count-view").textContent()
            .trimmingCharacters(in: .whitespacesAndNewlines)
          #expect(!fullCount.isEmpty)
          try await expect(status).toHaveText(fullCount)
          let afterClear = try await Self.readStatusIdentity(page)
          #expect(afterClear.sameStatusNode)

          try await page.expectNoHorizontalOverflow()
          try await page.expectNoErrors()
        }
      }
    }
  }

  // MARK: - Repeated resize, logo sprite, and records search bridge disposal

  struct BridgeSummary: Decodable {
    let removedCount: Int
    let forgottenCount: Int
    let unforgottenCount: Int
    let unforgottenSample: [Int]
  }

  struct GridCheck: Decodable {
    let columns: Int
    let rows: Int
    let count: Int
    let unique: Int
  }

  @Test
  func repeatedResizeAndRecordsSearchDisposeDetachedBridgeHandles() async throws {
    try gnorium.requireEngine(.chrome)
    try await withPage(.chrome, gnorium, viewport: .init(width: 1600, height: 1000)) { page in
      try await page.addInitScript(Self.bridgeSpyInitScript)

      // Part 1: Home page UnicodeGridView repeated shrink/grow cycles + LogoView sprite disposal.
      try await page.openHydrated("/")
      try await Self.waitForTwoFrames(page)

      // Reset before resize cycles to verify every removed grid span is immediately forgotten.
      _ = try await page.evaluate("(() => { window.__wave17Bridge.reset(); return true; })()")

      for (width, height) in [(390, 844), (1600, 1000), (390, 844), (1600, 1000), (390, 844)] {
        try await page.setViewport(width: width, height: height)
        try await Self.waitForTwoFrames(page)
      }

      let gridCheck = try await page.evaluate(
        """
        (() => {
          const grid = document.querySelector('.unicode-grid-view');
          const parent = grid.parentElement;
          const values = Array.from(grid.children, (cell) => cell.textContent);
          return {
            columns: Math.floor(parent.clientWidth / 32),
            rows: Math.floor(parent.clientHeight / 32),
            count: grid.children.length,
            unique: new Set(values).size,
          };
        })()
        """, as: GridCheck.self)
      #expect(gridCheck.count == gridCheck.columns * gridCheck.rows)
      #expect(gridCheck.unique == gridCheck.count)

      let gridDisposal = try await page.evaluate("window.__wave17Bridge.summary()", as: BridgeSummary.self)
      #expect(gridDisposal.removedCount > 0, "shrinking the Unicode grid must remove excess spans")
      #expect(
        gridDisposal.unforgottenCount == 0,
        "every removed Unicode grid span must call forgetIfDetached (leaked: \(gridDisposal.unforgottenSample))")

      // Exercise LogoView sprite disposal on first interactive drag.
      let hasSprite = try await page.locator(".home-brand .logo-view [data-logo-sprite='true']").count() > 0
      if hasSprite {
        _ = try await page.evaluate("(() => { window.__wave17Bridge.reset(); return true; })()")
        _ = try await page.evaluate(
          """
          (async () => {
            const svg = document.querySelector('.home-brand .logo-view');
            const rect = svg.getBoundingClientRect();
            const cx = rect.left + rect.width / 2;
            const cy = rect.top + rect.height / 2;
            svg.dispatchEvent(new MouseEvent('mousedown', { button: 0, clientX: cx, clientY: cy, bubbles: true }));
            document.dispatchEvent(new MouseEvent('mousemove', { clientX: cx + 48, clientY: cy + 20, bubbles: true }));
            await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
            document.dispatchEvent(new MouseEvent('mouseup', { clientX: cx + 48, clientY: cy + 20, bubbles: true }));
            return true;
          })()
          """)
        try await expect(page.locator(".home-brand .logo-view [data-logo-sprite='true']")).toHaveCount(0)
        let logoDisposal = try await page.evaluate("window.__wave17Bridge.summary()", as: BridgeSummary.self)
        #expect(logoDisposal.removedCount >= 1, "promoting LogoView scene should remove the static sprite")
        #expect(
          logoDisposal.unforgottenCount == 0,
          "removed LogoView sprite must call forgetIfDetached (leaked: \(logoDisposal.unforgottenSample))")
      }
      try await page.expectNoErrors()

      // Part 2: /lexico-records successive live searches disposing results subtrees & hidden filter inputs.
      try await page.setViewport(width: 1280, height: 900)
      try await page.openHydrated("/lexico-records")
      try await Self.waitForSecondaryHydration(page)

      _ = try await page.evaluate("(() => { window.__wave17Bridge.reset(); return true; })()")

      let input = page.locator(".container-view [data-records-search='true'] .search-bar-input")
      for query in ["zzqxj-dispose-1", "zzqxj-dispose-2", "zzqxj-dispose-3"] {
        try await input.fill(query)
        try await Self.expectAddress(page, "/lexico-records", ["title": query, "field": "title"])
        let hiddenTitle = page.locator(".records-view .filter-bar-view input[type='hidden'][name='title']")
        let hiddenField = page.locator(".records-view .filter-bar-view input[type='hidden'][name='field']")
        try await expect(hiddenTitle).toHaveCount(1)
        try await expect(hiddenField).toHaveCount(1)
        try await expect(hiddenTitle.first).toHaveAttribute("value", query)
      }

      try await input.fill("")
      try await expect(page).toHaveURL("/lexico-records")
      try await expect(page.locator(".records-view .filter-bar-view input[type='hidden'][name='title']")).toHaveCount(0)
      try await expect(page.locator(".records-view .filter-bar-view input[type='hidden'][name='field']")).toHaveCount(0)

      let searchDisposal = try await page.evaluate("window.__wave17Bridge.summary()", as: BridgeSummary.self)
      // 4 swaps (4 .records-results-view removals) + 3 replacements of 2 hidden inputs (6 input removals) = 10+.
      #expect(searchDisposal.removedCount >= 10, "expected >= 10 removeChild calls across 4 searches, got \(searchDisposal.removedCount)")
      #expect(
        searchDisposal.unforgottenCount == 0,
        "every removed results subtree and hidden filter input must call forgetIfDetached (leaked: \(searchDisposal.unforgottenSample))")

      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }

  // MARK: - Helpers

  private static let bridgeSpyInitScript = """
    (() => {
      const wrapImports = (imports) => {
        const env = imports && imports.env;
        if (!env || env.__wave17Wrapped) return imports;
        env.__wave17Wrapped = true;
        const removed = [];
        const forgotten = new Set();
        window.__wave17Bridge = {
          reset() {
            removed.length = 0;
            forgotten.clear();
          },
          summary() {
            const unforgotten = removed.filter((id) => !forgotten.has(id));
            return {
              removedCount: removed.length,
              forgottenCount: forgotten.size,
              unforgottenCount: unforgotten.length,
              unforgottenSample: unforgotten.slice(0, 10),
            };
          },
        };
        if (typeof env.element_removeChild === 'function') {
          const origRemove = env.element_removeChild;
          env.element_removeChild = function(parentId, childId) {
            removed.push(childId);
            return origRemove.apply(this, arguments);
          };
        }
        if (typeof env.node_forgetIfDetached === 'function') {
          const origForget = env.node_forgetIfDetached;
          env.node_forgetIfDetached = function(nodeId) {
            forgotten.add(nodeId);
            return origForget.apply(this, arguments);
          };
        }
        return imports;
      };
      if (typeof WebAssembly.instantiateStreaming === 'function') {
        const origStreaming = WebAssembly.instantiateStreaming;
        WebAssembly.instantiateStreaming = function(source, imports) {
          return origStreaming.call(this, source, wrapImports(imports));
        };
      }
      const origInstantiate = WebAssembly.instantiate;
      WebAssembly.instantiate = function(source, imports) {
        return origInstantiate.call(this, source, wrapImports(imports));
      };
    })();
    """

  private static func waitForSecondaryHydration(
    _ page: Page,
    fileID: String = #fileID, filePath: String = #filePath, line: Int = #line
  ) async throws {
    let expectedCount = try await page.locator("[data-records-search='true']").count()
    #expect(
      expectedCount > 0,
      "Expected at least one [data-records-search='true'] form before waiting for hydration")
    try await expect(
      page.locator("[data-records-search='true'][data-records-hydrated='true']"),
      timeout: .seconds(10),
      fileID: fileID, filePath: filePath, line: line
    ).toHaveCount(expectedCount)
  }

  private static func waitForTwoFrames(_ page: Page) async throws {
    _ = try await page.evaluate(
      "new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(r, 40))))")
  }

  private static func readStatusIdentity(_ page: Page) async throws -> StatusIdentityCheck {
    try await page.evaluate(
      """
      (() => {
        const status = document.querySelector('.records-results-status');
        const results = document.querySelector('.records-results-view');
        const active = document.activeElement;
        return {
          sameStatusNode: status === window.__wave17StatusNode,
          swappedResultsNode: results !== window.__wave17InitialResultsNode,
          focusInSearchInput: Boolean(active && active.classList && active.classList.contains('search-bar-input')),
          statusText: status ? status.textContent.trim() : '',
          mutationCount: window.__wave17StatusMutations || 0,
        };
      })()
      """, as: StatusIdentityCheck.self)
  }

  private static func expectAddress(_ page: Page, _ path: String, _ query: [String: String]) async throws {
    try await expect(page).toHaveURL("\(path)?\(query)") { url in
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
      var found: [String: String] = [:]
      for item in parts?.queryItems ?? [] { found[item.name] = item.value ?? "" }
      return parts?.percentEncodedPath.removingPercentEncoding == path && found == query
    }
  }

  private static func quoted(_ text: String) -> String {
    String(data: (try? JSONEncoder().encode(text)) ?? Data(), encoding: .utf8) ?? "\"\""
  }

  private static func withScratchFixtures(
    _ body: (ScratchWork, ScratchWord, ScratchWord) async throws -> Void
  ) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work: ScratchWork
    let wordA: ScratchWord
    let wordB: ScratchWord
    do {
      work = try ScratchWork(owner: admin)
      do {
        wordA = try ScratchWord(owner: admin)
        do {
          wordB = try ScratchWord(owner: admin)
        } catch {
          wordA.remove()
          throw error
        }
      } catch {
        work.remove()
        throw error
      }
    } catch {
      try await admin.remove(after: error)
    }
    do {
      try await body(work, wordA, wordB)
    } catch {
      wordB.remove()
      wordA.remove()
      work.remove()
      try await admin.remove(after: error)
    }
    wordB.remove()
    wordA.remove()
    work.remove()
    try await admin.remove()
  }
}
