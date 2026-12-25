import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Submit Testament reads the testament its Source URL names as the record
/// page reads one (user, 2026-10-03): the server reads the IIIF manifest,
/// and the record page's viewer shows its images, with no markup
/// pane, since nothing is explicated yet. A URL cleared takes the viewer
/// away, and the field's own validation asks for one. A manifest the server
/// cannot read takes it away too, with an error under the field that blocks
/// the form for that URL (the submit would be refused for it): the field's
/// error says it, and the reader is hidden whole—no empty frame, no alert,
/// never words in a markup pane (user, 2026-10-09).
///
/// The manifests are served by a fixture server on this machine
/// (`FixtureServer`), which the run's server may fetch because `.env.dev`
/// sets `MANIFEST_FETCH_ALLOW_LOOPBACK=true`. The images are not served and
/// need not load. Nothing is submitted. Needs a signed-in account, made for
/// the test and removed after.
@Suite("Submit Testament reader")
struct SubmitTestamentReaderTests {
  static let form = "/mission-control/submit/testament"

  /// A IIIF v3 manifest of three pages.
  static var manifest: Data {
    let images = (1...3).map { index in
      let service = "/web-tests-iiif/submit-reader-\(index)"
      return #"{"type":"Canvas","width":1000,"height":1400,"label":{"none":["p\#(index)"]},"items":[{"items":[{"body":{"id":"\#(service)/full/max/0/default.jpg","service":[{"id":"\#(service)"}]}}]}]}"#
    }
    return Data(#"{"type":"Manifest","label":{"none":["Web tests"]},"items":[\#(images.joined(separator: ","))]}"#.utf8)
  }

  static func fixtures() async throws -> FixtureServer {
    try await FixtureServer(files: [
      "/manifest.json": .init(contentType: "application/ld+json", body: manifest),
      // JSON, but no manifest: nothing to page.
      "/not-a-manifest.json": .init(contentType: "application/json", body: Data("{}".utf8)),
    ])
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func theSourceURLShowsItsImages(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let fixtures = try await Self.fixtures()
    defer { fixtures.stop() }
    let manifestURL = fixtures.baseURL + "/manifest.json"
    do {
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated(Self.form)
        let form = page.locator(".submit-testament-form")
        let reader = form.locator(".testament-draft-reader")
        let source = form.locator("input[name='source-url']")
        let message = form.locator("#testament-source-url-validation-message .field-validation-message-text")
        let alert = form.locator(".submit-testament-alert, .testament-draft-reader .alert-view")

        // No URL: no viewer.
        try await expect(reader).toBeHidden()
        try await expect(reader.locator(".testament-view")).toHaveCount(0)

        // A manifest: its canvases, paged and shown; no markup, so no
        // switch to put them away (it would leave nothing), no Raw or Find.
        try await source.fill(manifestURL)
        try await expect(reader).toBeVisible()
        let viewer = reader.locator(".artifact-view")
        try await expect(viewer).toHaveCount(1)
        try await expect(viewer).toHaveAttribute("data-artifact-hydrated", "true")
        try await expect(viewer.locator(".artifact-page-nav .pagination-total")).toHaveText("3")
        try await expect(viewer.locator(".artifact-object")).toBeVisible()
        try await expect(viewer.locator(".artifact-markup")).toHaveCount(0)
        try await expect(viewer.locator(".artifact-canvas-toggle")).toHaveCount(0)
        try await expect(viewer.locator(".artifact-xml-toggle, .artifact-find-button")).toHaveCount(0)
        try await expect(message).toHaveCount(0)
        try await expect(alert).toHaveCount(0)
        // In the digitization node, below its Metadata, where the record
        // page reads a digitization (user, 2026-11-01).
        let placed = try await reader.evaluate(
          """
          (el) => {
            const node = el.closest(".submission-tree-node[data-draft-level='6']");
            const metadata = node && node.querySelector(".metadata-accordion-view");
            return !!metadata && !!(metadata.compareDocumentPosition(el) & Node.DOCUMENT_POSITION_FOLLOWING);
          }
          """)
        #expect(placed == .bool(true), "the reader is not below the digitization node's Metadata")

        // Not a manifest: the viewer goes, and the field says why, an error
        // that blocks the form for this URL. Each answer is the server's
        // fetch of the fixture, asked 500ms after the typing stops: with
        // every suite running the server can take longer than the usual 5s
        // (alone it answers in milliseconds).
        try await source.fill(fixtures.baseURL + "/not-a-manifest.json")
        try await expect(message, timeout: .seconds(15)).toHaveText("The source URL can't be read.")
        try await expect(source).toHaveAttribute("aria-invalid", "true")
        try await expect(reader).toBeHidden()
        try await expect(reader.locator(".testament-view")).toHaveCount(0)
        // Said under the field alone: no alert, no frame, nothing in a pane.
        try await expect(alert).toHaveCount(0)
        let frame = try await reader.evaluate("(el) => el.getBoundingClientRect().height")
        #expect(frame == .number(0), "the hidden reader still takes room: \(frame)")
        let inPanes = try await page.evaluate(
          """
          [...document.querySelectorAll('.artifact-markup, .artifact-object, .tei-view')]
            .some((pane) => pane.textContent.includes("can't be read"))
          """)
        #expect(inPanes == .bool(false), "the failure was written into a reader's pane")

        // Nothing answers: it could not be fetched.
        try await source.fill(fixtures.baseURL + "/gone.json")
        try await expect(message, timeout: .seconds(15)).toHaveText("The source URL can't be read.")
        try await expect(reader).toBeHidden()
        try await expect(alert).toHaveCount(0)

        // A manifest again: the error goes, the viewer comes back.
        try await source.fill(manifestURL)
        try await expect(reader).toBeVisible()
        try await expect(reader.locator(".artifact-view .artifact-page-nav .pagination-total")).toHaveText("3")
        try await expect(message).toHaveCount(0)
        try await expect(alert).toHaveCount(0)
        #expect(try await source.getAttribute("aria-invalid") == nil, "a readable manifest left the field invalid")

        // Cleared: the viewer goes, and the field asks to be filled in.
        try await source.fill("")
        try await expect(reader).toBeHidden()
        try await expect(reader.locator(".testament-view")).toHaveCount(0)
        try await expect(message).toHaveText("Fill in this field.")

        // The fixture's images are not served: their requests fail.
        try await page.expectNoErrors(ignoring: ["/web-tests-iiif/"])
        try await page.expectArtifactsUnclipped()
      }
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  /// A delayed manifest error for Source URL A arriving during Source URL B's
  /// 500ms debounce window must never mark URL B invalid or block URL B from
  /// loading cleanly.
  @Test(arguments: [BrowserEngine.chrome])
  func delayedManifestErrorForOldSourceURLNeverMarksNewURLInvalid(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let fixtures = try await Self.fixtures()
    defer { fixtures.stop() }
    let badURL = fixtures.baseURL + "/not-a-manifest.json"
    let goodURL = fixtures.baseURL + "/manifest.json"
    do {
      try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine), cookies: [admin.cookie]) {
        page in
        try await page.openHydrated(Self.form)
        let form = page.locator(".submit-testament-form")
        let reader = form.locator(".testament-draft-reader")
        let source = form.locator("input[name='source-url']")
        let message = form.locator("#testament-source-url-validation-message .field-validation-message-text")
        let alert = form.locator(".submit-testament-alert, .testament-draft-reader .alert-view")

        // Intercept URL A's real server error response so we can release it
        // deterministically inside URL B's 500ms debounce window.
        #expect(
          try await page.evaluate(
            """
            (() => {
              const badURL = '\(badURL)';
              const goodURL = '\(goodURL)';
              const realFetch = window.fetch.bind(window);
              window.__releaseManifestA = null;
              window.__staleInvalidSeen = false;
              window.__manifestADeliveredBeforeB = false;
              window.fetch = async (input, init) => {
                const raw = typeof input === 'string' ? input : (input && input.url) || '';
                const asked = new URL(raw, location.href);
                if (asked.pathname === '/mission-control/submit/testament/manifest') {
                  const target = asked.searchParams.get('url');
                  if (target === badURL) {
                    const response = await realFetch(input, init);
                    const body = await response.text();
                    document.documentElement.dataset.manifestAHeld = 'true';
                    await new Promise((resolve) => { window.__releaseManifestA = resolve; });
                    const held = new Response(body, { status: response.status, headers: response.headers });
                    const readText = held.text.bind(held);
                    held.text = async () => {
                      const text = await readText();
                      window.__manifestADeliveredBeforeB = document.documentElement.dataset.manifestBRequested !== 'true';
                      document.documentElement.dataset.manifestADelivered = 'true';
                      return text;
                    };
                    return held;
                  }
                  if (target === goodURL) {
                    document.documentElement.dataset.manifestBRequested = 'true';
                  }
                }
                return realFetch(input, init);
              };
              return true;
            })()
            """, as: Bool.self))

        // Start URL A's manifest check and wait until its error response is buffered.
        try await source.fill(badURL)
        try await expect(page.locator("html"), timeout: .seconds(15))
          .toHaveAttribute("data-manifest-a-held", "true")

        // Watch for any transient invalid state on URL B and release URL A's
        // held error 20ms after URL B is entered (inside the 500ms debounce window).
        #expect(
          try await page.evaluate(
            """
            (() => {
              const goodURL = '\(goodURL)';
              const form = document.querySelector('.submit-testament-form');
              const input = form.querySelector("input[name='source-url']");
              const checkStale = () => {
                if (input.value !== goodURL) return;
                if (input.getAttribute('aria-invalid') === 'true'
                  || input.hasAttribute('data-remote-error')
                  || form.querySelector('#testament-source-url-validation-message')) {
                  window.__staleInvalidSeen = true;
                }
              };
              const observer = new MutationObserver(checkStale);
              observer.observe(input, { attributes: true, attributeFilter: ['aria-invalid', 'data-remote-error', 'data-remote-value'] });
              observer.observe(form, { childList: true, subtree: true });
              window.__staleObserver = observer;
              input.addEventListener('input', () => {
                if (input.value !== goodURL || !window.__releaseManifestA) return;
                const release = window.__releaseManifestA;
                window.__releaseManifestA = null;
                setTimeout(() => { release(); }, 20);
              });
              return true;
            })()
            """, as: Bool.self))

        // Replace URL A with valid URL B; URL A's error arrives during B's debounce.
        try await source.fill(goodURL)
        try await expect(page.locator("html"), timeout: .seconds(15))
          .toHaveAttribute("data-manifest-a-delivered", "true")

        // URL B loads cleanly and is never marked invalid.
        try await expect(reader, timeout: .seconds(15)).toBeVisible()
        let viewer = reader.locator(".artifact-view")
        try await expect(viewer).toHaveCount(1)
        try await expect(viewer).toHaveAttribute("data-artifact-hydrated", "true")
        try await expect(viewer.locator(".artifact-page-nav .pagination-total"), timeout: .seconds(15)).toHaveText("3")
        try await expect(viewer.locator(".artifact-object")).toBeVisible()

        let deliveredBeforeB = try await page.evaluate("window.__manifestADeliveredBeforeB", as: Bool.self)
        #expect(deliveredBeforeB == true, "URL A's delayed error did not arrive before URL B's debounce fired")
        let staleInvalidSeen = try await page.evaluate(
          "(() => { window.__staleObserver?.disconnect(); return window.__staleInvalidSeen; })()", as: Bool.self)
        #expect(staleInvalidSeen == false, "URL A's delayed error marked URL B invalid during debounce")

        try await expect(source).toHaveValue(goodURL)
        try await expect(message).toHaveCount(0)
        try await expect(alert).toHaveCount(0)
        #expect(try await source.getAttribute("aria-invalid") == nil, "stale manifest error left URL B invalid")
        #expect(try await source.getAttribute("data-remote-error") == nil, "stale manifest error left data-remote-error on URL B")
        try await page.expectNoErrors(ignoring: ["/web-tests-iiif/"])
        try await page.expectArtifactsUnclipped()
      }
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }

