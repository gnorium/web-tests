import Testing
import WebTests
import WebTestsTesting

/// Each week of the Watchtower's visitor charts says its dates and figure in
/// a real tooltip on its bar (user, 2026-10-20): shown on hover, on focus and
/// on a tap alike, never only in a native title. A week with no data has no
/// bar, no tooltip and no focus stop (user, 2026-10-21); a week with a real
/// zero keeps its zero-height bar and its "0 …" tooltip. Desktop and phone,
/// Chrome headless.
@Suite("Visitors chart tooltips", .serialized)
struct VisitorsChartTooltipTests {
  static let shown = ".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content"

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func aWeeksFigureShowsOnHoverFocusAndTap(engine: BrowserEngine, layout: Layout) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
      try await page.openHydrated("/")
      let chart = page.locator(".watchtower-visitors-trend[data-metric='visitors']")
      let weeks = chart.locator(".watchtower-visitors-week")
      try await expect(weeks).toHaveCount(52)
      let last = weeks.last.locator(".watchtower-visitors-week-target")
      if try await last.count() == 0 {
        // VisitorCounter coalesces writes on a 5s timer on a fresh test DB; wait for the first flush.
        try await Task.sleep(for: .seconds(6))
        try await page.openHydrated("/")
      }
      // No native title anywhere on the bars.
      try await expect(chart.locator("[title]")).toHaveCount(0)
      let label = try await last.getAttribute("aria-label") ?? ""
      #expect(
        label.contains(", so far): ") && (label.hasSuffix(" visitors") || label.hasSuffix(" visitor")),
        "\(label)")
      let bubble = page.locator(Self.shown)

      switch layout {
      case .desktop:
        try await last.hover()
        try await expect(bubble).toHaveText(label)
        try await page.mouse.move(x: 0, y: 0)
        try await expect(bubble).toHaveCount(0)
        // Focus, from the keyboard's side: the bar takes it and shows it.
        try await last.focus()
        try await expect(bubble).toHaveText(label)
        try await page.keyboard.press("Escape")
        try await expect(bubble).toHaveCount(0)
      case .phone:
        // A tap shows it and keeps it; a tap elsewhere closes it (tap the Visitors
        // heading directly above the chart, not the hero `<a href="/">` link).
        try await last.tap()
        try await expect(bubble).toHaveText(label)
        try await page.locator("h2").first.tap()
        try await expect(bubble).toHaveCount(0)
      }
      // The whole column is the target: as tall as the chart's bars.
      let boxDiag = try await page.evaluate("""
        (() => {
          const week = document.querySelector(".watchtower-visitors-trend[data-metric='visitors'] .watchtower-visitors-week:last-child");
          const target = week ? week.querySelector(".watchtower-visitors-week-target") : null;
          if (!target) return "NO_TARGET week=" + (week ? week.outerHTML : "NULL");
          const bar = target.querySelector('.watchtower-visitors-week-bar');
          if (!bar) return "NO_BAR target=" + target.outerHTML;
          const t = target.getBoundingClientRect(), b = bar.getBoundingClientRect();
          if (t.height >= b.height && t.height >= 64 && t.width > 0) return "OK";
          return "BAD_BOX t=" + JSON.stringify(t) + " b=" + JSON.stringify(b) + " html=" + week.outerHTML;
        })()
        """, as: String.self)
      #expect(boxDiag == "OK", "\(boxDiag)")
      // Every week of the three charts: known, a bar and its tooltip (a
      // zero's bar zero high, its label "0 …"); unknown, none of them.
      struct Weeks: Decodable {
        let unknownWithParts: [String]
        let knownWithoutParts: [String]
        let knownLabeledUnknown: [String]
        let zeroBarRaised: [String]
      }
      let weeksState = try await page.evaluate("""
        (() => {
          const out = { unknownWithParts: [], knownWithoutParts: [], knownLabeledUnknown: [], zeroBarRaised: [] }
          for (const week of document.querySelectorAll('.watchtower-visitors-week')) {
            const name = week.closest('.watchtower-visitors-trend').dataset.metric + ' ' + week.dataset.week
            const tooltip = week.querySelector('.tooltip-view, .watchtower-visitors-week-tooltip')
            const target = week.querySelector('.watchtower-visitors-week-target')
            const focusable = week.querySelector('[tabindex]')
            const rect = week.querySelector('.watchtower-visitors-week-bar rect')
            if (week.dataset.known !== 'true') {
              if (tooltip || target || focusable || rect) out.unknownWithParts.push(name)
              continue
            }
            if (!tooltip || !target || !rect || target.getAttribute('tabindex') !== '0') { out.knownWithoutParts.push(name); continue }
            const label = target.getAttribute('aria-label') || ''
            if (label.includes('): 0 ')) {
              if (rect.getBoundingClientRect().height > 0.5) out.zeroBarRaised.push(name)
            } else if (label.includes('): —')) {
              out.knownLabeledUnknown.push(name)
            }
          }
          return out
        })()
        """, as: Weeks.self)
      #expect(weeksState.unknownWithParts.isEmpty, "weeks with no data drawn as bars: \(weeksState.unknownWithParts)")
      #expect(weeksState.knownWithoutParts.isEmpty, "known weeks without a bar or tooltip: \(weeksState.knownWithoutParts)")
      #expect(weeksState.knownLabeledUnknown.isEmpty, "known weeks labeled unknown: \(weeksState.knownLabeledUnknown)")
      #expect(weeksState.zeroBarRaised.isEmpty, "zero weeks with a raised bar: \(weeksState.zeroBarRaised)")
      // Fast hover across consecutive known bars never stacks multiple visible bubbles,
      // and a shorter bar anchors its bubble directly above that bar's top rather than the column's top.
      if layout == .desktop {
        let knownTargets = chart.locator(".watchtower-visitors-week[data-known='true'] .watchtower-visitors-week-target")
        let count = try await knownTargets.count()
        if count >= 4 {
          for i in (count - 4)..<count {
            try await knownTargets.nth(i).hover()
          }
          try await expect(bubble).toHaveCount(1)
        }
        // Verify bar-top anchoring: bubble bottom sits directly above the hovered bar's top edge.
        let lastTarget = weeks.last.locator(".watchtower-visitors-week-target")
        try await lastTarget.hover()
        try await expect(bubble).toHaveCount(1)
        let alignedToBar = try await page.evaluate("""
          (() => {
            const week = document.querySelector(".watchtower-visitors-trend[data-metric='visitors'] .watchtower-visitors-week:last-child");
            const tooltip = week.querySelector('.watchtower-visitors-week-tooltip');
            const svg = week.querySelector('.watchtower-visitors-week-bar').getBoundingClientRect();
            const pct = parseFloat(tooltip.dataset.anchorTopPct || '0');
            const barTop = svg.top + svg.height * (pct / 100);
            const bubble = document.querySelector(".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content").getBoundingClientRect();
            const gap = barTop - bubble.bottom;
            return gap >= 4 && gap <= 14;
          })()
          """, as: Bool.self)
        #expect(alignedToBar, "tooltip bubble should anchor directly above the bar's top edge")
        // Hovering left from the rightmost bar onto an adjacent bar beneath the tooltip bubble
        // must immediately switch the tooltip (no invisible hover dead zone below the black bubble).
        if count >= 2 {
          let prevTarget = knownTargets.nth(count - 2)
          let prevLabel = try await prevTarget.getAttribute("aria-label") ?? ""
          let prevPoint = try await page.evaluate("""
            (() => {
              const targets = document.querySelectorAll(".watchtower-visitors-trend[data-metric='visitors'] .watchtower-visitors-week[data-known='true'] .watchtower-visitors-week-target");
              const el = targets[targets.length - 2];
              const r = el.getBoundingClientRect();
              return { x: r.left + r.width / 2, y: r.bottom - 2 };
            })()
            """, as: [String: Double].self)
          if let x = prevPoint["x"], let y = prevPoint["y"] {
            try await page.mouse.move(x: x, y: y)
            try await expect(bubble).toHaveText(prevLabel)
          }
        }
        try await page.mouse.move(x: 0, y: 0)
        try await expect(bubble).toHaveCount(0)
      }
      try await page.expectNoHorizontalOverflow()
      try await page.expectNoErrors()
    }
  }
}
