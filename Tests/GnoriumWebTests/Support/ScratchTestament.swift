import Foundation
import Testing
import WebTests

/// A scratch work's testament: its text (`tei`) as a permitted version, a
/// madrigal's, owned by the test's account, so a quote can be anchored
/// in it and read there. Every row by its own id, removed before the work.
struct ScratchTestament {
  let reading: ScratchReading
  let versionID: String

  init(owner: TestAdmin, tei: String, sourceURL: String = "https://example.org/web-tests") throws {
    let createdReading = try ScratchReading(owner: owner, tei: tei, sourceURL: sourceURL)
    let createdVersionID = UUID().uuidString
    do {
      let user = try owner.column("id")
      let work = createdReading.work
      _ = try TestAdmin.query(
        """
        BEGIN;
        UPDATE bibliographic_madrigals SET processing_status = 'permitted', permitted_by_user_id = '\(user)', permitted_at = now()
          WHERE id = '\(createdReading.madrigalID)';
        INSERT INTO biblio_record_vignettes (id, biblio_record_id, bibliographic_madrigal_id, metadata_json, shape_json, status, created_at)
          SELECT '\(createdVersionID)', biblio_record_id, '\(createdReading.madrigalID)', metadata_json, shape_json, 1, now()
          FROM biblio_record_vignettes WHERE id = '\(work.versionID)';
        COMMIT;
        """)
    } catch {
      do {
        try createdReading.removeThrowing()
      } catch let cleanupError {
        throw WebTestError(
          "\(error)\n…and removing ScratchReading \(createdReading.madrigalID) after ScratchTestament init failure failed too: \(cleanupError)"
        )
      }
      throw error
    }
    reading = createdReading
    versionID = createdVersionID
  }

  func removeThrowing() throws {
    try ScratchCleanup.run { cleanup in
      cleanup.step("ScratchTestament \(versionID)") {
        _ = try TestAdmin.query("DELETE FROM biblio_record_vignettes WHERE id = '\(versionID)';")
      }
      cleanup.step("ScratchTestament.reading \(reading.madrigalID)") {
        try reading.removeThrowing()
      }
    }
  }

  func remove(sourceLocation: SourceLocation = #_sourceLocation) {
    do {
      try removeThrowing()
    } catch {
      Issue.record(Comment(rawValue: "\(error)"), sourceLocation: sourceLocation)
    }
  }
}
