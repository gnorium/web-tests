import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Wave 35 `WP-35A` (Finding #1 [P1]):
/// Switching the Biblio-record dropdown from record A to record B immediately
/// disables and marks record A's `.record-choice-amendment-button` stale while
/// B's choice POST is in flight, keeps it disabled and non-submittable if B's
/// POST fails with HTTP 503, and re-enables a fresh amendment action only once
/// a matching response confirms the live choice.
@Suite("Wave 35 record choice stale amendment invalidation", .serialized)
struct Wave35RecordChoiceAmendmentBrowserTests {
  static let form = "/mission-control/submit/testament"

  @Test(arguments: [BrowserEngine.chrome])
  func switchingSelectionDisablesStaleAmendmentAcrossHangAndFailure(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let workA: ScratchWork
    do { workA = try ScratchWork(owner: admin) }
    catch { try await admin.remove(after: error) }
    let workB: ScratchWork
    do { workB = try ScratchWork(owner: admin) }
    catch {
      workA.remove()
      try await admin.remove(after: error)
    }

    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(Self.form)

        let form = page.locator(".submit-testament-form")
        let field = form.locator(".record-choice-field-view")
        let slot = field.locator(".record-choice-field-slot")
        let dropdown = field.locator(".dropdown-view")
        let choiceInput = field.locator("input[name='biblio-record']")
        let formSubmit = form.locator(".record-actions button[type='submit']")
        let amendContainer = field.locator("[data-record-choice-amendment]")
        let amendButton = field.locator("[data-record-choice-amendment] .record-choice-amendment-button")

        try await expect(slot, timeout: .seconds(20)).toHaveAttribute("aria-busy", "false")

        // 1. Pick record A and wait for its confirmed amendment action.
        try await dropdown.locator(".dropdown-trigger").click()
        try await dropdown.locator(".dropdown-search-input .search-input").fill(workA.suffix)
        let optionA = dropdown.locator(
          ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(workA.recordID)']")
        try await expect(optionA, timeout: .seconds(15)).toBeVisible()
        try await optionA.click()

        try await expect(choiceInput).toHaveValue(workA.recordID)
        try await expect(slot, timeout: .seconds(15)).toHaveAttribute("aria-busy", "false")
        try await expect(amendContainer, timeout: .seconds(15))
          .toHaveAttribute("data-record-choice-amendment", "\(workA.path)/amendments/new")
        try await expect(amendButton).toBeVisible()
        try await expect(amendButton).toBeEnabled()
        try await expect(amendButton).not.toHaveAttribute("data-amendment-stale", "true")
        try await expect(formSubmit).toBeDisabled()

        // 2. Intercept the next record-choice POST (leaving GET /options intact) so B hangs until we fail it with 503,
        //    and spy on HTMLFormElement.prototype.submit to detect any stray form submission.
        let installed = try await page.evaluate(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            const realSubmit = HTMLFormElement.prototype.submit;
            window.__wave35 = {
              mode: 'hang-then-503',
              interceptedCount: 0,
              failNow: null,
              submittedActions: [],
            };
            HTMLFormElement.prototype.submit = function() {
              window.__wave35.submittedActions.push(this.getAttribute('action') || '');
              return realSubmit.apply(this, arguments);
            };
            window.fetch = function(input, init) {
              const urlStr = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
              const parsed = new URL(urlStr, location.href);
              const method = (init && init.method ? init.method : (typeof input === 'object' && input && input.method ? input.method : 'GET')).toUpperCase();
              if (method === 'POST'
                && parsed.pathname === '/mission-control/record-choices/biblio-record'
                && window.__wave35.mode === 'hang-then-503') {
                window.__wave35.interceptedCount += 1;
                return new Promise((resolve, reject) => {
                  const onAbort = () => reject(new DOMException('Aborted', 'AbortError'));
                  if (init && init.signal) {
                    if (init.signal.aborted) { onAbort(); return; }
                    init.signal.addEventListener('abort', onAbort, { once: true });
                  }
                  window.__wave35.failNow = () => {
                    window.__wave35.failNow = null;
                    if (init && init.signal) init.signal.removeEventListener('abort', onAbort);
                    resolve(new Response('', { status: 503 }));
                  };
                });
              }
              return realFetch(input, init);
            };
            return true;
          })()
          """, as: Bool.self)
        #expect(installed)

        // 3. Switch dropdown to record B while B's POST hangs.
        try await dropdown.locator(".dropdown-trigger").click()
        try await dropdown.locator(".dropdown-search-input .search-input").fill(workB.suffix)
        let optionB = dropdown.locator(
          ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(workB.recordID)']")
        try await expect(optionB, timeout: .seconds(15)).toBeVisible()
        try await optionB.click()

        try await expect(choiceInput).toHaveValue(workB.recordID)
        // A's stale amendment button must be immediately disabled and marked stale while B is in flight.
        try await expect(amendButton).toBeDisabled()
        try await expect(amendButton).toHaveAttribute("aria-disabled", "true")
        try await expect(amendButton).toHaveAttribute("data-amendment-stale", "true")
        try await expect(formSubmit).toBeDisabled()
        try await expect(slot).toHaveAttribute("aria-busy", "true")

        let interceptedB = try await page.evaluate(
          """
          (async () => {
            for (let i = 0; i < 100 && window.__wave35.interceptedCount < 1; i++) {
              await new Promise((r) => setTimeout(r, 25));
            }
            return window.__wave35.interceptedCount;
          })()
          """, as: Int.self)
        #expect(interceptedB == 1, "Record B's choice POST must be intercepted and in flight")

        // 4. Fail B's choice POST with HTTP 503: aria-busy clears, but A's button must stay disabled and stale,
        //    and Submit must remain disabled while non-empty record B is unconfirmed.
        let failedB = try await page.evaluate(
          """
          (() => {
            if (!window.__wave35.failNow) return false;
            window.__wave35.failNow();
            return true;
          })()
          """, as: Bool.self)
        #expect(failedB)

        try await expect(slot, timeout: .seconds(15)).toHaveAttribute("aria-busy", "false")
        try await expect(amendButton).toBeDisabled()
        try await expect(amendButton).toHaveAttribute("aria-disabled", "true")
        try await expect(amendButton).toHaveAttribute("data-amendment-stale", "true")
        try await expect(formSubmit).toBeDisabled()

        // 5. Defense-in-depth: even if DOM disabled/stale attributes were stripped and A's button clicked,
        //    the WASM click handler must refuse to submit to record A's amendment URL.
        let forcedClickSubmitted = try await page.evaluate(
          """
          (() => {
            const btn = document.querySelector('.record-choice-amendment-button');
            if (!btn) return -1;
            btn.removeAttribute('disabled');
            btn.removeAttribute('data-amendment-stale');
            btn.click();
            return window.__wave35.submittedActions.length;
          })()
          """, as: Int.self)
        #expect(forcedClickSubmitted == 0, "Stale amendment click handler must reject submission after B failed")
        try await expect(page).toHaveURL("still on Submit Testament") { $0.path == Self.form }
        try await expect(form).toHaveAttribute("action", Self.form)

        // 6. Once requests pass through again, switching to A and then B restores fresh, valid amendment buttons.
        _ = try await page.evaluate("(() => { window.__wave35.mode = 'passthrough'; return true; })()", as: Bool.self)
        try await dropdown.locator(".dropdown-trigger").click()
        try await dropdown.locator(".dropdown-search-input .search-input").fill(workA.suffix)
        let optionA2 = dropdown.locator(
          ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(workA.recordID)']")
        try await expect(optionA2, timeout: .seconds(15)).toBeVisible()
        try await optionA2.click()

        try await expect(slot, timeout: .seconds(15)).toHaveAttribute("aria-busy", "false")
        try await expect(choiceInput).toHaveValue(workA.recordID)
        try await expect(amendContainer, timeout: .seconds(15))
          .toHaveAttribute("data-record-choice-amendment", "\(workA.path)/amendments/new")
        try await expect(amendButton).toBeEnabled()
        try await expect(amendButton).not.toHaveAttribute("data-amendment-stale", "true")

        try await dropdown.locator(".dropdown-trigger").click()
        try await dropdown.locator(".dropdown-search-input .search-input").fill(workB.suffix)
        let optionB2 = dropdown.locator(
          ".dropdown-options-list[data-dropdown-results='true'] .dropdown-option[data-value='\(workB.recordID)']")
        try await expect(optionB2, timeout: .seconds(15)).toBeVisible()
        try await optionB2.click()

        try await expect(slot, timeout: .seconds(15)).toHaveAttribute("aria-busy", "false")
        try await expect(choiceInput).toHaveValue(workB.recordID)
        try await expect(amendContainer, timeout: .seconds(15))
          .toHaveAttribute("data-record-choice-amendment", "\(workB.path)/amendments/new")
        try await expect(amendButton).toBeEnabled()
        try await expect(amendButton).not.toHaveAttribute("data-amendment-stale", "true")
        try await expect(formSubmit).toBeDisabled()

        // 7. Clearing the dropdown to a new record when the refresh POST fails drops the stale amendment
        //    and re-enables the form's Submit button.
        _ = try await page.evaluate(
          "(() => { window.__wave35.mode = 'hang-then-503'; window.__wave35.interceptedCount = 0; return true; })()",
          as: Bool.self)
        try await dropdown.locator(".dropdown-trigger").click()
        try await dropdown.locator(".dropdown-option.is-selected").first.click()

        try await expect(choiceInput).toHaveValue("")
        try await expect(amendButton).toBeDisabled()
        try await expect(amendButton).toHaveAttribute("data-amendment-stale", "true")

        let interceptedClear = try await page.evaluate(
          """
          (async () => {
            for (let i = 0; i < 100 && window.__wave35.interceptedCount < 1; i++) {
              await new Promise((r) => setTimeout(r, 25));
            }
            return window.__wave35.interceptedCount;
          })()
          """, as: Int.self)
        #expect(interceptedClear == 1)

        let failedClear = try await page.evaluate(
          "(() => { if (!window.__wave35.failNow) return false; window.__wave35.failNow(); return true; })()",
          as: Bool.self)
        #expect(failedClear)

        try await expect(slot, timeout: .seconds(15)).toHaveAttribute("aria-busy", "false")
        try await expect(amendContainer).toHaveCount(0)
        try await expect(formSubmit).toBeEnabled()
        try await expect(form).toHaveAttribute("action", Self.form)

        try await page.expectNoErrors(ignoring: ["Fragment load failed:"])
      }
    } catch {
      workB.remove()
      workA.remove()
      try await admin.remove(after: error)
    }

    workB.remove()
    workA.remove()
    try await admin.remove()
  }
}
