import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A datum is a borderless read-only fact—distinct from editable and disabled
/// form inputs: uniform semibold label (16px/22px, colorBase) 4px above a plain,
/// unboxed value (16px/22px) on a transparent ground. Added datums color their
/// value text green (never inventing a ring) and pair with a Diff line below.
@Suite("Read-only datum boxes", .serialized)
struct DatumSurfaceTests {
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func valuesKeepTheReadOnlyFieldBoxAndGround(engine: BrowserEngine, layout: Layout) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await ScratchFirstPass.withSubmittedForm { pass in
      let enriched = #"{"title":"\#(pass.title)","languageCode":"eng","class":"noun","grammar":{"gender":["masculine"],"animacy":"inanimate","countability":"countable","inflectionClass":"regular"},"origin":{"etymons":[],"citations":[],"derivation":""}}"#
      _ = try TestAdmin.query("UPDATE lexicographic_overtures SET title_form_json = '\(enriched)' WHERE id = '\(pass.overtureID)';")
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated("/mission-control/overtures/lexicographic/\(pass.overtureID)")
        try await expect(page.locator(".lexico-grammar-card .datum-view").first).toBeVisible()
        // User-filled fields stay disabled form controls, never datums (Biblio/Lexico symmetry).
        try await expect(page.locator("#record-language.datum-view")).toHaveCount(0)
        try await expect(page.locator(".field-diff-view.diff-wrap-added [id='record-language']")).toHaveCount(1)
        let failures = try await page.evaluate(
          """
          (() => {
            const probe = document.createElement('span');
            document.body.append(probe);
            probe.style.color = 'var(--color-base)';
            const base = getComputedStyle(probe).color;
            probe.style.color = 'var(--color-green)';
            const green = getComputedStyle(probe).color;
            probe.remove();
            const clear = c => c === 'rgba(0, 0, 0, 0)' || c === 'transparent';
            const views = [...document.querySelectorAll('.datum-view')].filter(v => v.getClientRects().length > 0);
            const out = [];
            if (views.length < 4) out.push('only ' + views.length + ' visible datums');
            const grammarWrap = document.querySelector('.lexico-grammar-card')?.closest('.field-diff-view.diff-wrap-added');
            if (!grammarWrap || !grammarWrap.querySelector('.diff-view')) out.push('missing Diff line on added grammar datums');
            for (const view of views) {
              const name = view.querySelector(':scope > .datum-label')?.textContent.trim() || view.id || '?';
              const label = view.querySelector(':scope > .datum-label');
              const value = view.querySelector(':scope > .datum-value');
              const l = getComputedStyle(label);
              const v = getComputedStyle(value);
              const box = value.getBoundingClientRect();
              const marked = value.dataset.metadataAdded === 'true' || !!view.closest('.diff-wrap-added');
              const wraps = [...value.querySelectorAll('*')].some(e => getComputedStyle(e).whiteSpace === 'normal');
              const lines = box.height / 22;
              const problems = [
                !clear(getComputedStyle(view).backgroundColor) && 'view ground',
                !clear(l.backgroundColor) && 'label ground',
                l.fontSize !== '16px' && 'label size ' + l.fontSize,
                l.fontWeight !== '600' && 'label weight ' + l.fontWeight,
                l.color !== base && 'label color ' + l.color,
                !clear(v.backgroundColor) && 'value ground ' + v.backgroundColor,
                v.color !== (marked ? green : base) && 'value color ' + v.color,
                [v.paddingTop, v.paddingRight, v.paddingBottom, v.paddingLeft].some(p => p !== '0px')
                  && 'padding ' + [v.paddingTop, v.paddingRight, v.paddingBottom, v.paddingLeft].join(' '),
                [v.borderTopWidth, v.borderRightWidth, v.borderBottomWidth, v.borderLeftWidth].some(b => b !== '0px')
                  && 'border ' + v.borderTopWidth,
                v.outlineStyle !== 'none' && 'outline ' + v.outlineStyle,
                v.lineHeight !== '22px' && 'line height ' + v.lineHeight,
                (wraps ? !(lines >= 1 && Math.abs(lines - Math.round(lines)) < 0.04) : Math.abs(box.height - 22) > 0.5)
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
