import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A call to gnorium submits figurants and palinodes (user, 2026-11-02):
/// each submission is a line in the call's thread, in the thread's own
/// event words, bylined by gnorium: "gnorium submitted figurant {id}
/// and fashioned overture {id}", each id linked to its page (a lexico-record's
/// amendment's overture to its own). The submissions are seeded as their
/// rows (`arbitration_submissions`); no model or provider is called.
@Suite("Arbitration submissions")
struct ArbitrationSubmissionsTests {
  @Test(arguments: [BrowserEngine.chrome])
  func eachSubmissionIsALineInTheCallsThread(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let reading = try ScratchReading(
      owner: admin,
      tei: #"<TEI xmlns="http://www.tei-c.org/ns/1.0"><teiHeader><fileDesc><titleStmt><title>t</title></titleStmt></fileDesc></teiHeader><text><body><pb n="1"/><p>Submitted from a call.</p></body></text></TEI>"#)
    let object = reading.madrigalID
    let figurant = UUID(), overture = UUID(), palinode = UUID(), amendment = UUID()
    func remove() {
      _ = try? TestAdmin.query("DELETE FROM arbitration_submissions WHERE locutable_id = '\(object)';")
      reading.remove()
    }
    do {
      func row(_ submitted: String, _ kind: String, _ id: UUID, _ type: String, _ created: UUID, _ at: String) -> String {
        """
        INSERT INTO arbitration_submissions (id, locution_id, arbitration_session_id, locutable_type, locutable_id, submitted,
          kind, submitted_id, created_type, created_id, submitted_at)
          VALUES ('\(UUID().uuidString)', '\(UUID().uuidString)', '\(UUID().uuidString)',
            'bibliographic_madrigal', '\(object)', '\(submitted)', '\(kind)', '\(id.uuidString)', '\(type)',
            '\(created.uuidString)', \(at));
        """
      }
      _ = try TestAdmin.query(
        "BEGIN;\n" + row("figurant", "bibliographic", figurant, "bibliographicOverture", overture, "now() - interval '2 minutes'")
          + row("palinode", "lexicographic", palinode, "lexicographicOverture", amendment, "now() - interval '1 minute'")
          + "\nCOMMIT;")
      try await withPage(engine, gnorium, cookies: [admin.cookie]) { page in
        try await page.openHydrated(reading.path)
        let submitted = page.locator(".thread-event-line")
          .filter(hasText: "submitted figurant \(figurant.uuidString) and fashioned overture \(overture.uuidString)")
        try await expect(submitted, timeout: .seconds(15)).toHaveCount(1)
        try await expect(submitted).toContainText("gnorium")
        try await expect(submitted.locator("a[href='/mission-control/figurants/bibliographic/\(figurant.uuidString)']"))
          .toHaveCount(1)
        try await expect(submitted.locator("a[href='/mission-control/overtures/bibliographic/\(overture.uuidString)']"))
          .toHaveCount(1)
        let amended = page.locator(".thread-event-line")
          .filter(hasText: "submitted palinode \(palinode.uuidString) and fashioned overture \(amendment.uuidString)")
        try await expect(amended).toHaveCount(1)
        try await expect(amended.locator("a[href='/mission-control/palinodes/lexicographic/\(palinode.uuidString)']"))
          .toHaveCount(1)
        try await expect(
          amended.locator("a[href='/mission-control/overtures/lexicographic/amendments/\(amendment.uuidString)']")
        ).toHaveCount(1)
        // In thread order: the figurant first, submitted first.
        let order = try await page.evaluate(
          "[...document.querySelectorAll('.thread-event-line')].map((l) => l.textContent).filter((t) => t.includes('submitted figurant') || t.includes('submitted palinode')).map((t) => t.includes('figurant') ? 'f' : 'p').join('')"
        ).string
        #expect(order == "fp", "thread order: \(String(describing: order))")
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
