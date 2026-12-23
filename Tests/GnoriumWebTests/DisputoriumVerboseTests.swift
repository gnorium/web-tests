import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Verbose opens every accordion below its switch in document order, never
/// the Pedigree above it (user, 2026-10-09, 2026-10-17), which stays the
/// reader's to open: on a Disputorium object's page, whose scope is the
/// whole object page below the rule—its work, its Prompts fetched in later,
/// its locutions—and on a Computorium page, whose scope holds the Pedigree
/// too.
@Suite("Disputorium verbose record scope", .serialized)
struct DisputoriumVerboseTests {
  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func anUnsavedReadingDoesNotStandInForScanEvidence(engine: BrowserEngine, layout: Layout) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await ScratchFirstPass.withSubmittedForm(failed: true) { pass in
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated("/mission-control/figurants/lexicographic/\(pass.figurantID)")
        let quotes = page.locator(".founding-quotes-view")
        try await expect(quotes.locator(".alert-view")).toHaveText(
          "Explication stopped before the page was saved. This quote can’t be verified.")
        try await expect(quotes.locator(".artifact-view, .quote-view")).toHaveCount(0)
        let fits = try await quotes.evaluate(
          """
          q => {
            const alert = q.querySelector('.alert-view'), content = alert.querySelector('.alert-content')
            const header = q.closest('main').querySelector('.accordion-summary[data-separation="outline"]')
            const spacing = el => ['Top','Bottom','Left','Right'].every(s => getComputedStyle(el)['padding'+s] === '16px')
            return spacing(alert) && alert.offsetHeight === 34 + content.offsetHeight
              && spacing(header) && header.offsetHeight === 58 && q.scrollWidth <= q.clientWidth + 1
          }
          """)
        #expect(fits == .bool(true))
      }
    }
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func overtureRuleOpensOnlyRecordWorkAndRestoresDefaultMetadata(engine: BrowserEngine, layout: Layout) async throws {
    guard gnorium.engines.contains(engine) else { return }
    try await ScratchFirstPass.withSubmittedForm { pass in
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine)) { page in
        try await page.openHydrated("/mission-control/overtures/lexicographic/\(pass.overtureID)")
        let toggle = page.locator(".lexicographic-overture-view .disputorium-core-content > .apparatus-rule-view .verbose-toggle-button-control")
        try await expect(toggle).toHaveAttribute("data-pressed", "false")
        // A medium button's label is 16px, like the pager and legend beside it;
        // on a phone one step down, small's 14px (ButtonView.phoneStep).
        let label = try await page.evaluate("""
          (()=>{const b=document.querySelector('.lexicographic-overture-view .disputorium-core-content > .apparatus-rule-view .verbose-toggle-button-control .button-view');
            const l=b.querySelector('.toggle-button-label');
            const stepped=document.documentElement.dataset.phoneStep==='down'&&matchMedia('(max-width: 479px)').matches;
            return [b.getAttribute('data-size')+' '+getComputedStyle(l).fontSize, 'medium '+(stepped?'14px':'16px')];})()
          """, as: [String].self)
        #expect(label[0] == label[1], "\(label)")
        try await expect(page.locator("#apparatus-metadata")).toHaveAttribute("data-expanded", "true")
        #expect(try await page.evaluate("""
          (()=>{const work=document.querySelector('.lexicographic-overture-view .disputorium-core-object');const rule=work.previousElementSibling;
            const metadata=work.querySelector('.record-metadata-change > .metadata-accordion-view > .accordion-view');
            const fields=[...work.querySelectorAll('#apparatus-metadata [data-metadata-added=true]')];
            const probe=document.createElement('span');document.body.append(probe);probe.style.borderColor='var(--border-color-subtle)';const neutral=getComputedStyle(probe).borderTopColor;
            probe.style.color='var(--color-green)';const greenText=getComputedStyle(probe).color;probe.remove();
            return rule.classList.contains('apparatus-rule-view') && metadata && getComputedStyle(metadata).borderTopColor===neutral
              && fields.length>0 && fields.every(e=>getComputedStyle(e).color===greenText && getComputedStyle(e).borderTopWidth==='0px')
              && !work.querySelector('.prompt-previews-view');})()
          """, as: Bool.self))
        let form = page.locator(".sentiment-view .derived-forms-card")
        try await expect(form.locator(".diff-wrap-added .text-input-input")).toHaveValue("worde")
        let marked = try await form.evaluate(
          """
          card => {
            const input = card.querySelector('.text-input-input')
            const probe = document.createElement('span'); document.body.append(probe)
            probe.style.borderColor = 'var(--border-color-green)'; const borderGreen = getComputedStyle(probe).borderTopColor; probe.remove()
            const field = getComputedStyle(input), box = getComputedStyle(card)
            return field.borderTopColor === borderGreen
              && field.outlineStyle === 'solid' && box.outlineStyle === 'none'
              && box.borderTopColor !== field.borderTopColor
              && !card.hasAttribute('data-metadata-added')
          }
          """)
        #expect(marked == .bool(true))
        try await toggle.click()
        try await expect(toggle).toHaveAttribute("data-pressed", "true")
        try await expect(page.locator(".lexicographic-overture-view .disputorium-core-object .accordion-details[data-expanded=false]")).toHaveCount(0)
        // Every accordion below the switch (user, 2026-10-17): the Prompts
        // too, fetched in under the work—open whether they arrived before
        // the press or after it—and each prompt's own accordions in them.
        let prompts = page.locator(".lexicographic-overture-view .prompt-previews-view .accordion-details")
        try await expect(prompts.first, timeout: .seconds(20)).toBeAttached()
        try await expect(page.locator(".lexicographic-overture-view .prompt-previews-view .accordion-details[data-expanded=false]"))
          .toHaveCount(0)
        // Never the Pedigree above the switch (user, 2026-10-17): it stays
        // the reader's to open.
        try await expect(page.locator(".pedigree-accordion > .accordion-details")).toHaveAttribute("data-expanded", "false")
        try await toggle.click()
        try await expect(toggle).toHaveAttribute("data-pressed", "false")
        try await expect(page.locator("#apparatus-metadata")).toHaveAttribute("data-expanded", "true")
        // Put back as the reader had them: the Prompts closed again.
        try await expect(page.locator(".lexicographic-overture-view .prompt-previews-view .accordion-details[data-expanded=true]"))
          .toHaveCount(0)
        try await page.expectNoHorizontalOverflow()
        try await page.expectNoErrors()
      }
    }
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func computoriumVerboseLeavesThePedigreeAboveItClosed(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let antiphonID = UUID().uuidString
    let nocturneID = UUID().uuidString
    func remove() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        \(SessionTrace.delete(table: "bibliographic_explication_nocturne_instances", where: "id = '\(nocturneID)'"))
        DELETE FROM bibliographic_explication_nocturnes WHERE id IN (SELECT nocturne_id FROM bibliographic_explication_nocturne_instances WHERE id = '\(nocturneID)');
        DELETE FROM bibliographic_antiphons WHERE id = '\(antiphonID)';
        COMMIT;
        """)
      work.remove()
    }
    do {
      let user = try admin.column("id")
      // One session with a thinking block and a compaction: its card's
      // accordions stand under the switch.
      let blocks: [[String: String]] = [
        ["type": "thinking", "content": "Reading the page."],
        [
          "type": "compaction", "mode": "auto", "micro": "0", "tokens_before": "100", "tokens_after": "60",
          "prompt": "Summarize.", "summary": "Kept the page.",
        ],
        ["type": "text", "content": "The page saved."],
      ]
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status)
          VALUES ('\(antiphonID)', '\(work.madrigalID)', '\(user)', '[]', 'submitted');
        INSERT INTO bibliographic_explication_nocturnes (id, bibliographic_antiphon_id, submission_id, process, frame, instance_count)
         VALUES (md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, '\(antiphonID)', (SELECT batch_id FROM bibliographic_overtures WHERE id = '\(work.overtureID)'), 'explication', '1', 1)
         ON CONFLICT (id) DO UPDATE SET instance_count = bibliographic_explication_nocturnes.instance_count + 1;
        INSERT INTO bibliographic_explication_nocturne_instances (id, nocturne_id, instance, provider, model, result, nocturne_batch_id, duration_ms, created_at)
        VALUES ('\(nocturneID)', md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, 1, 'DeepSeek', 'deepseek-flash', 'passed', gen_random_uuid(), 1200, now());
        \(try SessionTrace.append(blocks, table: "bibliographic_explication_nocturne_instances", id: nocturneID))
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated("/mission-control/antiphons/bibliographic/\(antiphonID)")
        let scope = page.locator(".computorium-core-view")
        let pedigree = scope.locator(".pedigree-accordion > .accordion-details")
        try await expect(pedigree).toHaveAttribute("data-expanded", "false")
        let toggle = scope.locator(".verbose-toggle-button-control")
        // The Pedigree stands above the switch in its scope.
        let above = try await page.evaluate(
          """
          (() => { const p = document.querySelector('.computorium-core-view .pedigree-accordion');
            const t = document.querySelector('.computorium-core-view .verbose-toggle-button-view');
            return !!(p.compareDocumentPosition(t) & Node.DOCUMENT_POSITION_FOLLOWING) })()
          """)
        #expect(above == .bool(true), "the Pedigree is not above the switch")
        try await toggle.click()
        try await expect(toggle).toHaveAttribute("data-pressed", "true")
        // Every accordion under the switch open; the Pedigree still closed.
        let below = try await page.evaluate(
          """
          (() => { const t = document.querySelector('.computorium-core-view .verbose-toggle-button-view');
            return [...document.querySelectorAll('.computorium-core-view .accordion-view')]
              .filter((a) => t.compareDocumentPosition(a) & Node.DOCUMENT_POSITION_FOLLOWING)
              .map((a) => a.querySelector(':scope > .accordion-details').getAttribute('data-expanded')) })()
          """)
        let states = below.array ?? []
        #expect(!states.isEmpty && states.allSatisfy { $0 == .string("true") }, "below the switch: \(below)")
        try await expect(pedigree).toHaveAttribute("data-expanded", "false")
        try await toggle.click()
        try await expect(toggle).toHaveAttribute("data-pressed", "false")
        try await expect(pedigree).toHaveAttribute("data-expanded", "false")
        try await page.expectNoHorizontalOverflow()
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }
}
