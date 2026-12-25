import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Wave 35 `WP-35G` browser regression tests (Findings #19 & #20):
/// 1. `#20`: On `/auth/sign-in` and `/auth/register`, non-persisted `pageshow`
///    leaves active submissions locked, whereas persisted bfcache `pageshow`
///    re-enables the submit control and invalidates superseded fetch
///    completions so stale failures or redirects never mutate live state.
/// 2. `#19`: On `/account/profile`, native no-avatar double submits are locked
///    until persisted `pageshow`, editing a field while `/account/avatar/upload`
///    is pending suppresses silent auto-submission upon upload completion,
///    upload failure re-enables saving cleanly, and an unedited upload submits
///    once with its key.
@Suite("Wave 35 profile submit guard and auth pageshow races", .serialized)
struct Wave35ProfileAndAuthBrowserTests {
  /// A 6×4 red PNG (matches `AvatarTests.png`).
  static let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAYAAAAECAIAAAAiZtkUAAAAEUlEQVR4nGM4ISeHhhjIFQIArqkYYZdivB4AAAAASUVORK5CYII=")!

  // MARK: - #20: Sign In pageshow & request generation guards

  @Test(arguments: [BrowserEngine.chrome])
  func signInIgnoresNonPersistedPageShowAndDropsSupersededResponses(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)

    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.openHydrated("/auth/sign-in")

      let installed = try await page.evaluate(
        """
        (() => {
          const realFetch = window.fetch.bind(window);
          window.__signInCalls = [];
          window.fetch = (input, init) => {
            const url = typeof input === 'string' ? input : (input && input.url) || '';
            if (url.startsWith('/auth/sign-in') && String(init?.method || '').toUpperCase() === 'POST') {
              return new Promise((resolve) => {
                window.__signInCalls.push({ url, body: String(init?.body || ''), resolve });
              });
            }
            return realFetch(input, init);
          };
          return true;
        })()
        """, as: Bool.self)
      #expect(installed)

      let submit = page.locator(".sign-in-form button[type='submit']")
      try await page.locator("#email-or-username").fill("reader@example.test")
      try await page.locator("#password").fill("NotARealPassword9!")
      try await submit.click()

      try await expect(submit).toBeDisabled()
      let countAfterFirst = try await page.evaluate("window.__signInCalls.length", as: Int.self)
      #expect(countAfterFirst == 1)

      // Initial non-persisted pageshow must NOT unlock the active request.
      _ = try await page.evaluate(
        """
        (() => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: false }));
          document.querySelector('.sign-in-form').requestSubmit();
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeDisabled()
      let countAfterNonPersisted = try await page.evaluate("window.__signInCalls.length", as: Int.self)
      #expect(countAfterNonPersisted == 1, "Non-persisted pageshow must not allow a duplicate sign-in POST")

      // Persisted bfcache pageshow re-enables submit and bumps the request generation.
      _ = try await page.evaluate(
        """
        (() => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeEnabled()

      // Start request #2 while request #1 is still pending.
      try await submit.click()
      try await expect(submit).toBeDisabled()
      let countAfterSecond = try await page.evaluate("window.__signInCalls.length", as: Int.self)
      #expect(countAfterSecond == 2)

      // Resolving obsolete request #1 with an error must neither paint an alert nor unlock request #2.
      _ = try await page.evaluate(
        """
        (async () => {
          window.__signInCalls[0].resolve(
            new Response(JSON.stringify({ success: false }), {
              status: 401,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          await new Promise((r) => setTimeout(r, 100));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeDisabled()
      try await expect(page.locator(".sign-in-alerts .alert-view")).toHaveCount(0)

      // Resolving current request #2 renders the alert and re-enables submit.
      _ = try await page.evaluate(
        """
        (() => {
          window.__signInCalls[1].resolve(
            new Response(JSON.stringify({ success: false }), {
              status: 401,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          return true;
        })()
        """, as: Bool.self)
      try await expect(page.locator(".sign-in-alerts .alert-view")).toContainText("Invalid email or password.")
      try await expect(submit).toBeEnabled()

      // Stale success response after persisted pageshow must not redirect away.
      try await submit.click()
      try await expect(submit).toBeDisabled()
      let countAfterThird = try await page.evaluate("window.__signInCalls.length", as: Int.self)
      #expect(countAfterThird == 3)
      _ = try await page.evaluate(
        """
        (async () => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
          window.__signInCalls[2].resolve(
            new Response(JSON.stringify({ success: true, redirectUrl: '/account' }), {
              status: 200,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          await new Promise((r) => setTimeout(r, 100));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeEnabled()
      try await expect(page).toHaveURL("the sign-in page") { $0.path == "/auth/sign-in" }
      try await page.expectNoErrors()
    }
  }

  // MARK: - #20: Register pageshow & request generation guards

  @Test(arguments: [BrowserEngine.chrome])
  func registerIgnoresNonPersistedPageShowAndDropsSupersededResponses(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)

    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.openHydrated("/auth/register")
      // RegisterHydration binds in hydrateSecondaryComponents() (setTimeout(0)).
      _ = try await page.evaluate("new Promise((r) => setTimeout(r, 50)).then(() => true)", as: Bool.self)

      let installed = try await page.evaluate(
        """
        (() => {
          const realFetch = window.fetch.bind(window);
          window.__registerCalls = [];
          window.fetch = (input, init) => {
            const url = typeof input === 'string' ? input : (input && input.url) || '';
            if (url.startsWith('/auth/register') && String(init?.method || '').toUpperCase() === 'POST') {
              return new Promise((resolve) => {
                window.__registerCalls.push({ url, body: String(init?.body || ''), resolve });
              });
            }
            return realFetch(input, init);
          };
          return true;
        })()
        """, as: Bool.self)
      #expect(installed)

      let submit = page.locator(".register-form button[type='submit']")
      try await page.locator("#email").fill("wave35-register@example.test")
      try await submit.click()

      try await expect(submit).toBeDisabled()
      let countAfterFirst = try await page.evaluate("window.__registerCalls.length", as: Int.self)
      #expect(countAfterFirst == 1)

      // Initial non-persisted pageshow must NOT unlock the active registration request.
      _ = try await page.evaluate(
        """
        (() => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: false }));
          document.querySelector('.register-form').requestSubmit();
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeDisabled()
      let countAfterNonPersisted = try await page.evaluate("window.__registerCalls.length", as: Int.self)
      #expect(countAfterNonPersisted == 1, "Non-persisted pageshow must not allow a duplicate register POST")

      // Persisted bfcache pageshow unlocks submit and invalidates request #1.
      _ = try await page.evaluate(
        """
        (() => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeEnabled()

      // Start request #2 while request #1 is still pending.
      try await submit.click()
      try await expect(submit).toBeDisabled()
      let countAfterSecond = try await page.evaluate("window.__registerCalls.length", as: Int.self)
      #expect(countAfterSecond == 2)

      // Obsolete request #1 failing must NOT overwrite alerts or unlock request #2.
      _ = try await page.evaluate(
        """
        (async () => {
          window.__registerCalls[0].resolve(
            new Response(JSON.stringify({ success: false, message: 'Stale registration error.' }), {
              status: 400,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          await new Promise((r) => setTimeout(r, 100));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeDisabled()
      try await expect(page.locator(".register-alerts .alert-view")).toHaveCount(0)

      // Current request #2 failing renders its alert and re-enables submit.
      _ = try await page.evaluate(
        """
        (() => {
          window.__registerCalls[1].resolve(
            new Response(JSON.stringify({ success: false, message: 'Fresh registration error.' }), {
              status: 400,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          return true;
        })()
        """, as: Bool.self)
      try await expect(page.locator(".register-alerts .alert-view")).toContainText("Fresh registration error.")
      try await expect(submit).toBeEnabled()

      // Stale success response after persisted pageshow must not redirect away.
      try await submit.click()
      try await expect(submit).toBeDisabled()
      let countAfterThird = try await page.evaluate("window.__registerCalls.length", as: Int.self)
      #expect(countAfterThird == 3)
      _ = try await page.evaluate(
        """
        (async () => {
          window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
          window.__registerCalls[2].resolve(
            new Response(JSON.stringify({ success: true, redirectUrl: '/auth/register?sent=1' }), {
              status: 200,
              headers: { 'Content-Type': 'application/json' },
            })
          );
          await new Promise((r) => setTimeout(r, 100));
          return true;
        })()
        """, as: Bool.self)
      try await expect(submit).toBeEnabled()
      try await expect(page).toHaveURL("the registration page without redirect") {
        $0.path == "/auth/register" && ($0.query ?? "").isEmpty
      }
      try await page.expectNoErrors()
    }
  }

  // MARK: - #19: Edit Profile double-submit lock & mid-upload edit guard

  @Test(arguments: [BrowserEngine.chrome])
  func editProfileLocksNoAvatarDoubleSubmitAndStopsAutoSubmitAfterMidUploadEdit(
    engine: BrowserEngine
  ) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let picture = FileManager.default.temporaryDirectory
      .appendingPathComponent("wave35-avatar-\(UUID().uuidString).png")
    try Self.png.write(to: picture)
    defer { try? FileManager.default.removeItem(at: picture) }

    func cleanupRevisions() {
      _ = try? TestAdmin.query(
        "DELETE FROM revisions WHERE requested_by_user_id = (SELECT id FROM users WHERE username = '\(contributor.username)');"
      )
    }

    do {
      // Seed one accepted contribution so the profile page offers avatar upload.
      _ = try TestAdmin.query(
        """
        INSERT INTO revisions (id, revisable_type, revisable_id, content_json, status, requested_by_user_id, evaluated_by_user_id, created_at, evaluated_at)
          SELECT gen_random_uuid(), 'bibliographicMadrigal', gen_random_uuid(), '{}', 'accepted', id, id, now(), now()
          FROM users WHERE username = '\(contributor.username)';
        """
      )

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        // Part 1: No-avatar native submit locks duplicates and resets only on persisted pageshow.
        try await page.openHydrated("/account/profile")
        let form = page.locator(".edit-profile-form")
        let submit = page.locator(".edit-profile-form button[type='submit']")
        try await expect(form).toHaveAttribute("data-submit-once", "true")

        _ = try await page.evaluate(
          """
          (() => {
            window.__allowedProfileSubmits = 0;
            // Bubble-phase listener registered after hydration counts submits
            // that passed both EditProfileHydration and SubmitOnceHydration.
            window.addEventListener('submit', (event) => {
              if (!event.target?.matches('.edit-profile-form')) return;
              if (!event.defaultPrevented) {
                window.__allowedProfileSubmits += 1;
                event.preventDefault();
              }
            });
            return true;
          })()
          """, as: Bool.self)

        try await submit.click()
        try await expect(submit).toBeDisabled()
        try await expect(form).toHaveAttribute("data-submitted", "true")
        #expect(try await page.evaluate("window.__allowedProfileSubmits", as: Int.self) == 1)

        // Programmatic second submit while locked must be blocked.
        _ = try await page.evaluate(
          """
          (() => {
            document.querySelector('.edit-profile-form').requestSubmit();
            return true;
          })()
          """, as: Bool.self)
        #expect(try await page.evaluate("window.__allowedProfileSubmits", as: Int.self) == 1)

        // Non-persisted pageshow must NOT unlock the submitted form.
        _ = try await page.evaluate(
          """
          (() => {
            window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: false }));
            document.querySelector('.edit-profile-form').requestSubmit();
            return true;
          })()
          """, as: Bool.self)
        try await expect(submit).toBeDisabled()
        try await expect(form).toHaveAttribute("data-submitted", "true")
        #expect(try await page.evaluate("window.__allowedProfileSubmits", as: Int.self) == 1)

        // Persisted bfcache pageshow unlocks the form cleanly.
        _ = try await page.evaluate(
          """
          (() => {
            window.dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true }));
            return true;
          })()
          """, as: Bool.self)
        try await expect(submit).toBeEnabled()
        let submittedAttrAfterRestore = try await form.getAttribute("data-submitted")
        #expect(submittedAttrAfterRestore == nil)
        try await submit.click()
        #expect(try await page.evaluate("window.__allowedProfileSubmits", as: Int.self) == 2)

        // Part 2: Avatar upload path — editing #full-name while upload is pending
        // prevents silent auto-submit on completion; upload failure re-enables cleanly;
        // unedited upload submits once.
        try await page.openHydrated("/account/profile")
        _ = try await page.evaluate(
          """
          (() => {
            const realFetch = window.fetch.bind(window);
            window.__uploadRequests = [];
            window.__storeRequests = 0;
            window.__nativeFormSubmits = 0;
            const form = document.querySelector('.edit-profile-form');
            form.submit = () => { window.__nativeFormSubmits += 1; };
            window.fetch = (input, init) => {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (url === '/account/avatar/upload') {
                return new Promise((resolve) => {
                  window.__uploadRequests.push({ resolve });
                });
              }
              if (url === '/mock-avatar-store') {
                window.__storeRequests += 1;
                return Promise.resolve(new Response(null, { status: 204 }));
              }
              return realFetch(input, init);
            };
            return true;
          })()
          """, as: Bool.self)

        try await page.locator("#avatar-file").setInputFiles([picture.path])
        try await submit.click()
        try await expect(submit).toBeDisabled()
        #expect(try await page.evaluate("window.__uploadRequests.length", as: Int.self) == 1)

        // Duplicate submit during upload must not start a second upload fetch.
        _ = try await page.evaluate(
          "(() => { document.querySelector('.edit-profile-form').requestSubmit(); return true; })()",
          as: Bool.self)
        #expect(try await page.evaluate("window.__uploadRequests.length", as: Int.self) == 1)

        // Edit #full-name while /account/avatar/upload is still pending.
        try await page.locator("#full-name").fill("Edited During Upload")

        // Complete upload #1 cleanly: key is saved, button re-enables, NO auto-submit!
        _ = try await page.evaluate(
          """
          (() => {
            window.__uploadRequests[0].resolve(
              new Response(
                JSON.stringify({
                  url: '/mock-avatar-store',
                  fields: { key: 'avatars/wave35-edited.webp' },
                  key: 'avatars/wave35-edited.webp',
                }),
                { status: 200, headers: { 'Content-Type': 'application/json' } }
              )
            );
            return true;
          })()
          """, as: Bool.self)
        try await expect(page.locator("#avatar-key")).toHaveValue("avatars/wave35-edited.webp")
        try await expect(submit).toBeEnabled()
        #expect(try await page.evaluate("window.__storeRequests", as: Int.self) == 1)
        #expect(try await page.evaluate("window.__nativeFormSubmits", as: Int.self) == 0)
        #expect(try await form.getAttribute("data-submitted") == nil)
        try await expect(page.locator("#full-name")).toHaveValue("Edited During Upload")

        // Upload failure path: remove + re-pick avatar, fail /account/avatar/upload,
        // verify error surfaces and submit button re-enables cleanly.
        try await page.locator(".edit-profile-avatar-remove").click()
        try await page.locator("#avatar-file").setInputFiles([picture.path])
        try await submit.click()
        try await expect(submit).toBeDisabled()
        #expect(try await page.evaluate("window.__uploadRequests.length", as: Int.self) == 2)
        _ = try await page.evaluate(
          """
          (() => {
            window.__uploadRequests[1].resolve(
              new Response(
                JSON.stringify({ error: 'Avatar service busy.' }),
                { status: 500, headers: { 'Content-Type': 'application/json' } }
              )
            );
            return true;
          })()
          """, as: Bool.self)
        try await expect(page.locator("#avatar-file-validation-message")).toContainText("Avatar service busy.")
        try await expect(submit).toBeEnabled()
        #expect(try await page.evaluate("window.__nativeFormSubmits", as: Int.self) == 0)

        // Clean unedited avatar upload submits once and locks the form.
        try await page.locator(".edit-profile-avatar-remove").click()
        try await page.locator("#avatar-file").setInputFiles([picture.path])
        try await submit.click()
        try await expect(submit).toBeDisabled()
        #expect(try await page.evaluate("window.__uploadRequests.length", as: Int.self) == 3)
        _ = try await page.evaluate(
          """
          (() => {
            window.__uploadRequests[2].resolve(
              new Response(
                JSON.stringify({
                  url: '/mock-avatar-store',
                  fields: { key: 'avatars/wave35-clean.webp' },
                  key: 'avatars/wave35-clean.webp',
                }),
                { status: 200, headers: { 'Content-Type': 'application/json' } }
              )
            );
            return true;
          })()
          """, as: Bool.self)
        try await expect(page.locator("#avatar-key")).toHaveValue("avatars/wave35-clean.webp")
        try await expect(form).toHaveAttribute("data-submitted", "true")
        try await expect(submit).toBeDisabled()
        #expect(try await page.evaluate("window.__nativeFormSubmits", as: Int.self) == 1)

        try await page.expectNoErrors()
      }
    } catch {
      cleanupRevisions()
      try await contributor.remove(after: error)
    }
    cleanupRevisions()
    try await contributor.remove()
  }
}
