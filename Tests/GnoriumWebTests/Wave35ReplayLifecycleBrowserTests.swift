import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Wave 35 `WP-35B` Chrome headless browser tests covering:
/// - `#2` [P1]: Switching instances on a multi-instance arbitration reply during an
///   active replay cancels the replay cleanly without wiping or injecting frames into
///   the newly selected instance.
/// - `#15` [P2]: Failing a replay SSE connection on frame 0 preserves the original
///   transcript, restores the session's non-running status, and keeps Replay enabled
///   so the viewer can immediately retry.
@Suite("Wave 35 replay lifecycle", .serialized)
struct Wave35ReplayLifecycleBrowserTests {
  static let sessions = "bibliographic_arbitration_sessions"

  @Test(arguments: [BrowserEngine.chrome])
  func switchingInstancesDuringReplayCancelsWithoutCorruptingTargetInstance(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try gnorium.requireEngine(engine)

    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }

    let madrigalID = scratch.madrigalID
    let callID = UUID().uuidString
    let session1ID = UUID().uuidString
    let session2ID = UUID().uuidString
    let replyID = UUID().uuidString

    func remove() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)' AND kind = 'reply';
        UPDATE locutions SET arbitration_session_id = NULL WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        \(SessionTrace.delete(table: Self.sessions, where: "locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)'"))
        DELETE FROM bibliographic_arbitration_sessions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        COMMIT;
        """)
      scratch.remove()
    }

    do {
      let adminID = try admin.column("id")
      let trace1: [[String: String]] = [
        ["type": "thinking", "content": "Instance one reasoning."],
        ["type": "text", "content": "Original instance one transcript."],
      ]
      let trace2: [[String: String]] = [
        ["type": "thinking", "content": "Instance two reasoning."],
        ["type": "text", "content": "Original instance two transcript."],
      ]
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(callID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  '@gnorium Compare both arbitration instances.', 'call', 'submitted',
                  'Compare both arbitration instances.', now() - interval '5 minutes');
        INSERT INTO bibliographic_arbitration_sessions (id, call_locution_id, locutable_type, locutable_id,
          instance, provider, model, result, duration_ms, committed_by_user_id, created_at, finished_at)
          VALUES ('\(session1ID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  1, 'deepseek', 'deepseek-flash', 'passed', 2000, '\(adminID)',
                  now() - interval '4 minutes', now() - interval '3 minutes'),
                 ('\(session2ID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  2, 'deepseek', 'deepseek-flash', 'passed', 4000, '\(adminID)',
                  now() - interval '2 minutes', now() - interval '1 minute');
        \(try SessionTrace.append(trace1, table: Self.sessions, id: session1ID))
        \(try SessionTrace.append(trace2, table: Self.sessions, id: session2ID))
        UPDATE locutions SET arbitration_session_id = '\(session2ID)' WHERE id = '\(callID)';
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, kind, arbitration_session_id, created_at)
          VALUES ('\(replyID)', 'bibliographic_madrigal', '\(madrigalID)',
                  (SELECT id FROM users WHERE username = 'gnorium'), '\(callID)', '', 'reply', '\(session2ID)',
                  now() - interval '1 minute');
        COMMIT;
        """)

      let replySelector = "#locution-\(replyID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.hash === '#wave35-replay-switch') {
            const RealEventSource = window.EventSource;
            window.__replayStreams = [];
            window.EventSource = class MockReplayEventSource {
              constructor(url, options) {
                if (!String(url).includes('replay=1')) return new RealEventSource(url, options);
                this.url = String(url);
                this.closed = false;
                this.handlers = {};
                window.__replayStreams.push(this);
                setTimeout(() => {
                  if (this.closed) return;
                  const session = document.querySelector('\(replySelector) .locution-page:not([hidden]) > .computorium-session-view')
                    ?? document.querySelector('\(replySelector) .computorium-session-view');
                  const image = session?.dataset.computoriumSessionImage ?? '';
                  this.emit('start', '{"replay":true,"process":"arbitration"}');
                  this.emit('chunk', JSON.stringify({ replay_at: '0', image, type: 'reset', text: '', reset: '1' }));
                  this.emit('chunk', JSON.stringify({ replay_at: '0', image, type: 'text', text: 'Instance two replay frame zero.' }));
                }, 0);
              }
              addEventListener(name, fn) { (this.handlers[name] ??= []).push(fn); }
              emit(name, data) { for (const fn of (this.handlers[name] ?? []).slice()) fn({ data }); }
              close() { this.closed = true; }
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "#wave35-replay-switch")
        let reply = page.locator(replySelector)
        if try await reply.getAttribute("data-collapsed") == "true" {
          try await reply.locator(".locution-collapse").click()
        }
        try await expect(reply).toHaveAttribute("data-collapsed", "false")
        try await expect(reply.locator(".locution-page"), timeout: .seconds(15)).toHaveCount(2)

        let page2 = reply.locator(".locution-page[data-page='2']")
        let page1 = reply.locator(".locution-page[data-page='1']")
        let session2 = reply.locator(".locution-page[data-page='2'] > .computorium-session-view")
        let session1 = reply.locator(".locution-page[data-page='1'] > .computorium-session-view")
        let pager = reply.locator(".locution-pages-nav")
        let seekBar = reply.locator(".playback-bar-view")
        let replayBtn = reply.locator(".replay-btn")

        try await expect(page2).toBeVisible()
        try await expect(session2).toContainText("Original instance two transcript.")
        try await expect(pager.locator(".page-box")).toHaveValue("2")

        // Start replay on instance 2 and wait for frame 0 to paint.
        _ = try await replayBtn.evaluate("el => el.click()")
        try await expect(seekBar, timeout: .seconds(10)).toBeVisible()
        try await expect(session2, timeout: .seconds(10)).toContainText("Instance two replay frame zero.")

        // Switch to instance 1 while replay is actively streaming on instance 2.
        try await pager.locator(".pagination-prev").click()
        try await expect(pager.locator(".page-box")).toHaveValue("1")
        try await expect(page1).toBeVisible()
        try await expect(page2).toBeHidden()
        try await expect(seekBar).toBeHidden()

        // Fire a stray late frame and done on the prior replay EventSource after switching.
        let closedBeforeLateEmit = try await page.evaluate("""
          (async () => {
            const stream = window.__replayStreams[0];
            const wasClosed = !!stream && stream.closed === true;
            if (stream) {
              const image = document.querySelector('\(replySelector) .computorium-session-view')?.dataset.computoriumSessionImage ?? '';
              stream.emit('chunk', JSON.stringify({ replay_at: '10', image, type: 'text', text: 'LEAKED_REPLAY_FRAME_FROM_INSTANCE_2' }));
              stream.emit('done', '{"status":"passed","error":"","message":"","replayed":"true"}');
            }
            await new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(r, 80))));
            return wasClosed;
          })()
          """, as: Bool.self)
        #expect(closedBeforeLateEmit, "Switching instances must immediately close the active replay EventSource")

        // Instance 1's transcript and status must remain completely intact.
        try await expect(session1).toContainText("Original instance one transcript.")
        try await expect(session1).not.toContainText("LEAKED_REPLAY_FRAME_FROM_INSTANCE_2")
        try await expect(session1).not.toContainText("Instance two replay frame zero.")
        try await expect(session1).toHaveAttribute("data-computorium-session-status", "succeeded")
        try await expect(replayBtn).toBeEnabled()
        try await expect(replayBtn).not.toHaveAttribute("aria-disabled", "true")

        // Switching back to instance 2 confirms its status was restored (not stuck on "running").
        try await pager.locator(".pagination-next").click()
        try await expect(pager.locator(".page-box")).toHaveValue("2")
        try await expect(session2).toHaveAttribute("data-computorium-session-status", "succeeded")
        try await expect(replayBtn).toBeEnabled()

        try await page.expectNoErrors()
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }

    remove()
    try await admin.remove()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func failedReplayOnFrameZeroPreservesTranscriptAndKeepsRetryEnabled(engine: BrowserEngine) async throws {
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

    func remove() {
      _ = try? TestAdmin.query("""
        BEGIN;
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)' AND kind = 'reply';
        UPDATE locutions SET arbitration_session_id = NULL WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        \(SessionTrace.delete(table: Self.sessions, where: "locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)'"))
        DELETE FROM bibliographic_arbitration_sessions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        DELETE FROM locutions WHERE locutable_type = 'bibliographic_madrigal' AND locutable_id = '\(madrigalID)';
        COMMIT;
        """)
      scratch.remove()
    }

    do {
      let adminID = try admin.column("id")
      let trace: [[String: String]] = [
        ["type": "thinking", "content": "Original reasoning before replay failure."],
        ["type": "text", "content": "Preserved original reply transcript."],
      ]
      _ = try TestAdmin.query("""
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(callID)', 'bibliographic_madrigal', '\(madrigalID)', '\(adminID)',
                  '@gnorium Check replay error recovery.', 'call', 'submitted',
                  'Check replay error recovery.', now() - interval '3 minutes');
        INSERT INTO bibliographic_arbitration_sessions (id, call_locution_id, locutable_type, locutable_id,
          instance, provider, model, result, duration_ms, committed_by_user_id, created_at, finished_at)
          VALUES ('\(sessionID)', '\(callID)', 'bibliographic_madrigal', '\(madrigalID)',
                  1, 'deepseek', 'deepseek-flash', 'passed', 2000, '\(adminID)',
                  now() - interval '2 minutes', now() - interval '1 minute');
        \(try SessionTrace.append(trace, table: Self.sessions, id: sessionID))
        UPDATE locutions SET arbitration_session_id = '\(sessionID)' WHERE id = '\(callID)';
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, kind, arbitration_session_id, created_at)
          VALUES ('\(replyID)', 'bibliographic_madrigal', '\(madrigalID)',
                  (SELECT id FROM users WHERE username = 'gnorium'), '\(callID)', '', 'reply', '\(sessionID)',
                  now() - interval '1 minute');
        COMMIT;
        """)

      let replySelector = "#locution-\(replyID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.addInitScript("""
          if (location.hash === '#wave35-replay-fail') {
            const RealEventSource = window.EventSource;
            window.__replayAttempts = 0;
            window.EventSource = class MockFailingReplayEventSource {
              constructor(url, options) {
                if (!String(url).includes('replay=1')) return new RealEventSource(url, options);
                this.url = String(url);
                this.closed = false;
                this.handlers = {};
                window.__replayAttempts += 1;
                const attempt = window.__replayAttempts;
                setTimeout(() => {
                  if (this.closed) return;
                  if (attempt === 1) {
                    // Immediate transport error before any replay frame arrives.
                    this.emit('error', '{"error":"Connection error"}');
                    return;
                  }
                  const session = document.querySelector('\(replySelector) .computorium-session-view');
                  const image = session?.dataset.computoriumSessionImage ?? '';
                  this.emit('start', '{"replay":true,"process":"arbitration"}');
                  this.emit('chunk', JSON.stringify({ replay_at: '0', image, type: 'reset', text: '', reset: '1' }));
                  this.emit('chunk', JSON.stringify({ replay_at: '0', image, type: 'text', text: 'Retried replay transcript.' }));
                  this.emit('chunk', JSON.stringify({ replay_at: '50', image, type: 'status', text: 'succeeded', message: '' }));
                  this.emit('done', '{"status":"passed","error":"","message":"","replayed":"true"}');
                }, 0);
              }
              addEventListener(name, fn) { (this.handlers[name] ??= []).push(fn); }
              emit(name, data) { for (const fn of (this.handlers[name] ?? []).slice()) fn({ data }); }
              close() { this.closed = true; }
            };
          }
          """)

        try await page.openHydrated(scratch.madrigalPath + "#wave35-replay-fail")
        let reply = page.locator(replySelector)
        if try await reply.getAttribute("data-collapsed") == "true" {
          try await reply.locator(".locution-collapse").click()
        }
        try await expect(reply).toHaveAttribute("data-collapsed", "false")

        let session = reply.locator(".computorium-session-view")
        let seekBar = reply.locator(".playback-bar-view")
        let replayBtn = reply.locator(".replay-btn")
        let failedAlert = session.locator(".computorium-session-failed-alert")

        try await expect(session, timeout: .seconds(15)).toContainText("Preserved original reply transcript.")
        try await expect(session).toHaveAttribute("data-computorium-session-status", "succeeded")
        try await expect(replayBtn).toBeEnabled()

        // Attempt 1 fails before any frame arrives: original transcript stays intact and Replay remains enabled.
        _ = try await replayBtn.evaluate("el => el.click()")
        try await expect(failedAlert, timeout: .seconds(10)).toBeVisible()
        try await expect(seekBar).toBeHidden()
        try await expect(session).toContainText("Preserved original reply transcript.")
        try await expect(session).toHaveAttribute("data-computorium-session-status", "succeeded")
        try await expect(replayBtn).toBeEnabled()
        try await expect(replayBtn).not.toHaveAttribute("aria-disabled", "true")

        // Attempt 2 succeeds on retry: clears failure alert and plays retried replay cleanly.
        _ = try await replayBtn.evaluate("el => el.click()")
        try await expect(session, timeout: .seconds(10)).toContainText("Retried replay transcript.")
        try await expect(failedAlert).toHaveCount(0)
        try await expect(session).toHaveAttribute("data-computorium-session-status", "succeeded")

        let attempts = try await page.evaluate("window.__replayAttempts", as: Int.self)
        #expect(attempts == 2, "Expected 2 replay attempts (initial failure + retry), got \(attempts)")

        try await page.expectNoErrors()
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }

    remove()
    try await admin.remove()
  }
}
