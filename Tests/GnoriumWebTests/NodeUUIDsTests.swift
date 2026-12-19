import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Every testament has its own UUID (user, 2026-10-12;
/// design-notes/node-uuids.md): a freshly made madrigal and its record read
/// their stored trees, and each testament's value box ends with an info
/// tooltip holding its whole UUID (user, 2026-11-03), its row named by it.
@Suite("Node UUIDs", .serialized)
struct NodeUUIDsTests {
  @Test(arguments: gnorium.engines)
  func aFreshMadrigalAndItsRecordShowTheirTestamentsUUIDs(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    defer { work.remove() }
    let shape = try TestAdmin.query(
      "SELECT shape_json FROM biblio_record_vignettes WHERE id = '\(work.versionID)';")
    let edition = try #require(
      shape.firstMatch(of: /"edition-[0-9A-F-]+":\{[^}]*"uuid":"([0-9A-F-]{36})"/).map { String($0.1) }, "\(shape)")
    try await withPage(engine, gnorium, viewport: Layout.desktop.viewport(for: engine), cookies: [admin.cookie]) { page in
      let madrigal = try await page.goto("/mission-control/madrigals/bibliographic/\(work.madrigalID)")
      #expect(madrigal.status == 200)
      let record = try await page.goto(work.path)
      #expect(record.status == 200)
      try await page.openHydrated(work.path)
      let row = page.locator("#record-row-\(edition)")
      try await expect(row).toHaveCount(1)
      let tip = page.locator(".record-node-view:has(#record-row-\(edition)) > .record-node-info-slot > .node-value-info, #record-row-\(edition) .node-value-box > .node-value-info").first
      let before = try await row.evaluate("(d) => d.open")
      try await tip.click()
      try await expect(page.locator(".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content"))
        .toHaveText(edition)
      // The tooltip is read, not opened: the row stays as it was.
      try await Task.sleep(for: .milliseconds(400))
      let after = try await row.evaluate("(d) => d.open")
      #expect(before == after)
    }
  }
}