  /// Whole-class sibling on a quote Source URL (`QuotePassageFieldsView`): a
  /// delayed manifest error for Source URL A arriving during Source URL B's
  /// 500ms debounce window never marks URL B invalid and lets URL B load cleanly.
  @Test(arguments: [BrowserEngine.chrome])
  func delayedManifestErrorForOldQuoteSourceURLNeverMarksNewURLInvalid(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let fixtures = try await Self.fixtures()
    defer { fixtures.stop() }
    let badURL = fixtures.baseURL + "/not-a-manifest.json"
    let goodURL = fixtures.baseURL + "/manifest.json"
    do {
      try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine), cookies: [admin.cookie]) {
        page in
        try await page.openHydrated("/mission-control/submit/sentiment")
        let box = page.locator(".submit-sentiment-form .quote-sources-view .quote-source").first
        let source = box.locator("input[name='quote-s1-source-url']")
        let message = box.locator(".quote-passage-url .field-validation-message-text")

        // Let the initial record choices and sourceless reader settle first.
        try await expect(box.locator(".quote-passage-record input[name='quote-s1-record']"), timeout: .seconds(15))
          .toHaveCount(1)
        try await expect(box.locator(".quote-passage-reader .quote-passage-text"), timeout: .seconds(15))
          .toBeVisible()

        // Hold URL A's manifest error response so we can deliver it inside URL B's debounce.
        #expect(
          try await page.evaluate(
            """
            (() => {
              const badURL = '\(badURL)';
              const goodURL = '\(goodURL)';
              const realFetch = window.fetch.bind(window);
              window.__releaseQuoteManifestA = null;
              window.__quoteStaleInvalidSeen = false;
              window.__quoteManifestADeliveredBeforeB = false;
              window.fetch = async (input, init) => {
                const raw = typeof input === 'string' ? input : (input && input.url) || '';
                const asked = new URL(raw, location.href);
                const target = asked.searchParams.get('url');
                if (asked.pathname === '/mission-control/submit/testament/manifest' && target === badURL) {
                  const response = await realFetch(input, init);
                  const body = await response.text();
                  document.documentElement.dataset.quoteManifestAHeld = 'true';
                  await new Promise((resolve) => { window.__releaseQuoteManifestA = resolve; });
                  const held = new Response(body, { status: response.status, headers: response.headers });
                  const readText = held.text.bind(held);
                  held.text = async () => {
                    const text = await readText();
                    window.__quoteManifestADeliveredBeforeB = document.documentElement.dataset.quoteManifestBRequested !== 'true';
                    document.documentElement.dataset.quoteManifestADelivered = 'true';
                    return text;
                  };
                  return held;
                }
                if ((asked.pathname === '/mission-control/record-choices/biblio-record/quote/artifact'
                  || asked.pathname === '/mission-control/submit/testament/manifest') && target === goodURL) {
                  document.documentElement.dataset.quoteManifestBRequested = 'true';
                }
                return realFetch(input, init);
              };
              return true;
            })()
            """, as: Bool.self))

