import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A datum is a borderless read-only fact—distinct from editable and disabled
/// form inputs: compact subtle semibold label (14px/20px) 4px above a plain,
/// unboxed value (16px/22px) on a transparent ground. Read on a scratch
/// lexicographic overture, whose record metadata is all datums.
@Suite("Read-only datum boxes", .serialized)
struct DatumSurfaceTests {
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func valuesKeepTheReadOnlyFieldBoxAndGround(engine: BrowserEngine, layout: Layout) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await ScratchFirstPass.withSubmittedForm { pass in
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated("/mission-control/overtures/lexicographic/\(pass.overtureID)")
        try await expect(page.locator("#record-language > .datum-value")).toBeVisible()
        let failures = try await page.evaluate(
          """
          (() => {
            const probe = document.createElement('span');
            document.body.append(probe);
            probe.style.color = 'var(--color-subtle)';
            const subtle = getComputedStyle(probe).color;
            probe.style.color = 'var(--color-base)';
            const base = getComputedStyle(probe).color;
            probe.style.borderColor = 'var(--border-color-green)';
            const green = getComputedStyle(probe).borderTopColor;
            probe.remove();
            const clear = c => c === 'rgba(0, 0, 0, 0)' || c === 'transparent';
            const views = [...document.querySelectorAll('.datum-view')].filter(v => v.getClientRects().length > 0);
            const out = [];
            if (views.length < 4) out.push('only ' + views.length + ' visible datums');
            for (const view of views) {
              const name = view.querySelector(':scope > .datum-label')?.textContent.trim() || view.id || '?';
              const label = view.querySelector(':scope > .datum-label');
              const value = view.querySelector(':scope > .datum-value');
              const l = getComputedStyle(label);
              const v = getComputedStyle(value);
              const box = value.getBoundingClientRect();
              const marked = value.dataset.metadataAdded === 'true';
              const wraps = [...value.querySelectorAll('*')].some(e => getComputedStyle(e).whiteSpace === 'normal');
              const extraY = marked ? 10 : 0; // 4px top + 4px bottom padding + 2px border
              const lines = (box.height - extraY) / 22;
              const problems = [
                !clear(getComputedStyle(view).backgroundColor) && 'view ground',
                !clear(l.backgroundColor) && 'label ground',
                l.fontSize !== '14px' && 'label size ' + l.fontSize,
                l.fontWeight !== '600' && 'label weight ' + l.fontWeight,
                l.color !== subtle && 'label color ' + l.color,
                !clear(v.backgroundColor) && 'value ground ' + v.backgroundColor,
                v.color !== base && 'value color ' + v.color,
                ...(marked
                  ? [
                      (v.paddingTop !== '4px' || v.paddingBottom !== '4px' || v.paddingLeft !== '8px' || v.paddingRight !== '8px')
                        && 'marked padding ' + [v.paddingTop, v.paddingRight, v.paddingBottom, v.paddingLeft].join(' '),
                      (v.borderTopWidth !== '1px' || v.borderTopStyle !== 'solid' || v.borderTopColor !== green)
                        && 'marked border ' + v.borderTopWidth + ' ' + v.borderTopStyle + ' ' + v.borderTopColor,
                      (v.outlineWidth !== '1px' || v.outlineStyle !== 'solid' || v.outlineColor !== green)
                        && 'marked outline ' + v.outlineWidth + ' ' + v.outlineStyle,
                    ]
                  : [
                      [v.paddingTop, v.paddingRight, v.paddingBottom, v.paddingLeft].some(p => p !== '0px')
                        && 'padding ' + [v.paddingTop, v.paddingRight, v.paddingBottom, v.paddingLeft].join(' '),
                      [v.borderTopWidth, v.borderRightWidth, v.borderBottomWidth, v.borderLeftWidth].some(b => b !== '0px')
                        && 'border ' + v.borderTopWidth,
                    ]),
                v.lineHeight !== '22px' && 'line height ' + v.lineHeight,
                (wraps ? !(lines >= 1 && Math.abs(lines - Math.round(lines)) < 0.04) : Math.abs(box.height - (22 + extraY)) > 0.5)
                  && 'height ' + box.height,
              ].filter(Boolean);
              if (problems.length) out.push(name + ': ' + problems.join(', '));
            }
            return out;
          })()
          """, as: [String].self)
        #expect(failures.isEmpty, "\(failures)")
        try await page.expectNoHorizontalOverflow()
        try await page.expectNoErrors()
      }
    }
  }
}
