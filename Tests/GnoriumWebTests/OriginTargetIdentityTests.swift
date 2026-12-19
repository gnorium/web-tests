import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Origin target identity on revision pages", .serialized)
struct OriginTargetIdentityTests {
  @Test(arguments: [false, true])
  func retargetedNodesAreVisibleEvenWhenTheirLabelsMatch(unnamed: Bool) async throws {
    guard gnorium.engines.contains(.chrome) else { try Test.cancel("Chrome is not among the engines.") }
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let source = try ScratchWord(owner: admin)
    let submission = UUID().uuidString
    let figurant = UUID().uuidString
    let overture = UUID().uuidString
    let revision = UUID().uuidString
    let step = UUID().uuidString
    let label = unnamed ? "" : "A shared source label."
    func remove() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM revisions WHERE revisable_id = '\(overture)';
        DELETE FROM lexicographic_overtures WHERE id = '\(overture)';
        UPDATE lexicographic_figurants SET discarded_at = now(), discarded_by = '\(admin.username)'
          WHERE id = '\(figurant)' AND discarded_at IS NULL;
        COMMIT;
        """)
      source.remove()
    }
    func origin(_ node: String?) -> String {
      let target = node.map { #","node":"\#($0)""# } ?? ""
      return #"[{"id":"\#(step)","relations":["borrowed_from"],"record":"\#(source.recordID)"\#(target),"origins":[]}]"#
    }
    do {
      let user = try admin.column("id")
      let form = #"{"title":"webteststargetdiff","languageCode":"eng","class":"noun","origin":{"etymons":[],"citations":[],"derivation":""}}"#
      let before = origin(unnamed ? nil : source.branch)
      let after = origin(source.leaf)
      _ = try TestAdmin.query(
        """
        BEGIN;
        UPDATE lexico_record_vignettes SET record_json = jsonb_set(jsonb_set(jsonb_set(jsonb_set(record_json::jsonb,
          '{senses,0,label}', '"\(label)"'), '{senses,1,label}', '"\(label)"'),
          '{senses,0,tei}', '"<sense><def>\(label)</def></sense>"'),
          '{senses,1,tei}', '"<sense><def>\(label)</def></sense>"')::text
          WHERE id = '\(source.versionID)';
        INSERT INTO submissions (id, user_id) VALUES ('\(submission)', '\(user)');
        INSERT INTO lexicographic_figurants (id, batch_id, language, order_in_batch, processing_status,
          title_form_json, anchors_json, created_at)
          VALUES ('\(figurant)', '\(submission)', 'eng', 0, 'pending', '\(form)', '[]', now());
        INSERT INTO lexicographic_overtures (id, lexicographic_figurant_id, title_form_json, anchors_json, origins_json, created_at)
          VALUES ('\(overture)', '\(figurant)', '\(form)', '[]', '\(before)', now());
        INSERT INTO revisions (id, revisable_type, revisable_id, previous_content_json, content_json, status,
          requested_by_user_id, created_at)
          VALUES ('\(revision)', 'lexicographicOverture', '\(overture)',
            '{"titleForm":\(form),"origins":\(before)}', '{"titleForm":\(form),"origins":\(after)}', 'pending', '\(user)', now());
        COMMIT;
        """)
      try await withPage(.chrome, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated("/mission-control/overtures/lexicographic/\(overture)/revisions/\(revision)")
        let diff = page.locator(".origin-diff-view")
        try await diff.locator(".graph-dag-node[data-diff='modified']").first.click()
        let openModal = diff.locator("dialog.origin-diff-modal[open]")
        try await expect(openModal).toHaveCount(1)
        let changed = openModal.locator(".origin-diff-modal-body[data-origin-change='changed']")
        try await expect(changed).toHaveCount(1)
        let field = changed.locator(".origin-record-field-view .field-diff-view").last
        try await expect(field.locator("input[name$='-node']")).toHaveValue(source.leaf)
        try await expect(field.locator(".dropdown-trigger")).toContainText("1.1 \(unnamed ? "—" : label)")
        let fieldDiff = field.locator(".field-diff-diff")
        try await expect(fieldDiff).toContainText("Diff:")
        if unnamed {
          try await expect(changed.locator(".origin-record-field-view .diff-wrap-added")).toHaveCount(1)
          try await expect(fieldDiff).toContainText("1.1. —")
        } else {
          try await expect(changed.locator(".origin-record-field-view .diff-wrap-changed")).toHaveCount(1)
          try await expect(fieldDiff).toContainText("1. A shared source label.")
          try await expect(fieldDiff).toContainText("1.1. A shared source label.")
        }
        try await page.expectNoErrors()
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
