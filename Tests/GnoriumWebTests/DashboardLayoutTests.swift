import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Dashboard summary and numbered worker layout", .serialized)
struct DashboardLayoutTests {
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func visitorChartsUseTheFigureCardFrame(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/")
      let region = page.locator(".watchtower-visitors-view")
      try await expect(region.locator(".watchtower-visitors-cards .mission-control-dashboard-figure-card-tile")).toHaveCount(4)
      try await expect(region.locator(".watchtower-visitors-trends > .mission-control-dashboard-figure-card-view")).toHaveCount(2)
      #expect(try await page.evaluate("""
        (() => {
          const figure = document.querySelector('.watchtower-visitors-cards .mission-control-dashboard-figure-card-tile');
          const reference = getComputedStyle(figure);
          const properties = ['borderTopWidth', 'borderRightWidth', 'borderBottomWidth', 'borderLeftWidth',
            'borderTopStyle', 'borderTopColor', 'borderRadius', 'paddingTop', 'paddingRight', 'paddingBottom', 'paddingLeft'];
          const cards = [...document.querySelectorAll('.watchtower-visitors-trends .mission-control-dashboard-figure-card-tile')];
          return cards.length === 2 && cards.every((card, index) => {
            const style = getComputedStyle(card), box = card.getBoundingClientRect();
            const header = card.querySelector('.watchtower-visitors-trend-header');
            const bars = card.querySelector('.watchtower-visitors-weeks');
            const axis = card.querySelector('.watchtower-visitors-trend-axis');
            return properties.every(p => style[p] === reference[p]) && parseFloat(style.borderTopWidth) > 0
              && header.children.length === 2 && header.textContent.includes('per week, last 52 weeks')
              && header.lastElementChild.textContent.startsWith('Peak: ')
              && bars.children.length === 52 && axis.children.length === 2
              && [header, bars, axis].every(e => { const r = e.getBoundingClientRect();
                return r.left >= box.left + parseFloat(style.paddingLeft) && r.right <= box.right - parseFloat(style.paddingRight)
                  && r.top >= box.top + parseFloat(style.paddingTop) && r.bottom <= box.bottom - parseFloat(style.paddingBottom); })
              && (index === 0 || box.top > cards[index - 1].getBoundingClientRect().bottom);
          });
        })()
        """, as: Bool.self), "Both charts share the numeric figure card frame and contain their header, bars and date axis")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }

  /// Parses a localized non-negative integer such as `"0"`, `"42"`, or `"1,234"`,
  /// stripping thousands grouping separators rather than stopping at the first comma.
  static func parseLocalizedCount(_ raw: String) -> Int? {
    let separators: Set<Character> = [",", "\u{00A0}", "\u{202F}", "_"]
    let chars = Array(raw)
    var index = 0
    while index < chars.count {
      guard chars[index].isASCII && chars[index].isNumber else {
        index += 1
        continue
      }
      var digits = ""
      var cursor = index
      while cursor < chars.count {
        let ch = chars[cursor]
        if ch.isASCII && ch.isNumber {
          digits.append(ch)
          cursor += 1
        } else if separators.contains(ch), cursor + 1 < chars.count,
          chars[cursor + 1].isASCII && chars[cursor + 1].isNumber
        {
          cursor += 1
        } else {
          break
        }
      }
      if let value = Int(digits) {
        return value
      }
      index = cursor
    }
    return nil
  }

  /// Parses the authoritative total from `PaginationFooterView.showingResultsInfo`
  /// (e.g. `"Showing results 1–25 of 1,234"` -> `1234`, `"Showing results 0–0 of 0"` -> `0`).
  static func parsePaginationTotal(_ info: String) -> Int? {
    guard let ofRange = info.range(of: " of ", options: [.caseInsensitive, .backwards]) else {
      return nil
    }
    return parseLocalizedCount(String(info[ofRange.upperBound...]))
  }

  /// The Prompts table lists Arbitration first, then Explication and
  /// Translation (user, 2026-10-10); New locutions (1w) links to the
  /// Locutions list under its own Fashioned on filter and is its length.
  @Test(arguments: [BrowserEngine.chrome])
  func promptsListArbitrationFirstAndNewLocutionsIsItsListsLength(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        for tab in ["bibliographic", "lexicographic"] {
          try await page.openHydrated("/mission-control/\(tab)")
          let processes = try await page.evaluate(
            """
            (() => {
              const table = [...document.querySelectorAll('.mission-control-dashboard-section')]
                .find(s => s.querySelector('h2')?.textContent.trim() === 'Prompts');
              return [...table.querySelectorAll('tbody tr')].map(r => r.querySelector('td').textContent.trim()).join(' ');
            })()
            """, as: String.self)
          #expect(processes == "Arbitration Calibration Explication Translation", "\(tab): \(processes)")
        }
        struct LocutionsPageSummary: Decodable {
          let paginationInfo: String?
          let totalPages: Int?
          let nextHref: String?
          let rowIDs: [String]
        }
        // The figure's link is the list it counts, whatever the Statuses
        // shown (`LocutionsResponse.url`): read from the figure, never typed.
        var link = ""
        func figure() async throws -> Int {
          try await page.openHydrated("/mission-control/lexicographic")
          let figure = page.locator("a[href^='/mission-control/locutions/lexicographic?'][href*='fashionedOn=-7d..']").first
          try await expect(figure).toBeAttached()
          let href = try await figure.getAttribute("href")
          link = try #require(href, "New locutions (1w) figure link is missing href")
          let value = figure.locator(".mission-control-dashboard-figure-card-value").first
          try await expect(value).toBeAttached()
          let shown = try await value.innerText()
          return try #require(
            Self.parseLocalizedCount(shown),
            "Could not parse localized dashboard figure count from '\(shown)'")
        }
        func readLocutionsPage() async throws -> LocutionsPageSummary {
          try await page.evaluate(
            """
            (() => {
              const info = document.querySelector('.locutions-body .pagination-info')?.textContent?.trim() ?? null;
              const pager = document.querySelector('.locutions-body .table-pagination-top .pagination-view');
              const totalPages = pager ? Number.parseInt(pager.getAttribute('data-count') || '', 10) : NaN;
              const nextHref = document.querySelector('.locutions-body .table-pagination-top .pagination-next-container a[href]')?.getAttribute('href') ?? null;
              const rowIDs = [...document.querySelectorAll('.locutions-body .table-tbody tr:not(.table-empty-row)')]
                .map((row, idx) => row.getAttribute('data-row-id') || `row-${idx}`);
              return {
                paginationInfo: info,
                totalPages: Number.isFinite(totalPages) ? totalPages : null,
                nextHref,
                rowIDs,
              };
            })()
            """,
            as: LocutionsPageSummary.self)
        }
        // Other suites post locutions meanwhile: the list is compared with
        // the figure read just before and just after it, when the two agree.
        var compared = false
        for _ in 0..<5 where !compared {
          let before = try await figure()
          try await page.openHydrated(link)
          try await expect(page.locator(".locutions-view").first).toBeAttached()
          let firstPage = try await readLocutionsPage()
          let infoText = try #require(
            firstPage.paginationInfo,
            "Locutions list is missing .pagination-info; cannot compare against figure \(before)")
          let reportedTotal = try #require(
            Self.parsePaginationTotal(infoText),
            "Could not parse authoritative total from locutions pagination info '\(infoText)'")
          let totalPages = max(1, firstPage.totalPages ?? 1)

          var verifiedRowCount: Int?
          if totalPages == 1 {
            verifiedRowCount = firstPage.rowIDs.count
          } else if totalPages <= 20 {
            var seenIDs = Set(firstPage.rowIDs)
            var nextURL = firstPage.nextHref
            var visitedPages = 1
            while visitedPages < totalPages {
              let href = try #require(
                nextURL,
                "Paginated locutions list reported \(totalPages) pages but page \(visitedPages) had no next-page link")
              try await page.openHydrated(href)
              try await expect(page.locator(".locutions-view").first).toBeAttached()
              let nextPage = try await readLocutionsPage()
              seenIDs.formUnion(nextPage.rowIDs)
              nextURL = nextPage.nextHref
              visitedPages += 1
            }
            verifiedRowCount = seenIDs.count
          }

          let after = try await figure()
          guard after == before else { continue }
          #expect(
            before == reportedTotal,
            "Dashboard New locutions (1w) figure (\(before)) disagrees with Locutions list total (\(reportedTotal))")
          if let verifiedRowCount {
            #expect(
              verifiedRowCount == reportedTotal,
              "Collected locution row IDs (\(verifiedRowCount)) disagree with pagination total (\(reportedTotal))")
            #expect(
              before == verifiedRowCount,
              "Dashboard New locutions (1w) figure (\(before)) disagrees with collected locution rows (\(verifiedRowCount))")
          } else {
            #expect(
              !firstPage.rowIDs.isEmpty,
              "Paginated locutions list (\(reportedTotal) total across \(totalPages) pages) rendered zero rows on page 1")
          }
          compared = true
        }
        #expect(compared, "The locutions settled long enough to compare")
      }
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func dashboardAndWorkerKeepGeometryAndExactAmounts(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    guard let dashboard = ProcessInfo.processInfo.environment["GNORIUM_DASHBOARD_FIXTURE_PATH"],
      let worker = ProcessInfo.processInfo.environment["GNORIUM_WORKER_VISUAL_FIXTURE_PATH"] else {
      try Test.cancel("Export styled DashboardLayoutFixtureTests fixtures first.")
    }
    let directory = WebTestServer.publicDirectory
    let name = "dashboard-layout-\(UUID().uuidString).html", workerName = "worker-layout-\(UUID().uuidString).html"
    let file = directory.appendingPathComponent(name), workerFile = directory.appendingPathComponent(workerName)
    try Data(contentsOf: URL(fileURLWithPath: dashboard)).write(to: file)
    try Data(contentsOf: URL(fileURLWithPath: worker)).write(to: workerFile)
    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: workerFile) }
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/\(name)")
      #expect(try await page.evaluate("""
        (()=>{ const grid=document.querySelector('.mission-control-dashboard-needs-attention-view');
          const cards=[...grid.children].map(e=>e.getBoundingClientRect());
          const near=(a,b)=>Math.abs(a-b)<2;
          return cards.length===4 && getComputedStyle(grid).display==='grid'
            && near(cards[0].top,cards[1].top) && near(cards[2].top,cards[3].top)
            && cards[2].top>cards[0].bottom && cards[1].left>cards[0].right
            && near(cards[0].width,cards[1].width) && near(cards[0].left,cards[2].left);
        })()
        """, as: Bool.self), "Four Attention figures form two equal columns and two rows at both widths")
      try await expect(page.locator(".mission-control-dashboard-sections")).toContainText("Summary")
      try await expect(page.locator(".mission-control-dashboard-sections")).toContainText("Attention")
      try await expect(page.locator(".mission-control-dashboard-sections")).toContainText("Telemetry")
      try await expect(page.locator(".mission-control-dashboard-sections")).toContainText("Drumrolls")
      try await expect(page.locator(".mission-control-dashboard-sections")).toContainText("Locutions")
      try await expect(page.locator(".mission-control-deepseek-summary")).toContainText("Current balance")
      try await expect(page.locator(".mission-control-deepseek-summary")).toContainText("$1.24")
      try await expect(page.locator(".mission-control-deepseek-summary")).toContainText("Available")
      try await expect(page.locator(".mission-control-deepseek-summary")).toContainText("Yes")
      try await expect(page.locator(".mission-control-sponsorship-summary")).toContainText("$0.296214830001")
      #expect(try await page.evaluate("""
        (()=>{const boxes=['.mission-control-deepseek-summary','.mission-control-sponsorship-summary'].map(s=>document.querySelector(s));
          return boxes.every(e=>{const s=getComputedStyle(e);return parseFloat(s.borderTopWidth)>0 && parseFloat(s.paddingTop)>0 && parseFloat(s.borderRadius)>0;})
            && boxes[0].getBoundingClientRect().bottom<boxes[1].getBoundingClientRect().top;})()
        """, as: Bool.self), "DeepSeek and sponsorship are distinct ordered boxes")
      // A running nocturne's model reads as the Nocturnes page has it, in the row's
      // own sans, size and color (user, 2026-10-08): never mono.
      let model = try await page.evaluate("""
        (()=>{const m=document.querySelector('.mission-control-dashboard-live-telemetry-model');
          const n=m.previousElementSibling;const a=getComputedStyle(m),b=getComputedStyle(n);
          return [a.fontFamily===b.fontFamily && !a.fontFamily.includes('Mono'), a.fontSize===b.fontSize, a.color===b.color].join(' ');})()
        """, as: String.self)
      #expect(model == "true true true", "The telemetry model matches its neighbors: \(model)")
      // A claimed worker's running mark is blue, as every running mark is
      // (the roster's running sector), never the text color it would inherit.
      try await expect(page.locator(".mission-control-dashboard-live-telemetry-worker")).toContainText("1 claimed")
      let mark = try await page.evaluate("""
        (()=>{const s=document.querySelector('.mission-control-dashboard-live-telemetry-worker .rotating-spoked-ring-sector-view');
          if(!s) return 'no mark';
          const probe=document.createElement('span');probe.style.color='var(--color-blue)';document.body.appendChild(probe);
          const blue=getComputedStyle(probe).color;probe.remove();
          const text=getComputedStyle(s.parentElement).color;
          return getComputedStyle(s).color===blue && blue!==text ? 'blue' : getComputedStyle(s).color+' vs '+blue;})()
        """, as: String.self)
      #expect(mark == "blue", "The worker's running mark is the running blue: \(mark)")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
      try await page.openHydrated("/\(workerName)")
      try await expect(page.locator("h1")).toContainText("Worker 2")
      #expect(try await page.evaluate("document.querySelector('.mission-control-worker-history-heading').textContent.trim() === 'Task History' && !document.querySelector('.mission-control-worker-view').textContent.includes('Latest 100') && !document.querySelector('.mission-control-worker-view').textContent.includes('recorded since')", as: Bool.self))
      try await expect(page.locator(".mission-control-worker-data")).toContainText("Working")
      try await expect(page.locator(".mission-control-worker-data")).toContainText("3 waiting")
      try await expect(page.locator(".mission-control-worker-history-table")).toContainText("Process")
      try await expect(page.locator(".mission-control-worker-history-table")).toContainText("Explication")
      try await expect(page.locator(".mission-control-worker-history-table a[href=\"/mission-control/antiphons/bibliographic/recorded\"]")).toHaveAttribute("href", "/mission-control/antiphons/bibliographic/recorded")
      try await expect(page.locator(".mission-control-worker-data a")).toHaveAttribute("href", "/mission-control/workers")
      let workerFieldsFillWidth = try await page.evaluate("""
        (()=>{const p=document.querySelector('.mission-control-worker-data');if(!p) return false;const r=p.getBoundingClientRect();
          const datums=[...p.querySelectorAll('.datum-view')];
          return datums.length>0 && datums.every(e=>{const b=e.getBoundingClientRect();return b.width>0 && Math.abs(b.width-r.width)<2;});})()
        """, as: Bool.self)
      #expect(workerFieldsFillWidth, "Worker fields fill the available width")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
      try await page.locator(".mission-control-worker-data a").click()
      try await expect(page.locator("h1")).toContainText("Workers")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func newRecordPopulatedFieldsAreGreenAndEmptyFieldsStayNeutral(engine: BrowserEngine, layout: Layout) async throws {
    try gnorium.requireEngine(engine)
    guard let path = ProcessInfo.processInfo.environment["GNORIUM_NEW_RECORD_FIXTURE_PATH"] else {
      try Test.cancel("Export new record comparison fixture first.")
    }
    let directory = WebTestServer.publicDirectory
    let name = "new-record-layout-\(UUID().uuidString).html", ordinaryName = "ordinary-record-layout-\(UUID().uuidString).html"
    let file = directory.appendingPathComponent(name), ordinary = directory.appendingPathComponent(ordinaryName)
    // These isolated layout fixtures have no persisted source UUID or prompt figurant endpoint.
    try String(contentsOfFile: path, encoding: .utf8).replacingOccurrences(of: "data-source-url=", with: "data-fixture-source-url=").write(to: file, atomically: true, encoding: .utf8)
    try String(contentsOfFile: path + ".ordinary.html", encoding: .utf8).replacingOccurrences(of: "data-source-url=", with: "data-fixture-source-url=").write(to: ordinary, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: ordinary) }
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/\(name)")
      try await expect(page.locator("#fixture-sparse-year")).toHaveValue("1910")
      #expect(try await page.evaluate("document.querySelector('#fixture-sparse-month')===null && document.querySelector('#fixture-sparse-day')===null", as: Bool.self))
      try await expect(page.locator("[data-dropdown-id=fixture-filled-month] button")).toBeVisible()
      try await expect(page.locator("#fixture-filled-day")).toHaveValue("3")
      try await expect(page.locator("#apparatus-metadata")).toHaveAttribute("data-expanded", "true")
      try await expect(page.locator("#apparatus-metadata")).toContainText("Pronunciation")
      try await expect(page.locator("#apparatus-metadata")).toContainText("Voices")
      #expect(try await page.evaluate("""
        (()=>{const meta=document.querySelector('.record-metadata-change > .metadata-accordion-view > .accordion-view');
          const tree=document.querySelector('[data-tree-change=added] > .sentiment-view > .record-node-view > .accordion-view');
          const treeFrame=tree?.closest('.outliner-item[data-outliner-accordion=true]');
          const fields=[...document.querySelectorAll('#apparatus-metadata .diff-wrap-added')];
          const probe=document.createElement('span');probe.style.borderColor='var(--border-color-green)';document.body.append(probe);
          const greenBorder=getComputedStyle(probe).borderTopColor;probe.style.borderColor='var(--border-color-base)';const neutral=getComputedStyle(probe).borderTopColor;probe.remove();
          return meta && treeFrame && fields.length>=3 && getComputedStyle(meta).borderTopColor===neutral
            && getComputedStyle(treeFrame).borderTopColor===neutral && getComputedStyle(treeFrame).borderTopWidth==='1px'
            && fields.every(e=>{const ctl=e.querySelector('.text-input-input, .dropdown-trigger');return !!ctl && getComputedStyle(ctl).borderTopColor===greenBorder;})
            && (p=>!!p&&!p.querySelector('.diff-wrap-added, [data-metadata-added=true]'))(document.querySelector('#apparatus-metadata [data-item-list=pronunciation]'));
        })()
        """, as: Bool.self), "Aggregate metadata and added sentiment frames stay neutral; populated fields green, empty pronunciation neutral")
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
      try await page.openHydrated("/\(ordinaryName)")
      #expect(try await page.evaluate("document.querySelectorAll('[data-record-change=added],[data-tree-change=added],[data-metadata-added=true]').length===0", as: Bool.self))
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }

}
