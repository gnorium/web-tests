import Foundation
import Testing
import WebTests

/// A first pass's new sentiment as gnorium submits it (server 0174
/// `SentimentsArePending`, user 2026-10-20): a bibliographic antiphon of a
/// scratch work and its page session (page "1"), and from that session a
/// lexicographic figurant and its pending overture holding one sentiment
/// of its own, no record yet. Owned by the test's account; every row by its
/// own id, removed in the order the foreign keys allow—what a Permit of
/// the overture made (the record, its lemma, its postulated version)
/// included. The figurant is soft-discarded, as the site discards one.
struct ScratchFirstPass {
  let work: ScratchWork
  let antiphonID: String
  /// The page session's row: an instance of its nocturne.
  let instanceID: String
  /// The nocturne the session is an instance of (a Pedigree names it).
  let nocturneID: String
  let figurantID: String
  let overtureID: String
  let sentimentID: String
  /// The word: a unique English noun.
  let title: String
  let owner: String

  /// `frameLabel`: the committed `explication_frames.label` seeded for a passed
  /// explication (default `"1"`, nil to omit the linked frame row; ignored when
  /// `failed` is true because a failed explication stopped before saving its frame).
  init(owner: TestAdmin, failed: Bool = false, frameLabel: String? = "1") throws {
    let createdWork = try ScratchWork(owner: owner)
    let createdAntiphonID = UUID().uuidString
    let createdInstanceID = UUID().uuidString
    let createdFigurantID = UUID().uuidString
    let createdOvertureID = UUID().uuidString
    let createdSentimentID = UUID().uuidString
    let submission = UUID().uuidString
    let createdTitle = "webtestsfirstpass\(createdAntiphonID.prefix(8).lowercased())"
    var insertedOwnRows = false
    let queriedNocturneID: String
    do {
      let user = try owner.column("id")
      let form = #"{"title":"\#(createdTitle)","languageCode":"eng","class":"noun","origin":{"etymons":[],"citations":[],"derivation":""}}"#
      let frameInsert: String
      if !failed, let label = frameLabel {
        let escapedLabel = label.replacingOccurrences(of: "'", with: "''")
        frameInsert = """
          INSERT INTO explication_frames (bibliographic_explication_nocturne_instance_id, label, tei)
            VALUES ('\(createdInstanceID)', '\(escapedLabel)', '<TEI><text><body><p>A scratch frame.</p></body></text></TEI>');
          """
      } else {
        frameInsert = ""
      }
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status)
          VALUES ('\(createdAntiphonID)', '\(createdWork.madrigalID)', '\(user)', '[]', 'submitted');
        INSERT INTO bibliographic_explication_nocturnes (id, bibliographic_antiphon_id, submission_id, process, frame, instance_count)
         VALUES (md5('head:' || ('\(createdAntiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, '\(createdAntiphonID)', (SELECT batch_id FROM bibliographic_overtures WHERE id = '\(createdWork.overtureID)'), 'explication', '1', 1)
         ON CONFLICT (id) DO UPDATE SET instance_count = bibliographic_explication_nocturnes.instance_count + 1;
        INSERT INTO bibliographic_explication_nocturne_instances (id, nocturne_id, instance, provider, model, result, nocturne_batch_id, duration_ms, created_at)
        VALUES ('\(createdInstanceID)', md5('head:' || ('\(createdAntiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, 1, 'DeepSeek', 'deepseek-flash', '\(failed ? "failed" : "passed")', gen_random_uuid(), 1200, now());
        \(frameInsert)
        INSERT INTO submissions (id, user_id) VALUES ('\(submission)', '\(user)');
        INSERT INTO lexicographic_figurants (id, batch_id, language, order_in_batch, processing_status,
          title_form_json, anchors_json, explication_nocturne_instance_id, created_at)
          VALUES ('\(createdFigurantID)', '\(submission)', 'eng', 0, 'pending', '\(form)', '[]', '\(createdInstanceID)', now());
        INSERT INTO lexicographic_overtures (id, lexicographic_figurant_id, title_form_json, anchors_json, created_at)
          VALUES ('\(createdOvertureID)', '\(createdFigurantID)', '\(form)', '[]', now());
        INSERT INTO sentiment_inventories (language_code, lemma, class, version) VALUES ('eng', '\(createdTitle)', 'noun', 1);
        INSERT INTO sentiments (uuid, lexicographic_overture_id, language_code, lemma, class, inventory_version,
          value_text, value_key, provisional)
          VALUES ('\(createdSentimentID)', '\(createdOvertureID)', 'eng', '\(createdTitle)', 'noun', 1,
            'A scratch sense of the web tests.', 'a scratch sense of the web tests', true);
        COMMIT;
        """)
      insertedOwnRows = true
      queriedNocturneID = try TestAdmin.query(
        "SELECT upper(nocturne_id::text) FROM bibliographic_explication_nocturne_instances WHERE id = '\(createdInstanceID)';")
    } catch {
      do {
        try ScratchCleanup.run { cleanup in
          if insertedOwnRows {
            cleanup.step("ScratchFirstPass \(createdOvertureID)") {
              try Self.deleteOwnRows(
                overtureID: createdOvertureID, sentimentID: createdSentimentID, title: createdTitle,
                figurantID: createdFigurantID, owner: owner.username, instanceID: createdInstanceID,
                antiphonID: createdAntiphonID)
            }
          }
          cleanup.step("ScratchFirstPass.work \(createdWork.recordID)") {
            try createdWork.removeThrowing()
          }
        }
      } catch let cleanupError {
        throw WebTestError(
          "\(error)\n…and rolling back ScratchFirstPass after init failure failed too: \(cleanupError)"
        )
      }
      throw error
    }
    self.owner = owner.username
    work = createdWork
    antiphonID = createdAntiphonID
    instanceID = createdInstanceID
    nocturneID = queriedNocturneID
    figurantID = createdFigurantID
    overtureID = createdOvertureID
    sentimentID = createdSentimentID
    title = createdTitle
  }

  /// The record a Permit made, by its title; "" while there is none.
  func recordID() throws -> String {
    try TestAdmin.query("SELECT coalesce(upper(max(id::text)), '') FROM lexico_records WHERE title = '\(title)';")
  }

  private static func deleteOwnRows(
    overtureID: String, sentimentID: String, title: String, figurantID: String, owner: String,
    instanceID: String, antiphonID: String
  ) throws {
    let record = try TestAdmin.query(
      "SELECT coalesce(upper(max(id::text)), '') FROM lexico_records WHERE title = '\(title)';")
    let records = record.isEmpty ? "" : """
      DELETE FROM url_histories WHERE entity_id = '\(record)';
      DELETE FROM lexico_records WHERE id = '\(record)';
      """
    _ = try TestAdmin.query(
      """
      BEGIN;
      DELETE FROM lexico_record_vignettes WHERE lexicographic_overture_id = '\(overtureID)';
      DELETE FROM sentiments WHERE uuid = '\(sentimentID)';
      DELETE FROM sentiment_inventories WHERE language_code = 'eng' AND lemma = '\(title)' AND class = 'noun';
      \(records)
      DELETE FROM lemmas WHERE citation_form = '\(title)';
      DELETE FROM locutions WHERE locutable_type = 'lexicographic_overture' AND locutable_id = '\(overtureID)';
      DELETE FROM lexicographic_overtures WHERE id = '\(overtureID)';
      UPDATE lexicographic_figurants SET discarded_at = now(), discarded_by = '\(owner)'
        WHERE id = '\(figurantID)' AND discarded_at IS NULL;
      \(SessionTrace.delete(table: "bibliographic_explication_nocturne_instances", where: "id='\(instanceID)'"))
      DELETE FROM explication_frames WHERE bibliographic_explication_nocturne_instance_id = '\(instanceID)';
      DELETE FROM bibliographic_explication_nocturnes WHERE id IN (SELECT nocturne_id FROM bibliographic_explication_nocturne_instances WHERE id = '\(instanceID)');
      DELETE FROM bibliographic_antiphons WHERE id = '\(antiphonID)';
      COMMIT;
      """)
  }

  func removeThrowing() throws {
    try ScratchCleanup.run { cleanup in
      cleanup.step("ScratchFirstPass \(overtureID)") {
        try Self.deleteOwnRows(
          overtureID: overtureID, sentimentID: sentimentID, title: title, figurantID: figurantID,
          owner: owner, instanceID: instanceID, antiphonID: antiphonID)
      }
      cleanup.step("ScratchFirstPass.work \(work.recordID)") {
        try work.removeThrowing()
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

extension ScratchFirstPass {
  /// A new submission with a form derived from the actual scalar selection.
  /// Exercise the same pending page on an empty test database as on a seeded one.
  static func withSubmittedForm(failed: Bool = false, _ check: (ScratchFirstPass) async throws -> Void) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    try await withTestAdmin(baseURL: gnorium.baseURL) { admin in
      let pass = try ScratchFirstPass(owner: admin, failed: failed)
      defer { pass.remove() }
      let content = """
        {"value":"<sense><def>A scratch sense of the web tests.</def></sense>",
        "usage":{"register":[],"region":[],"grammar":[],"domain":[]},
        "quotes":[{"text":"A worde here.","image":"https://example.org/iiif/scratch",
        "readingID":"\(pass.instanceID)","wordID":"w1","words":["w1"],"highlights":[[2,7]]}]}
        """
      _ = try TestAdmin.query(
        """
        BEGIN;
        UPDATE lexicographic_figurants SET sentiment_json = '\(content)', sentiment_uuid = '\(pass.sentimentID)'
          WHERE id = '\(pass.figurantID)';
        UPDATE lexicographic_overtures SET sentiment_json = '\(content)', sentiment_uuid = '\(pass.sentimentID)'
          WHERE id = '\(pass.overtureID)';
        COMMIT;
        """)
      try await check(pass)
    }
  }
}
