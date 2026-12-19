import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A revision's origins against those it found (`OriginDiffView`, user
/// 2026-10-08), drawn as the testament tree diff draws a tree: on a
/// lexicographic overture's revision page, a step it moves framed orange
/// with its "Diff: 4 → 1", one it removes framed red where it stood, one it
/// adds in its plain frame with its fields green, one it edits open on the
/// form's own fields, each changed one framed orange with its "Diff:" line
/// under it, and no card tinted; its thread's "Origins" links to that diff. A scratch lexicographic figurant,
/// overture and revision of a throwaway admin, removed after. Headless
/// Chrome only (user: web-tests never in Safari).
///
/// `ORIGIN_DIFF_SCREENSHOTS`, a folder, keeps the page at each width
/// (`origins-diff-v2-375.png`, `origins-diff-v2-1400.png`).
@Suite("Origin diff on a revision page", .serialized)
struct OriginDiffTests {
  @Test(arguments: Layout.allCases)
  func aRevisionShowsItsOriginsAgainstThoseItFound(layout: Layout) async throws {
    guard gnorium.engines.contains(.chrome) else { try Test.cancel("Chrome is not among the engines.") }
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let submission = UUID().uuidString
    let figurant = UUID().uuidString
    let overture = UUID().uuidString
    let revision = UUID().uuidString
    func remove() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM locutions WHERE locutable_type = 'lexicographic_overture' AND locutable_id = '\(overture)';
        DELETE FROM revisions WHERE revisable_id = '\(overture)';
        DELETE FROM lexicographic_overtures WHERE id = '\(overture)';
        UPDATE lexicographic_figurants SET discarded_at = now(), discarded_by = '\(admin.username)'
          WHERE id = '\(figurant)' AND discarded_at IS NULL;
        COMMIT;
        """)
    }
    let ids = Dictionary(
      uniqueKeysWithValues: ["webtestskept", "webtestsremoved", "webtestsedited", "webtestsmoved", "webtestsadded"].map {
        ($0, UUID().uuidString)
      })
    // `renamed`: its form as the revision corrects it, the step the same.
    func step(
      _ form: String, _ language: String, meaning: String? = nil, certainty: String? = nil, renamed: String? = nil
    ) -> String {
      let meaningPart = meaning.map { #","meaning":"\#($0)""# } ?? ""
      let certaintyPart = certainty.map { #","certainty":"\#($0)""# } ?? ""
      // Each step's own id, the same on both sides of the revision.
      let id = ids[form, default: UUID().uuidString]
      return #"{"id":"\#(id)","relations":["borrowed_from"]\#(certaintyPart),"typed":{"form":"\#(renamed ?? form)","class":"noun","language":"\#(language)","voices":[]\#(meaningPart)},"origins":[]}"#
    }
    do {
      let user = try admin.column("id")
      let form = #"{"title":"webtestsorigindiff","languageCode":"eng","class":"noun","origin":{"etymons":[],"citations":[],"derivation":""}}"#
      // Found: kept, removed, edited, moved. Proposed: moved (to the top),
      // kept, edited, added.
      let found = "[\(step("webtestskept", "lat")),\(step("webtestsremoved", "grc")),\(step("webtestsedited", "ine-pro", meaning: "bend")),\(step("webtestsmoved", "deu"))]"
      let proposed = "[\(step("webtestsmoved", "deu")),\(step("webtestskept", "lat")),\(step("webtestsedited", "ine-pro", meaning: "to bend", certainty: "probable", renamed: "webtestseditedform")),\(step("webtestsadded", "fra"))]"
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO submissions (id, user_id) VALUES ('\(submission)', '\(user)');
        INSERT INTO lexicographic_figurants (id, batch_id, language, order_in_batch, processing_status,
          title_form_json, anchors_json, created_at)
          VALUES ('\(figurant)', '\(submission)', 'eng', 0, 'pending', '\(form)', '[]', now());
        INSERT INTO lexicographic_overtures (id, lexicographic_figurant_id, title_form_json, anchors_json, origins_json,
          created_at)
          VALUES ('\(overture)', '\(figurant)', '\(form)', '[]', '\(found)', now());
        INSERT INTO revisions (id, revisable_type, revisable_id, previous_content_json, content_json, status,
          requested_by_user_id, created_at)
          VALUES ('\(revision)', 'lexicographicOverture', '\(overture)',
            '{"titleForm":\(form),"origins":\(found)}', '{"titleForm":\(form),"origins":\(proposed)}', 'pending',
            '\(user)', now());
        COMMIT;
        """)
      let page = "/mission-control/overtures/lexicographic/\(overture)"
      try await withPage(.chrome, gnorium, viewport: layout.viewport(for: .chrome), cookies: [admin.cookie]) { tab in
        try await tab.openHydrated("\(page)/revisions/\(revision)")
        try await tab.expectNoErrors()
        try await tab.expectNoHorizontalOverflow()
        let diff = tab.locator(".origin-diff-view")
        try await expect(diff).toHaveCount(1)
        try await expect(diff.locator(".origin-dag-view")).toHaveCount(2)
        let proposal = diff.locator(".origin-dag-view[aria-label='Proposed origin']")
        try await expect(proposal).toContainText("webtestsadded")
        try await expect(proposal.locator(".origin-dag-node").filter(hasText: "webtestsremoved")).toHaveCount(0)
        try await expect(proposal.locator("[data-diff]:not([data-diff='unchanged'])")).toHaveCount(0)
        let comparison = diff.locator(".origin-diff-comparison")
        try await expect(comparison.locator(".diff-label")).toHaveText("Diff:")
        let added = proposal.locator(".origin-dag-node").filter(hasText: "webtestsadded").first
        let dialogID = try await added.getAttribute("data-dialog-trigger")
        let comparedID = try await comparison.locator(".origin-dag-node[data-diff='added']").getAttribute("data-dialog-trigger")
        #expect(dialogID != nil && dialogID == comparedID)
        // Inspect the two graphs before opening a modal. Opening a dialog
        // makes its background inert and can cancel a touch hover mid-transition.
        func checkFamilyColors() async throws {
          let mismatches = try await diff.evaluate(
            """
            async (root) => {
              const nodes = [...root.querySelectorAll('.origin-dag-node[data-family-hue]')];
              await new Promise(requestAnimationFrame);
              await Promise.allSettled(nodes.flatMap(node => node.getAnimations()).map(a => a.finished));
              const probe = document.createElement('span');
              root.appendChild(probe);
              const errors = [];
              for (const node of nodes) {
                const interactive = node.dataset.interactive === 'true';
                const state = interactive && node.matches(':active') ? '-active'
                  : interactive && node.matches(':hover') ? '-hover' : '';
                const token = '--background-color-' + node.dataset.familyHue + '-subtle' + state;
                probe.style.backgroundColor = 'var(' + token + ')';
                const expected = getComputedStyle(probe).backgroundColor;
                const actual = getComputedStyle(node).backgroundColor;
                if (actual !== expected) errors.push([node.dataset.diff, token, expected, actual]);
              }
              probe.remove();
              return JSON.stringify(errors);
            }
            """)
          #expect(mismatches.string == "[]", "Unexpected Origin family colors: \(mismatches)")
        }
        try await tab.mouse.move(x: 1, y: 1)
        try await checkFamilyColors()
        let removed = comparison.locator(".origin-dag-node[data-diff='removed']")
        try await removed.hover()
        try await expect(removed).toHaveAttribute("data-family-hue", "blue")
        #expect(try await removed.evaluate("node => node.matches(':hover')").bool == true)
        try await checkFamilyColors()
        try await added.click()
        try await expect(diff.locator("dialog.origin-diff-modal[open]")).toHaveCount(1)
        try await tab.keyboard.press("Escape")
        try await expect(diff.locator("dialog.origin-diff-modal[open]")).toHaveCount(0)
        func modalBody(_ change: String) -> Locator { diff.locator(".origin-diff-modal-body[data-origin-change='\(change)']") }
        try await expect(modalBody("unchanged")).toHaveCount(2)
        try await expect(modalBody("removed")).toHaveCount(1)
        try await expect(modalBody("changed")).toHaveCount(1)
        try await expect(modalBody("added")).toHaveCount(1)
        // DAG nodes carry diff tokens: 1 added, 1 removed, 2 modified (moved + edited), 1 unchanged (+ current sink).
        try await expect(diff.locator(".origin-dag-node[data-diff='added']")).toHaveCount(1)
        try await expect(diff.locator(".origin-dag-node[data-diff='removed']")).toHaveCount(1)
        try await expect(diff.locator(".origin-dag-node[data-diff='modified']")).toHaveCount(2)
        try await expect(diff.locator(".origin-diff-strip")).toHaveCount(0)
        try await expect(diff.locator(".origin-dag-node[data-diff='removed']")).toContainText("webtestsremoved")
        try await expect(diff.locator(".origin-dag-node[data-diff='added']")).toContainText("webtestsadded")
        // Clicking the moved node in the DAG opens its modal showing the order diff 4 -> 1.
        let movedNode = diff.locator(".origin-dag-node[data-diff='modified']").filter(hasText: "webtestsmoved").first
        try await movedNode.click()
        let movedDialog = diff.locator("dialog.origin-diff-modal[open]")
        try await expect(movedDialog).toHaveCount(1)
        try await expect(movedDialog.locator(".origin-diff-modal-meta .diff-view").first).toContainText("4→1")
        try await tab.keyboard.press("Escape")
        try await expect(diff.locator("dialog.origin-diff-modal[open]")).toHaveCount(0)

        // Clicking the edited node in the DAG opens its modal showing the 3 changed fields.
        let editedNode = diff.locator(".origin-dag-node[data-diff='modified']").filter(hasText: "webtestseditedform").first
        try await editedNode.click()
        let changedDialog = diff.locator("dialog.origin-diff-modal[open]")
        try await expect(changedDialog).toHaveCount(1)
        let changed = changedDialog.locator(".origin-diff-modal-body[data-origin-change='changed']")
        try await expect(changed).toHaveCount(1)
        // Its form corrected too: still the same step, by its id. In the
        // form's order (user, 2026-11-02): Certainty, then a word's Value,
        // then its Language, Title and Class.
        try await expect(changed.locator(".diff-wrap-changed")).toHaveCount(3)
        let lines = changed.locator(".diff-wrap-changed > .field-diff-diff")
        try await expect(lines.nth(0)).toContainText("Diff:")
        try await expect(lines.nth(0)).toContainText("Probable")
        try await expect(lines.nth(1)).toContainText("to bend")
        try await expect(lines.nth(2)).toContainText("webtestseditedform")
        try await expect(changed.locator("input[name$='-meaning']")).toHaveCount(1)
        // Diff field wraps use design tokens without box-shadows or tinted accordions.
        let colors = try await diff.evaluate(
          """
          async (root) => {
            const probe = (name) => {
              const el = document.createElement('span');
              el.style.color = `var(${name})`;
              root.appendChild(el);
              const color = getComputedStyle(el).color;
              el.remove();
              return color;
            };
            const ring = (el, name) => {
              const style = getComputedStyle(el);
              return style.borderTopColor === probe(name) && style.outlineColor === probe(name)
                && style.outlineStyle === 'solid' && style.outlineWidth === style.borderTopWidth
                && style.boxShadow === 'none';
            };
            const singleBorder = (node, name) => {
              const style = getComputedStyle(node);
              return style.borderTopColor === probe(name) && style.borderTopWidth === '1px'
                && style.borderTopStyle === (node.dataset.linked === 'true' ? 'solid' : 'dashed')
                && (style.outlineStyle === 'none' || node.matches(':focus-visible'));
            };
            const untinted = [...root.querySelectorAll('.accordion-view')].every((el) => {
              const bg = getComputedStyle(el).backgroundColor;
              return bg !== probe('--background-color-green-subtle') && bg !== probe('--background-color-red-subtle');
            });
            const meaning = root.querySelector(
              ".origin-diff-modal-body[data-origin-change='changed'] .diff-wrap-changed input[name$='-meaning']");
            const dagAdded = root.querySelector(".origin-dag-node[data-diff='added']");
            const dagRemoved = root.querySelector(".origin-dag-node[data-diff='removed']");
            return {
              frames: (() => {
                const [upper, lower] = root.querySelectorAll('.origin-dag-frame');
                const style = getComputedStyle(upper);
                return ring(upper, '--border-color-orange')
                  && style.borderRadius !== '0px' && style.borderRadius === getComputedStyle(lower).borderRadius
                  && !lower.hasAttribute('data-diff-state');
              })(),
              distinct: (() => {
                const ids = [...root.querySelectorAll('.origin-dag-view[id], .origin-dag-view [id], dialog[id]')].map(el => el.id);
                return ids.length === new Set(ids).size;
              })(),
              field: !!meaning && ring(meaning, '--border-color-orange'),
              dagAdded: !!dagAdded && singleBorder(dagAdded, '--border-color-green'),
              dagRemoved: !!dagRemoved && singleBorder(dagRemoved, '--border-color-red'),
              readable: [...root.querySelectorAll(".origin-dag-view [data-diff='removed'], .origin-dag-view [data-diff='removed'] *")]
                .every(node => !getComputedStyle(node).textDecorationLine.includes('line-through')),
              relationship: ['added', 'modified', 'removed'].every((state, i) => {
                const edge = root.querySelector(".origin-dag-edge-label[data-diff='" + state + "']");
                if (!edge) return false;
                const hue = ['green', 'orange', 'red'][i];
                const style = getComputedStyle(edge);
                return !!edge.getAttribute('aria-description') && style.borderTopWidth === '0px'
                  && style.color === probe('--color-' + hue) && style.textDecorationLine === 'none';
              }),
              untinted,
              filled: root.querySelector('.origin-step-old, .origin-step-new') === null,
            };
          }
          """)
        let report = colors.object ?? [:]
        for key in ["frames", "distinct", "field", "dagAdded", "dagRemoved", "readable", "relationship", "untinted", "filled"] {
          #expect(report[key]?.bool == true, "\(key) is not drawn with diff tokens: \(colors)")
        }
        try await tab.keyboard.press("Escape")
        try await expect(diff.locator("dialog.origin-diff-modal[open]")).toHaveCount(0)
        for (state, hue) in [("removed", "red"), ("modified", "orange"), ("added", "green")] {
          let edge = diff.locator(".origin-dag-edge-label[data-diff='\(state)']").first
          try await edge.hover()
          let matched = try await edge.evaluate(
            """
            async (el) => {
              const probe = document.createElement('span');
              probe.style.color = 'var(--color-\(hue)-hover)';
              probe.style.backgroundColor = 'var(--background-color-\(hue)-subtle-hover)';
              el.appendChild(probe);
              await Promise.allSettled(el.getAnimations().map(a => a.finished));
              const style = getComputedStyle(el), expected = getComputedStyle(probe);
              const match = el.matches(':hover') && style.backgroundColor === expected.backgroundColor
                && style.color === expected.color && style.borderTopWidth === '0px';
              probe.remove();
              return match;
            }
            """)
          #expect(matched.bool == true, "Unexpected hover on \(state) relationship")
        }
        try await tab.mouse.move(x: 1, y: 1)
        if let folder = ProcessInfo.processInfo.environment["ORIGIN_DIFF_SCREENSHOTS"] {
          // From the tree's top: moved, kept, removed, changed and added.
          _ = try await diff.evaluate("(el) => { el.scrollIntoView({ block: 'start' }); el.querySelectorAll('.origin-dag-frame').forEach(frame => frame.scrollLeft = 0); }")
          try await tab.screenshot(
            to: URL(fileURLWithPath: folder).appendingPathComponent(
              "origins-diff-v2-\(layout == .phone ? 375 : 1400).png"))
        }

        // The thread names Origin among what changed, linked to that diff,
        // in source mode as every Changed link is (gnorium-web 9a4822a8f,
        // `RevisePagesTests.expectChangedLinksLand`); the tree has no
        // format toggle, so it opens as it is.
        try await tab.openHydrated(page)
        let link = tab.locator(".thread-event-changed a[href*='#apparatus-origin-tree']").first
        try await expect(link).toBeVisible()
        let href = try await link.evaluate("(el) => el.getAttribute('href')")
        #expect(
          href.string == "\(page)/revisions/\(revision)?source=code#apparatus-origin-tree",
          "the thread's Origin does not link to the revision's diff: \(href)")
        if let target = href.string {
          try await tab.openHydrated(target)
          try await expect(tab.locator(".origin-diff-view [id='apparatus-origin-tree']")).toBeAttached()
        }
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }
}