        try await source.fill(badURL)
        try await expect(page.locator("html"), timeout: .seconds(15))
          .toHaveAttribute("data-quote-manifest-a-held", "true")

        #expect(
          try await page.evaluate(
            """
            (() => {
              const goodURL = '\(goodURL)';
              const container = document.querySelector('.submit-sentiment-form .quote-sources-view .quote-source .quote-passage-url');
              const input = container.querySelector("input[name='quote-s1-source-url']");
              const checkStale = () => {
                if (input.value !== goodURL) return;
                if (input.getAttribute('aria-invalid') === 'true'
                  || input.hasAttribute('data-remote-error')
                  || container.querySelector('.field-validation-message-view')) {
                  window.__quoteStaleInvalidSeen = true;
                }
              };
              const observer = new MutationObserver(checkStale);
              observer.observe(input, { attributes: true, attributeFilter: ['aria-invalid', 'data-remote-error', 'data-remote-value'] });
              observer.observe(container, { childList: true, subtree: true });
              window.__quoteStaleObserver = observer;
              input.addEventListener('input', () => {
                if (input.value !== goodURL || !window.__releaseQuoteManifestA) return;
                const release = window.__releaseQuoteManifestA;
                window.__releaseQuoteManifestA = null;
                setTimeout(() => { release(); }, 20);
              });
              return true;
            })()
            """, as: Bool.self))

        try await source.fill(goodURL)
        try await expect(page.locator("html"), timeout: .seconds(15))
          .toHaveAttribute("data-quote-manifest-a-delivered", "true")

        let viewer = box.locator(".quote-passage-reader .artifact-view").first
        try await expect(viewer, timeout: .seconds(20)).toHaveAttribute("data-pages-known", "true")
        try await expect(viewer.locator(".artifact-page-nav .pagination-total"), timeout: .seconds(15)).toHaveText("3")
        try await expect(box.locator(".quote-passage-reader .quote-passage-text")).toBeVisible()

        let deliveredBeforeB = try await page.evaluate("window.__quoteManifestADeliveredBeforeB", as: Bool.self)
        #expect(deliveredBeforeB == true, "URL A's delayed error did not arrive before URL B's debounce fired")
        let staleInvalidSeen = try await page.evaluate(
          "(() => { window.__quoteStaleObserver?.disconnect(); return window.__quoteStaleInvalidSeen; })()",
          as: Bool.self)
        #expect(staleInvalidSeen == false, "URL A's delayed error marked quote Source URL B invalid during debounce")

        try await expect(source).toHaveValue(goodURL)
        try await expect(message).toHaveCount(0)
        #expect(try await source.getAttribute("aria-invalid") == nil, "stale manifest error left quote Source URL B invalid")
        #expect(try await source.getAttribute("data-remote-error") == nil, "stale manifest error left data-remote-error on quote Source URL B")
        try await page.expectNoErrors(ignoring: ["/web-tests-iiif/"])
      }
    } catch {
      try await admin.remove(after: error)
    }
    try await admin.remove()
  }
}
