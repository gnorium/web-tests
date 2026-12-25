import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Audit #14 Test #23 — client-side SSE live-region generation guarding and
/// concurrent / two-page `ThreadEvents` fragment reconciliation in headless
/// Chrome.
///
/// Covers:
/// 1. `LiveRegionHydration` SSR state A → live update B → duplicate B node
///    identity → disconnect & backgrounding during a pending retry timer
///    (zero duplicate active streams) → stale timer / superseded `EventSource`
///    rejection → reconnect without `?d=` reconciling a server revert B → A.
/// 2. `LiveRegionHydration` clean teardown on `pagehide` (both live stream and
///    pending reconnect timer) and on DOM disconnection (`!el.isConnected`).
/// 3. `ThreadEvents` single-flight refresh coalescing across concurrent SSE
///    updates, arbitration stream `renew` reconnection, and `visibilitychange`
///    without duplicating timeline entries.
/// 4. Two-page thread reconciliation (reader on Page A, admin on Page B):
///    delayed older `?part=thread` response superseded by coalesced latest
///    state, latest locution instance visible, single footer per entry, zero
///    orphaned popovers after `[⋯]` replacement, removed permissions stripped
///    cleanly on discard, one click producing one reaction request, and
///    preserved scroll position and logical focus.
@Suite("Astra live region and thread SSE reconciliation", .serialized)
struct AstraLiveRegionAndThreadSSETests {
  /// Installs a deterministic mock `EventSource` for `/mission-control/bibliographic/stream`
  /// plus transparent `setTimeout`/`clearTimeout` reconnect-timer spies, scoped
  /// strictly to documents opened with `location.hash === hash`.
  private static func liveRegionMockScript(hash: String) -> String {
    """
    if (location.hash === '\(hash)') {
      const RealEventSource = window.EventSource;
      const RealSetTimeout = window.setTimeout.bind(window);
      const RealClearTimeout = window.clearTimeout.bind(window);

      window.__sseSources = [];
      window.__openSources = () => window.__sseSources.filter(s => !s.closed);
      window.__reconnectTimers = [];

      window.setTimeout = function(fn, delay, ...args) {
        const ms = Number(delay) || 0;
        const id = RealSetTimeout(fn, delay, ...args);
        if (ms >= 4000 && typeof fn === 'function') {
          window.__reconnectTimers.push({
            id,
            delay: ms,
            cleared: false,
            fired: false,
            run: () => fn(...args),
          });
        }
        return id;
      };

      window.clearTimeout = function(id) {
        for (const entry of window.__reconnectTimers) {
          if (entry.id === id) entry.cleared = true;
        }
        return RealClearTimeout(id);
      };

      window.__fireReconnectTimer = (index) => {
        const entry = window.__reconnectTimers[index];
        if (!entry) return false;
        RealClearTimeout(entry.id);
        entry.fired = true;
        entry.run();
        return true;
      };

      window.__setHidden = (hidden) => {
        Object.defineProperty(document, 'hidden', { configurable: true, get: () => hidden });
        document.dispatchEvent(new Event('visibilitychange'));
        return true;
      };

      window.EventSource = class MockLiveRegionEventSource {
        constructor(url, options) {
          if (!String(url).includes('/mission-control/bibliographic/stream')) {
            return new RealEventSource(url, options);
          }
          this.id = window.__sseSources.length;
          this.url = String(url);
          this.closed = false;
          this.closeCalls = 0;
          this.handlers = {};
          window.__sseSources.push(this);
        }
        addEventListener(name, fn) {
          (this.handlers[name] ??= []).push(fn);
        }
        emit(name, data) {
          for (const fn of (this.handlers[name] ?? []).slice()) {
            fn({ data });
          }
        }
        close() {
          this.closed = true;
          this.closeCalls += 1;
        }
      };
    }
    """
  }

  private static func emojiChoice(_ locution: Locator, _ emoji: String) -> Locator {
    let encoded = emoji.addingPercentEncoding(
      withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
    ) ?? emoji
    return locution.locator(".reaction-picker-choices form[action$='/\(encoded)'] button")
  }

  /// LiveRegionView receives SSE updates, preserves DOM node identity on
  /// duplicate frames, ignores events from superseded/stale EventSource
  /// generations and cancelled retry timers, never opens duplicate active
  /// EventSources when backgrounded during a reconnect timer, and reconciles a
  /// disconnected A -> B -> A state revert cleanly on reconnect without `?d=`.
  @Test(arguments: [BrowserEngine.chrome])
  func liveRegionReconcilesUpdatesRevertsAndRejectsStaleGenerations(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.addInitScript(Self.liveRegionMockScript(hash: "#live-region-guard-test"))
      try await page.openHydrated("/mission-control/bibliographic#live-region-guard-test")

      // Initial connection carries SSR digests (`d=`) and opens exactly one source.
      struct ConnectSnapshot: Decodable {
        let total: Int
        let open: Int
        let firstURL: String
      }
      let initial = try await page.evaluate("""
        ({
          total: window.__sseSources.length,
          open: window.__openSources().length,
          firstURL: window.__sseSources[0]?.url ?? '',
        })
        """, as: ConnectSnapshot.self)
      #expect(initial.total == 1, "Expected exactly one initial EventSource, got \(initial.total)")
      #expect(initial.open == 1, "Expected one open EventSource, got \(initial.open)")
      #expect(initial.firstURL.contains("d="), "Initial connection must include SSR digests: \(initial.firstURL)")

      // Capture SSR state A before applying live update B.
      let stateAText = try await page.evaluate("""
        (() => {
          const region = document.getElementById('live-region-needs-attention');
          window.__stateAHTML = region.innerHTML;
          return region.textContent.replace(/\\s+/g, ' ').trim();
        })()
        """, as: String.self)
      #expect(!stateAText.isEmpty, "SSR state A must have rendered Attention content")

      // Deliver start + State B update on generation 1.
      let stateBHTML = #"<div class="live-region-probe" data-row-id="probe-1"><span class="probe-label">State B</span></div>"#
      let stateBPayload = String(decoding: try JSONSerialization.data(
        withJSONObject: ["type": "region", "region": "needs-attention", "text": stateBHTML]), as: UTF8.self)
      _ = try await page.evaluate("""
        (() => {
          const src = window.__sseSources[0];
          src.emit('start', '{}');
          src.emit('chunk', \(JSONValue.quoted(stateBPayload)));
          return true;
        })()
        """, as: Bool.self)
      let probeLabel = page.locator("#live-region-needs-attention .probe-label")
      try await expect(probeLabel).toHaveText("State B")

      // Duplicate identical frame preserves exact DOM node identity.
      let duplicatePreserved = try await page.evaluate("""
        (async () => {
          const before = document.querySelector('#live-region-needs-attention .live-region-probe');
          window.__sseSources[0].emit('chunk', \(JSONValue.quoted(stateBPayload)));
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          const after = document.querySelector('#live-region-needs-attention .live-region-probe');
          return !!before && before === after;
        })()
        """, as: Bool.self)
      #expect(duplicatePreserved, "Duplicate SSE frame must preserve DOM node identity in place")

      // Error on generation 1 closes source 0 and schedules one retry timer.
      struct ErrorState: Decodable {
        let source0Closed: Bool
        let openCount: Int
        let timerCount: Int
        let timer0Cleared: Bool
      }
      let afterError = try await page.evaluate("""
        (() => {
          window.__sseSources[0].emit('error', '{}');
          return {
            source0Closed: window.__sseSources[0].closed,
            openCount: window.__openSources().length,
            timerCount: window.__reconnectTimers.length,
            timer0Cleared: window.__reconnectTimers[0]?.cleared ?? false,
          };
        })()
        """, as: ErrorState.self)
      #expect(afterError.source0Closed, "Failed EventSource must be closed immediately")
      #expect(afterError.openCount == 0, "No EventSource should stay open after error")
      #expect(afterError.timerCount == 1 && !afterError.timer0Cleared, "Exactly one active reconnect timer expected")

      // Backgrounding during the pending reconnect timer cancels the timer;
      // foregrounding opens exactly one fresh source without `?d=`.
      struct ResumeState: Decodable {
        let timer0Cleared: Bool
        let total: Int
        let open: Int
        let url: String
      }
      let afterResume = try await page.evaluate("""
        (() => {
          window.__setHidden(true);
          const cleared = window.__reconnectTimers[0]?.cleared ?? false;
          window.__setHidden(false);
          const latest = window.__sseSources[window.__sseSources.length - 1];
          return {
            timer0Cleared: cleared,
            total: window.__sseSources.length,
            open: window.__openSources().length,
            url: latest?.url ?? '',
          };
        })()
        """, as: ResumeState.self)
      #expect(afterResume.timer0Cleared, "Backgrounding must clear the pending reconnect timer")
      #expect(afterResume.total == 2 && afterResume.open == 1, "Foregrounding must open exactly one active EventSource")
      #expect(!afterResume.url.contains("d="), "Reconnect must omit initial SSR digests: \(afterResume.url)")

      // Invoking the stale timer and emitting stale chunk/error from generation 0
      // must neither mutate the DOM nor open duplicate EventSources.
      let staleGen0HTML = #"<div class="live-region-probe" data-row-id="probe-1"><span class="probe-label">Stale Gen 0</span></div>"#
      let staleGen0Payload = String(decoding: try JSONSerialization.data(
        withJSONObject: ["type": "region", "region": "needs-attention", "text": staleGen0HTML]), as: UTF8.self)
      let staleGen0Ignored = try await page.evaluate("""
        (async () => {
          window.__fireReconnectTimer(0);
          window.__sseSources[0].emit('chunk', \(JSONValue.quoted(staleGen0Payload)));
          window.__sseSources[0].emit('error', '{}');
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return window.__sseSources.length === 2
            && window.__openSources().length === 1
            && document.querySelector('#live-region-needs-attention .probe-label')?.textContent === 'State B';
        })()
        """, as: Bool.self)
      #expect(staleGen0Ignored, "Stale timer and older EventSource generation must be completely ignored")

      // Supersede a live healthy source (gen 1 -> gen 2 via background/foreground)
      // and verify late events on the superseded source cannot overwrite the DOM.
      let staleGen1HTML = #"<div class="live-region-probe" data-row-id="probe-1"><span class="probe-label">Stale Gen 1</span></div>"#
      let staleGen1Payload = String(decoding: try JSONSerialization.data(
        withJSONObject: ["type": "region", "region": "needs-attention", "text": staleGen1HTML]), as: UTF8.self)
      let supersededIgnored = try await page.evaluate("""
        (async () => {
          window.__sseSources[1].emit('start', '{}');
          window.__setHidden(true);
          const closedOnHide = window.__sseSources[1].closed && window.__openSources().length === 0;
          window.__setHidden(false);
          const openedFresh = window.__sseSources.length === 3
            && window.__openSources().length === 1
            && !window.__sseSources[2].url.includes('d=');
          window.__sseSources[1].emit('chunk', \(JSONValue.quoted(staleGen1Payload)));
          window.__sseSources[1].emit('error', '{}');
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return closedOnHide && openedFresh
            && window.__sseSources.length === 3
            && window.__openSources().length === 1
            && document.querySelector('#live-region-needs-attention .probe-label')?.textContent === 'State B';
        })()
        """, as: Bool.self)
      #expect(supersededIgnored, "Superseded EventSource must be closed and rejected after visibilitychange reconnect")

      // Server reverted B -> A while disconnected: reconnected gen 2 (without `?d=`)
      // delivers State A and DOM reconciles cleanly back to SSR State A.
      _ = try await page.evaluate("""
        (() => {
          const src = window.__sseSources[2];
          src.emit('start', '{}');
          src.emit('chunk', JSON.stringify({
            type: 'region',
            region: 'needs-attention',
            text: window.__stateAHTML,
          }));
          return true;
        })()
        """, as: Bool.self)
      try await expect(probeLabel).toHaveCount(0)
      try await expect(page.locator("#live-region-needs-attention .mission-control-dashboard-needs-attention-view"))
        .toHaveCount(1)
      let revertedText = try await page.evaluate(
        "document.getElementById('live-region-needs-attention').textContent.replace(/\\s+/g, ' ').trim()",
        as: String.self)
      #expect(revertedText == stateAText, "DOM must reconcile cleanly from B back to original SSR state A")

      // Error -> scheduled retry timer reconnect (without visibilitychange) also
      // closes the old source, omits `?d=`, and reconciles a second A -> B2 -> A revert.
      let stateB2HTML = #"<div class="live-region-probe" data-row-id="probe-2"><span class="probe-label">State B2</span></div>"#
      let stateB2Payload = String(decoding: try JSONSerialization.data(
        withJSONObject: ["type": "region", "region": "needs-attention", "text": stateB2HTML]), as: UTF8.self)
      _ = try await page.evaluate("""
        (() => {
          window.__sseSources[2].emit('chunk', \(JSONValue.quoted(stateB2Payload)));
          return true;
        })()
        """, as: Bool.self)
      try await expect(probeLabel).toHaveText("State B2")

      let retryReconnectOK = try await page.evaluate("""
        (() => {
          window.__sseSources[2].emit('error', '{}');
          const closedOld = window.__sseSources[2].closed && window.__openSources().length === 0;
          const timerIdx = window.__reconnectTimers.length - 1;
          const scheduled = timerIdx >= 1 && !window.__reconnectTimers[timerIdx].cleared;
          window.__fireReconnectTimer(timerIdx);
          const fresh = window.__sseSources[3];
          const singleFresh = window.__sseSources.length === 4
            && window.__openSources().length === 1
            && !!fresh && !fresh.url.includes('d=');
          if (fresh) {
            fresh.emit('start', '{}');
            fresh.emit('chunk', JSON.stringify({
              type: 'region',
              region: 'needs-attention',
              text: window.__stateAHTML,
            }));
          }
          return closedOld && scheduled && singleFresh;
        })()
        """, as: Bool.self)
      #expect(retryReconnectOK, "Retry timer reconnect must close old source, omit ?d=, and open one fresh source")
      try await expect(probeLabel).toHaveCount(0)
      try await expect(page.locator("#live-region-needs-attention .mission-control-dashboard-needs-attention-view"))
        .toHaveCount(1)
      try await page.expectNoErrors()
    }
  }

  /// LiveRegionHydration tears down open streams and pending retry timers on
  /// `pagehide` and when `.live-region-view` elements disconnect from the DOM
  /// (`!el.isConnected`), preventing leaked streams or post-teardown reconnects.
  @Test(arguments: [BrowserEngine.chrome])
  func liveRegionTearsDownCleanlyOnPagehideAndElementDisconnect(engine: BrowserEngine) async throws {
    try gnorium.requireEngine(engine)
    try await withPage(engine, gnorium, viewport: .desktop) { page in
      try await page.addInitScript(Self.liveRegionMockScript(hash: "#live-region-teardown-test"))

      // 1. `pagehide` while connected closes the EventSource and ignores late frames/events.
      try await page.openHydrated("/mission-control/bibliographic?case=pagehide#live-region-teardown-test")
      let pagehideLiveOK = try await page.evaluate("""
        (async () => {
          if (window.__openSources().length !== 1) return false;
          const beforeText = document.getElementById('live-region-needs-attention').textContent;
          window.dispatchEvent(new Event('pagehide'));
          const closedNow = window.__sseSources[0].closed && window.__openSources().length === 0;
          window.__sseSources[0].emit('chunk', JSON.stringify({
            type: 'region',
            region: 'needs-attention',
            text: '<div class="after-pagehide">Leak</div>',
          }));
          window.__sseSources[0].emit('error', '{}');
          window.__setHidden(false);
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return closedNow
            && window.__sseSources.length === 1
            && window.__openSources().length === 0
            && window.__reconnectTimers.length === 0
            && document.getElementById('live-region-needs-attention').textContent === beforeText;
        })()
        """, as: Bool.self)
      #expect(pagehideLiveOK, "pagehide must close open EventSources and prevent late updates or reconnects")

      // 2. `pagehide` while a retry timer is pending clears the timer and rejects stale callbacks.
      try await page.openHydrated("/mission-control/bibliographic?case=pagehide-timer#live-region-teardown-test")
      let pagehideTimerOK = try await page.evaluate("""
        (async () => {
          if (window.__openSources().length !== 1) return false;
          window.__sseSources[0].emit('error', '{}');
          if (window.__reconnectTimers.length !== 1 || window.__reconnectTimers[0].cleared) return false;
          window.dispatchEvent(new Event('pagehide'));
          const clearedOnHide = window.__reconnectTimers[0].cleared;
          window.__fireReconnectTimer(0);
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return clearedOnHide && window.__sseSources.length === 1 && window.__openSources().length === 0;
        })()
        """, as: Bool.self)
      #expect(pagehideTimerOK, "pagehide must cancel pending retry timers and block stale timer execution")

      // 3. Removing all `.live-region-view` elements (`!el.isConnected`) closes
      //    the stream automatically and prevents subsequent visibilitychange reopens.
      try await page.openHydrated("/mission-control/bibliographic?case=disconnect#live-region-teardown-test")
      let disconnectOK = try await page.evaluate("""
        (async () => {
          if (window.__openSources().length !== 1) return false;
          for (const el of [...document.querySelectorAll('.live-region-view')]) {
            el.remove();
          }
          // Wait for MutationObserver teardown microtask/frame.
          for (let i = 0; i < 30 && window.__openSources().length > 0; i++) {
            await new Promise(r => requestAnimationFrame(r));
          }
          const closedAfterDetach = window.__sseSources[0].closed && window.__openSources().length === 0;
          window.__setHidden(true);
          window.__setHidden(false);
          await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
          return closedAfterDetach && window.__sseSources.length === 1 && window.__openSources().length === 0;
        })()
        """, as: Bool.self)
      #expect(disconnectOK, "Disconnecting all live-region elements must close the EventSource and stop reconnects")
      try await page.expectNoErrors()
    }
  }

  /// `ThreadEvents.refresh()` serializes concurrent triggers (SSE `drumrolls`,
  /// arbitration watch `renew` reconnection, and `visibilitychange`) into
  /// single-flight `?part=thread` fetches and coalesces queued work cleanly
  /// without ever duplicating timeline entries.
  @Test(arguments: [BrowserEngine.chrome])
  func threadEventsConcurrentAndReconnectedSSERefreshesNeverDuplicateEntries(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let callID = UUID().uuidString
    let sessionID = UUID().uuidString
    let replyID = UUID().uuidString
    let initialLocutionID = UUID().uuidString
    let addedLocutionID = UUID().uuidString
    let rev1ID = UUID().uuidString
    let rev2ID = UUID().uuidString

    func remove() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM revisions WHERE revisable_id = '\(madrigalID)';
        DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)' AND kind = 'reply';
        UPDATE locutions SET arbitration_session_id = NULL WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        DELETE FROM bibliographic_arbitration_sessions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        COMMIT;
        """)
      scratch.remove()
    }

    do {
      let adminID = try admin.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
          VALUES ('\(initialLocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  'Initial thread note before concurrent refresh.', now() - interval '3 minutes');
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(callID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  '@gnorium Watch concurrent thread events.', 'call', 'running', 'Watch concurrent thread events.', now() - interval '2 minutes');
        INSERT INTO bibliographic_arbitration_sessions (id, call_locution_id, locutable_type, locutable_id,
          instance, provider, model, result, committed_by_user_id, held_by, held_until, created_at)
          VALUES ('\(sessionID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  1, 'deepseek', 'deepseek-flash', 'running', '\(adminID)', 'web_tests', now() + interval '1 hour', now() - interval '1 minute');
        UPDATE locutions SET arbitration_session_id = '\(sessionID)' WHERE id = '\(callID)';
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, kind, arbitration_session_id, created_at)
          VALUES ('\(replyID)', 'bibliographic_madrigal', '\(madrigalID)',
                  (SELECT id FROM users WHERE username = 'gnorium'), '\(callID)', '', 'reply', '\(sessionID)', now() - interval '1 minute');
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.hash === '#thread-sse-concurrent-test') {
            const RealEventSource = window.EventSource;
            const RealFetch = window.fetch.bind(window);
            window.__arbStreams = [];
            window.__threadFetchCount = 0;
            window.__threadFetchDone = 0;
            window.__holdNextThreadFetch = false;
            window.__heldThreadFetches = [];

            window.EventSource = class MockArbitrationStream {
              constructor(url, options) {
                if (!String(url).includes('/arbitration/stream')) return new RealEventSource(url, options);
                this.url = String(url);
                this.closed = false;
                this.handlers = {};
                window.__arbStreams.push(this);
                setTimeout(() => {
                  if (!this.closed) this.emit('start', '{"watch":true,"process":"arbitration"}');
                }, 0);
              }
              addEventListener(name, fn) { (this.handlers[name] ??= []).push(fn); }
              emit(name, data) { for (const fn of (this.handlers[name] ?? []).slice()) fn({ data }); }
              close() { this.closed = true; }
            };

            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              if (!url.includes('part=thread')) return RealFetch(input, init);
              window.__threadFetchCount += 1;
              if (window.__holdNextThreadFetch) {
                window.__holdNextThreadFetch = false;
                return RealFetch(input, init).then(async response => {
                  const body = await response.text();
                  await new Promise(resolve => { window.__heldThreadFetches.push(resolve); });
                  window.__threadFetchDone += 1;
                  return new Response(body, { status: response.status, headers: response.headers });
                });
              }
              return RealFetch(input, init).then(response => {
                window.__threadFetchDone += 1;
                return response;
              });
            };

            window.__releaseHeldThreadFetch = (index) => {
              const fn = window.__heldThreadFetches[index];
              if (!fn) return false;
              fn();
              return true;
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "#thread-sse-concurrent-test")
        try await expect(page.locator("#locution-\(initialLocutionID) .reaction-picker-trigger"))
          .toHaveAttribute("data-picker-bound", "true")
        let streamReady = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 60 && window.__arbStreams.length < 1; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__arbStreams.length === 1;
          })()
          """, as: Bool.self)
        #expect(streamReady, "Arbitration watch EventSource must attach")

        // 1. File first revision, hold fetch #1 so it captures snapshot with rev1 only.
        _ = try TestAdmin.query("""
          INSERT INTO revisions (id, revisable_type, revisable_id, prompt_changes_json, status, requested_by_user_id, created_at)
            VALUES ('\(rev1ID)', 'bibliographicMadrigal', '\(madrigalID)', '[]', 'pending', '\(adminID)', now());
          """)
        _ = try await page.evaluate("""
          (() => {
            window.__holdNextThreadFetch = true;
            window.__arbStreams[0].emit('chunk', JSON.stringify({ type: 'drumrolls' }));
            return true;
          })()
          """, as: Bool.self)
        let fetch1Held = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 80 && window.__heldThreadFetches.length < 1; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__heldThreadFetches.length === 1;
          })()
          """, as: Bool.self)
        #expect(fetch1Held, "First ?part=thread fetch must be in flight and held")

        // 2. While fetch #1 is in flight, add rev2 + a new locution, renew/reconnect
        //    the SSE watch stream, and trigger concurrent SSE + visibilitychange refreshes.
        _ = try TestAdmin.query("""
          BEGIN;
          INSERT INTO revisions (id, revisable_type, revisable_id, prompt_changes_json, status, requested_by_user_id, created_at)
            VALUES ('\(rev2ID)', 'bibliographicMadrigal', '\(madrigalID)', '[]', 'pending', '\(adminID)', now());
          INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
            VALUES ('\(addedLocutionID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                    'Arrived during concurrent reconnect.', now());
          COMMIT;
          """)
        let coalescedDuringReconnect = try await page.evaluate("""
          (async () => {
            window.__arbStreams[0].emit('done', '{"status":"renew"}');
            for (let i = 0; i < 60 && window.__arbStreams.length < 2; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            if (window.__arbStreams.length !== 2) return false;
            window.__arbStreams[1].emit('chunk', JSON.stringify({ type: 'drumrolls' }));
            document.dispatchEvent(new Event('visibilitychange'));
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchCount === 1
              && window.__arbStreams[0].closed === true
              && window.__arbStreams[1].closed === false;
          })()
          """, as: Bool.self)
        #expect(coalescedDuringReconnect, "Concurrent refreshes during reconnect must coalesce behind the in-flight fetch")

        // 3. Release fetch #1 -> fetch #1 settles and ThreadEvents launches coalesced fetch #2.
        _ = try await page.evaluate("window.__releaseHeldThreadFetch(0)", as: Bool.self)
        let fetch2Done = try await page.evaluate("""
          (async () => {
            for (let i = 0; i < 100 && window.__threadFetchDone < 2; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            return window.__threadFetchDone === 2;
          })()
          """, as: Bool.self)
        #expect(fetch2Done, "Coalesced follow-up refresh must complete after fetch #1 settles")

        // 4. Trigger one more redundant refresh on the reconnected stream to verify idempotency.
        let fetch3Done = try await page.evaluate("""
          (async () => {
            window.__arbStreams[1].emit('chunk', JSON.stringify({ type: 'drumrolls' }));
            for (let i = 0; i < 100 && window.__threadFetchDone < 3; i++) {
              await new Promise(r => setTimeout(r, 50));
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
            return window.__threadFetchDone === 3;
          })()
          """, as: Bool.self)
        #expect(fetch3Done, "Redundant reconnected refresh must complete cleanly")

        try await expect(page.locator(".thread-timeline #revision-\(rev1ID)")).toHaveCount(1)
        try await expect(page.locator(".thread-timeline #revision-\(rev2ID)")).toHaveCount(1)
        try await expect(page.locator(".thread-timeline #locution-\(initialLocutionID)")).toHaveCount(1)
        try await expect(page.locator(".thread-timeline #locution-\(addedLocutionID)")).toHaveCount(1)
        try await expect(page.locator(".thread-timeline #locution-\(addedLocutionID) .locution-body-rendered"))
          .toHaveText("Arrived during concurrent reconnect.")

        let uniqueIDs = try await page.evaluate("""
          (() => {
            const ids = [...document.querySelectorAll('.thread-timeline > *')]
              .map(el => el.id).filter(Boolean);
            return ids.length > 0 && ids.length === new Set(ids).size;
          })()
          """, as: Bool.self)
        #expect(uniqueIDs, "Timeline must contain strictly unique entry IDs with zero duplicates")
        try await page.expectNoErrors()
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }

  /// Two-page concurrent thread regression (Audit #14 Test #23):
  /// Page A (reader) opens `[⋯]` on a locution and initiates a reaction while
  /// Page B (admin) discards that locution and corrects another locution to a
  /// new instance. A delayed older `?part=thread` response arrives before the
  /// coalesced latest response, and Page A reconciles cleanly:
  /// - Latest instance remains visible.
  /// - Exactly one footer exists per entry.
  /// - No orphaned `[⋯]` popover survives replacement.
  /// - Removed permissions leave zero stale enabled actions.
  /// - One click produces one reaction request before and after refreshes.
  /// - Scroll position and logical focus are preserved.
  @Test(arguments: [BrowserEngine.chrome])
  func twoPageThreadReconciliationPreservesLatestInstanceAndClosesReplacedPopovers(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let reader: TestAdmin
    do { reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch { try await admin.remove(after: error) }
    let other: TestAdmin
    do { other = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch {
      try? await reader.remove()
      try await admin.remove(after: error)
    }
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: reader) }
    catch {
      try? await other.remove()
      try? await reader.remove()
      try await admin.remove(after: error)
    }

    let madrigalID = scratch.madrigalID
    let discardTargetID = UUID().uuidString
    let editTargetID = UUID().uuidString

    func removeLocutions() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM reactions WHERE reactable_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locution_instances WHERE locution_id IN (SELECT id FROM locutions WHERE locutable_id = '\(madrigalID)');
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)' AND parent_id IS NOT NULL;
        DELETE FROM locutions WHERE locutable_id = '\(madrigalID)';
        COMMIT;
        """)
    }

    do {
      let adminID = try admin.column("id")
      let otherID = try other.column("id")
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, instance_count, created_at)
          VALUES ('\(discardTargetID)', 'bibliographic_madrigal', '\(madrigalID)', '\(otherID)',
                  'Catchword on folio 1 is inverted.', 1, now() - interval '3 minutes'),
                 ('\(editTargetID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  'Initial transcription check.', 1, now() - interval '2 minutes');
        COMMIT;
        """)

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { pageA in
        try await pageA.addInitScript("""
          if (location.hash === '#two-page-thread-test') {
            const RealFetch = window.fetch.bind(window);
            window.__reactPostCount = 0;
            window.__threadFetchCount = 0;
            window.__threadFetchDone = 0;
            window.__holdNextThreadFetch = false;
            window.__heldThreadFetches = [];

            window.fetch = function(input, init) {
              const url = typeof input === 'string' ? input : (input && input.url) || '';
              const method = ((init && init.method) || 'GET').toUpperCase();
              if (method === 'POST' && url.includes('/react/')) {
                window.__reactPostCount += 1;
              }
              if (!url.includes('part=thread')) return RealFetch(input, init);
              window.__threadFetchCount += 1;
              if (window.__holdNextThreadFetch) {
                window.__holdNextThreadFetch = false;
                return RealFetch(input, init).then(async response => {
                  const body = await response.text();
                  await new Promise(resolve => { window.__heldThreadFetches.push(resolve); });
                  window.__threadFetchDone += 1;
                  return new Response(body, { status: response.status, headers: response.headers });
                });
              }
              return RealFetch(input, init).then(response => {
                window.__threadFetchDone += 1;
                return response;
              });
            };

            window.__releaseHeldThreadFetch = (index) => {
              const fn = window.__heldThreadFetches[index];
              if (!fn) return false;
              fn();
              return true;
            };
          }
          """)

        try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { pageB in
          try await pageA.openHydrated(scratch.madrigalPath + "#two-page-thread-test")
          try await pageB.openHydrated(scratch.madrigalPath)

          let discardA = pageA.locator("#locution-\(discardTargetID)")
          let editA = pageA.locator("#locution-\(editTargetID)")
          let discardB = pageB.locator("#locution-\(discardTargetID)")
          let editB = pageB.locator("#locution-\(editTargetID)")

          try await expect(editA.locator(".reaction-picker-trigger")).toHaveAttribute("data-picker-bound", "true")
          try await expect(editB.locator(".reaction-picker-trigger")).toHaveAttribute("data-picker-bound", "true")

          // 1. Page A: initiate a reaction (one click -> one request) and open `[⋯]` on discardTarget.
          try await editA.locator(".reaction-picker-trigger").click()
          try await Self.emojiChoice(editA, "👍").click()
          let thumbsA = editA.locator(".reactions-reaction").filter(hasText: "👍")
          try await expect(thumbsA).toHaveAttribute("data-reacted", "true")
          try await expect(thumbsA.locator(".reactions-count")).toHaveText("1")
          let postsAfterFirstClick = try await pageA.evaluate("window.__reactPostCount", as: Int.self)
          #expect(postsAfterFirstClick == 1, "One reaction click must send exactly one POST request, got \(postsAfterFirstClick)")
          try await pageA.keyboard.press("Escape")
          try await expect(editA.locator(".reaction-picker-choices")).toBeHidden()

          let menuTriggerA = discardA.locator(".reactions-actions-trigger")
          let menuA = discardA.locator(".reactions-actions-menu")
          try await menuTriggerA.click()
          try await expect(menuA).toBeVisible()
          try await expect(menuTriggerA).toHaveAttribute("aria-expanded", "true")
          let menuOpenedTopLayer = try await menuA.evaluate(
            "el => typeof el.showPopover !== 'function' || el.matches(':popover-open')").bool == true
          #expect(menuOpenedTopLayer, "[⋯] menu must open in the top layer before replacement")

          // Hold fetch #1 on Page A so it captures the older pre-mutation server snapshot.
          _ = try await pageA.evaluate("""
            (() => {
              window.__holdNextThreadFetch = true;
              document.dispatchEvent(new Event('visibilitychange'));
              return true;
            })()
            """, as: Bool.self)
          let fetch1Held = try await pageA.evaluate("""
            (async () => {
              for (let i = 0; i < 80 && window.__heldThreadFetches.length < 1; i++) {
                await new Promise(r => setTimeout(r, 50));
              }
              return window.__heldThreadFetches.length === 1;
            })()
            """, as: Bool.self)
          #expect(fetch1Held, "Delayed older thread snapshot fetch #1 must be held")

          // 2. Page B (admin): discard discardTarget and correct editTarget to instance 2.
          try await discardB.locator(".reactions-actions-trigger").click()
          try await discardB.locator(".locution-discard").click()
          try await expect(discardB.locator(".locution-discard-dialog:modal")).toHaveCount(1)
          try await discardB.locator(".locution-discard-dialog .dialog-primary-button button").click()
          try await expect(discardB.locator(".locution-discarded-note"), timeout: .seconds(15)).toBeVisible()
          try await expect(pageB.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
          try await expect(editB.locator(".reaction-picker-trigger")).toHaveAttribute("data-picker-bound", "true")

          try await editB.locator(".reactions-actions-trigger").click()
          try await editB.locator(".locution-edit-button").click()
          try await editB.locator("#edit-locution-\(editTargetID)-body").fill("Updated transcription check (instance 2).")
          try await editB.locator(".locution-edit-form button[type='submit']").click()
          try await expect(editB.locator(".locution-pages-nav"), timeout: .seconds(15)).toHaveAttribute("data-count", "2")
          try await expect(editB.locator(".locution-page:not([hidden]) .locution-body-rendered"))
            .toHaveText("Updated transcription check (instance 2).")
          try await expect(pageB.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
          try await expect(editB.locator(".reaction-picker-trigger")).toHaveAttribute("data-picker-bound", "true")

          // 3. Page A: trigger a refresh while older fetch #1 is still held, then release
          //    delayed older fetch #1 so the coalesced latest fetch #2 settles after it.
          let serialized = try await pageA.evaluate("""
            (() => {
              document.dispatchEvent(new Event('visibilitychange'));
              return window.__threadFetchCount === 1;
            })()
            """, as: Bool.self)
          #expect(serialized, "Second refresh must wait behind in-flight fetch #1")
          _ = try await pageA.evaluate("window.__releaseHeldThreadFetch(0)", as: Bool.self)
          let bothSettled = try await pageA.evaluate("""
            (async () => {
              for (let i = 0; i < 100 && window.__threadFetchDone < 2; i++) {
                await new Promise(r => setTimeout(r, 50));
              }
              return window.__threadFetchDone === 2;
            })()
            """, as: Bool.self)
          #expect(bothSettled, "Delayed older response and coalesced latest refresh must both finish")

          // Verify latest instance, single footer, closed popover, stripped permissions, and reaction preservation.
          try await expect(editA.locator(".locution-pages-nav")).toHaveAttribute("data-count", "2")
          try await expect(editA.locator(".locution-pages-nav .page-box")).toHaveValue("2")
          try await expect(editA.locator(".locution-page:not([hidden]) .locution-body-rendered"))
            .toHaveText("Updated transcription check (instance 2).")
          try await expect(thumbsA).toHaveAttribute("data-reacted", "true")
          try await expect(thumbsA.locator(".reactions-count")).toHaveText("1")

          try await expect(discardA.locator(".locution-body")).toHaveAttribute("data-withheld", "true")
          try await expect(discardA.locator(".locution-body-rendered")).toHaveText("[discarded]")
          try await expect(discardA.locator(".reaction-picker-view")).toHaveCount(0)
          try await expect(discardA.locator(".locution-markdown-toggle")).toHaveCount(0)
          try await expect(discardA.locator(".reactions-actions")).toHaveCount(0)
          try await expect(discardA.locator(".locution-reply-button")).toHaveCount(0)
          try await expect(discardA.locator(".locution-edit-button")).toHaveCount(0)
          try await expect(discardA.locator(".locution-discard")).toHaveCount(0)

          try await expect(discardA.locator(".locution-footer")).toHaveCount(1)
          try await expect(discardA.locator(".locution-footer > .reactions-view")).toHaveCount(1)
          try await expect(editA.locator(".locution-footer")).toHaveCount(1)
          try await expect(editA.locator(".locution-footer > .reactions-view")).toHaveCount(1)

          let noOrphanedPopovers = try await pageA.evaluate("""
            (() => {
              const openMenus = [...document.querySelectorAll('.reactions-actions-menu')]
                .filter(el => el.dataset.open === 'true' || (typeof el.matches === 'function' && el.matches(':popover-open')));
              return openMenus.length === 0;
            })()
            """, as: Bool.self)
          #expect(noOrphanedPopovers, "No orphaned [⋯] popover may survive replacement")

          // 4. Second round: verify scroll position and logical focus are preserved across
          //    another delayed-older-response refresh (instance 2 -> instance 3).
          let scrollBefore = try await pageA.evaluate("""
            (() => {
              document.body.style.paddingBlockEnd = '1200px';
              window.scrollTo(0, 240);
              document.getElementById('thread-locution-body').focus({ preventScroll: true });
              window.__holdNextThreadFetch = true;
              document.dispatchEvent(new Event('visibilitychange'));
              return window.scrollY;
            })()
            """, as: Double.self)
          let fetch3Held = try await pageA.evaluate("""
            (async () => {
              for (let i = 0; i < 80 && window.__heldThreadFetches.length < 2; i++) {
                await new Promise(r => setTimeout(r, 50));
              }
              return window.__heldThreadFetches.length === 2;
            })()
            """, as: Bool.self)
          #expect(fetch3Held, "Delayed instance-2 snapshot fetch #3 must be held")

          try await editB.locator(".reactions-actions-trigger").click()
          try await editB.locator(".locution-edit-button").click()
          try await editB.locator("#edit-locution-\(editTargetID)-body").fill("Final transcription check (instance 3).")
          try await editB.locator(".locution-edit-form button[type='submit']").click()
          try await expect(editB.locator(".locution-pages-nav"), timeout: .seconds(15)).toHaveAttribute("data-count", "3")
          try await expect(editB.locator(".locution-page:not([hidden]) .locution-body-rendered"))
            .toHaveText("Final transcription check (instance 3).")

          _ = try await pageA.evaluate("""
            (() => {
              document.dispatchEvent(new Event('visibilitychange'));
              window.__releaseHeldThreadFetch(1);
              return true;
            })()
            """, as: Bool.self)
          let round2Settled = try await pageA.evaluate("""
            (async () => {
              for (let i = 0; i < 100 && window.__threadFetchDone < 4; i++) {
                await new Promise(r => setTimeout(r, 50));
              }
              return window.__threadFetchDone === 4;
            })()
            """, as: Bool.self)
          #expect(round2Settled, "Coalesced instance-3 refresh must settle after delayed instance-2 response")

          try await expect(editA.locator(".locution-pages-nav")).toHaveAttribute("data-count", "3")
          try await expect(editA.locator(".locution-pages-nav .page-box")).toHaveValue("3")
          try await expect(editA.locator(".locution-page:not([hidden]) .locution-body-rendered"))
            .toHaveText("Final transcription check (instance 3).")

          struct FocusAndScroll: Decodable {
            let activeID: String
            let scrollY: Double
            let uniqueTimeline: Bool
          }
          let preserved = try await pageA.evaluate("""
            (() => {
              const ids = [...document.querySelectorAll('.thread-timeline > *')]
                .map(el => el.id).filter(Boolean);
              return {
                activeID: document.activeElement?.id ?? '',
                scrollY: window.scrollY,
                uniqueTimeline: ids.length > 0 && ids.length === new Set(ids).size,
              };
            })()
            """, as: FocusAndScroll.self)
          #expect(preserved.activeID == "thread-locution-body", "Logical focus must survive live thread refresh: \(preserved.activeID)")
          #expect(abs(preserved.scrollY - scrollBefore) <= 2, "Scroll position must survive live thread refresh: \(scrollBefore) -> \(preserved.scrollY)")
          #expect(preserved.uniqueTimeline, "Timeline must have zero duplicate entry IDs after multi-round refreshes")

          // 5. Post-refresh reaction click must still produce exactly one request (no duplicate listeners).
          try await editA.locator(".reaction-picker-trigger").click()
          try await Self.emojiChoice(editA, "❤️").click()
          let heartA = editA.locator(".reactions-reaction").filter(hasText: "❤️")
          try await expect(heartA).toHaveAttribute("data-reacted", "true")
          try await expect(heartA.locator(".reactions-count")).toHaveText("1")
          let postsAfterSecondClick = try await pageA.evaluate("window.__reactPostCount", as: Int.self)
          #expect(postsAfterSecondClick == 2, "Post-refresh reaction click must send exactly one additional POST, got \(postsAfterSecondClick)")

          try await pageA.expectNoErrors()
          try await pageB.expectNoErrors()
        }
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try? await other.remove()
      try? await reader.remove()
      try await admin.remove(after: error)
    }
    removeLocutions()
    scratch.remove()
    try await other.remove()
    try await reader.remove()
    try await admin.remove()
  }
}
