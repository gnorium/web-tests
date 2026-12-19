import Foundation

/// A lexico-record with one explicated version whose vignette holds a
/// branch sentiment and a leaf under it, owned by the test's account: the
/// record's own reference (beside its title, in its closed Metadata) and the
/// leaf's (beside its description, in its row's heading). Every row by its own
/// id, removed in the order the foreign keys allow—except its submission and
/// Figurant, which are submitted input and frozen, so they stay. Its
/// overture is committed, its antiphon submitted, and the madrigal that
/// antiphon made permitted. With a `distinction`,
/// the leaf's TEI holds it as its `<note type="usage" subtype="distinction">`
/// (a `{branch}` in it a `<ptr>` to the branch). With an `anchor` (a
/// testament's record, version and page, and the quote's passage and
/// word there), the leaf is attested by a quote in that testament.
struct ScratchWord {
  /// Its overture's, its madrigal's and its version's ids.
  let overtureID: String
  let madrigalID: String
  let versionID: String
  /// The scratch record's title.
  let title: String
  let path: String
  /// Its record's id.
  let recordID: String
  /// Its sentiments' UUIDs (design-notes/node-uuids.md), each its own, as
  /// the server gives them: the branch sense `s-1` and its leaf `s-1-1`.
  /// Every stored reference and row anchor names a sentiment by these.
  let branch: String
  let leaf: String
  private let ids: [String: String]

  /// Where a quote is in a testament: its record, version and page
  /// (image service, and its place among the version's pages), and its word
  /// by line and place in the line, with its surface, as the quotes service
  /// counts the page.
  struct Anchor {
    let recordID: String
    let versionID: String
    let imageID: String
    let page: Int
    let line: Int
    let word: Int
    let surface: String
    let forms: [[String]]?
    let following: [Anchor]
    init(
      recordID: String, versionID: String, imageID: String, page: Int,
      line: Int, word: Int, surface: String, forms: [[String]]? = nil, following: [Anchor] = []
    ) {
      self.recordID = recordID
      self.versionID = versionID
      self.imageID = imageID
      self.page = page
      self.line = line
      self.word = word
      self.surface = surface
      self.forms = forms
      self.following = following
    }
  }

  /// `language` is the record's (ISO 639-3): English unless named.
  /// `pending` leaves its madrigal awaiting its verdict (pending, as its
  /// explication makes it, not yet permitted), as a Revise page needs it.
  /// `title` names the word (a unique one by default; a title in another
  /// script with its `romanizedTitle`, as explication writes one).
  init(
    owner: TestAdmin, distinction: String? = nil, anchor: Anchor? = nil, language: String = "eng",
    pending: Bool = false, title: String? = nil, romanizedTitle: String? = nil, depth: Int = 2
  ) throws {
    let user = try owner.column("id")
    var ids: [String: String] = [:]
    for name in ["submission", "figurant", "overture", "antiphon", "madrigal", "lemma", "record", "version"] {
      ids[name] = UUID().uuidString
    }
    overtureID = ids["overture"]!
    madrigalID = ids["madrigal"]!
    versionID = ids["version"]!
    self.ids = ids
    recordID = ids["record"]!
    branch = UUID().uuidString
    leaf = UUID().uuidString
    let title = title ?? "webtestsword\(ids["record"]!.prefix(8).lowercased())"
    self.title = title
    path = "/lexico-records/\(language)/\(title)/noun"
    // The title form's romanized title, as explication writes it.
    let romanized = romanizedTitle.map { #","romanizedTitle":"\#($0)""# } ?? ""
    let note = distinction.map {
      #"<note type=\"usage\" subtype=\"distinction\">"#
        + $0.replacingOccurrences(of: "{branch}", with: ##"<ptr target=\"#s-1\"/>"##) + "</note>"
    } ?? ""
    let quotes = try anchor.map { a -> (String, String, String) in
      func sentence(_ pick: Anchor) -> [String: Any] {
        let at: [String: Any] = ["line": pick.line, "surface": pick.surface, "word": pick.word]
        return ["imageID": pick.imageID, "page": pick.page, "start": at, "end": at]
      }
      var value = sentence(a)
      value["id"] = "u-1"
      value["biblioRecordID"] = a.recordID
      value["versionID"] = a.versionID
      value["forms"] = a.forms
      if !a.following.isEmpty { value["following"] = a.following.map(sentence) }
      let json = try JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys, .withoutEscapingSlashes])
      return (
        String(decoding: json, as: UTF8.self),
        #"["u-1"]"#,
        #","chronology":[{"testamentTitle":"Web tests testament","text":"The scratch word stood in a sentence.","quoteID":"u-1","year":1901,"yearEnd":1901}]"#)
    } ?? ("[]", "[]", "")
    // Branches between the branch sense and the leaf, where the tree is
    // deeper than two (`depth`, up to five levels): s-1-1, s-1-1-1…
    var middle = ""
    var parentID = "s-1"
    for level in 1..<max(max(depth, 2) - 1, 1) {
      let id = parentID + "-1"
      middle += #"{"id":"\#(id)","uuid":"\#(UUID().uuidString)","isLeaf":false,"label":"A branch sense.","usage":{"domain":[],"grammar":[],"region":[],"register":[]},"parentID":"\#(parentID)","position":0,"quoteIDs":[],"rank":\#(level),"relations":[],"selectionRunID":"run","tei":"<sense><def>A branch sense.</def></sense>"},"#
      parentID = id
    }
    let leafID = parentID + "-1"
    let leafParent = parentID
    let vignette = """
      {"lemmaForm":{"title":"\(title)"\(romanized),"languageCode":"\(language)","origin":{"citations":[],"derivation":"","etymons":[]},\
      "class":"noun","sources":[{"locator":"s.v.","title":"Web tests dictionary","url":"https://dictionary.example.org/web-tests"}]},"quotes":\(quotes.0),"selectionRunIDs":["run"]\(quotes.2),"senses":[\
      {"id":"s-1","uuid":"\(branch)","isLeaf":false,"label":"A branch sense.","usage":{"domain":[],"grammar":[],"region":[],"register":[]},\
      "position":0,"quoteIDs":[],"rank":0,"relations":[],"selectionRunID":"run","tei":"<sense><def>A branch sense.</def></sense>"},\
      \(middle)\
      {"id":"\(leafID)","uuid":"\(leaf)","isLeaf":true,"label":"A leaf sense.","usage":{"domain":[],"grammar":[],"region":[],"register":[]},\
      "parentID":"\(leafParent)","position":0,"quoteIDs":\(quotes.1),"rank":\(max(depth, 2) - 1),"relations":[],"selectionRunID":"run",\
      "sources":[{"locator":"sense 2","title":"Web tests senses","url":"https://senses.example.org/web-tests"}],\
      "tei":"<sense><def>A leaf sense.</def>\(note)</sense>"}]}
      """
    // Its title form as the Submit Sentiment form writes one: a submitted
    // Figurant is frozen and stays, so it must be one the Figurants list can
    // read (an empty form fails the whole list).
    let titleForm = #"{"title":"\#(title)"\#(romanized),"languageCode":"\#(language)","class":"noun","origin":{"etymons":[],"citations":[],"derivation":""}}"#
    let asciiForm = romanizedTitle ?? title
    let romanizedColumn = romanizedTitle.map { "'\($0)'" } ?? "NULL"
    _ = try TestAdmin.query(
      """
      BEGIN;
      INSERT INTO submissions (id, user_id) VALUES ('\(ids["submission"]!)', '\(user)');
      INSERT INTO lemmas (id, citation_form, ascii_form, searchable_form, language_id, homograph_number, created_at, updated_at)
        VALUES ('\(ids["lemma"]!)', '\(title)', '\(asciiForm)', '\(asciiForm)', (SELECT id FROM languages WHERE iso639_3 = '\(language)'), 1, now(), now());
      INSERT INTO lexico_records (id, lemma_id, title, language_code, version, class, romanized_title, created_at, updated_at)
        VALUES ('\(ids["record"]!)', '\(ids["lemma"]!)', '\(title)', '\(language)', 1, 'noun', \(romanizedColumn), now(), now());
      INSERT INTO lexicographic_figurants (id, batch_id, language, title_form_json, anchors_json)
        VALUES ('\(ids["figurant"]!)', '\(ids["submission"]!)', '\(language)', '\(titleForm)', '[]');
      INSERT INTO lexicographic_overtures (id, lexicographic_figurant_id, title_form_json, anchors_json, committed_by_user_id, committed_at, created_at)
        VALUES ('\(ids["overture"]!)', '\(ids["figurant"]!)', '\(titleForm)', '[]', '\(user)', now(), now());
      INSERT INTO lexicographic_antiphons (id, lexicographic_figurant_id, lexicographic_overture_id, requested_by_user_id, processing_status, language, sentence, title_form_json, created_at, updated_at)
        VALUES ('\(ids["antiphon"]!)', '\(ids["figurant"]!)', '\(ids["overture"]!)', '\(user)', 'submitted', '\(language)', '\(title)', '\(titleForm)', now(), now());
      INSERT INTO lexicographic_madrigals (id, lexicographic_antiphon_id, lexico_record_id, proposed_content_json, processing_status, permitted_by_user_id, permitted_at, created_at, updated_at)
        VALUES ('\(ids["madrigal"]!)', '\(ids["antiphon"]!)', '\(ids["record"]!)', '{"record":\(vignette),"homographFlags":[],"evidenceRequests":[],"reasoning":"Web tests."}', \(pending ? "'pending', NULL, NULL" : "'permitted', '\(user)', now()"), now(), now());
      INSERT INTO lexico_record_vignettes (id, lexico_record_id, lexicographic_madrigal_id, status, record_json, created_at)
        VALUES ('\(ids["version"]!)', '\(ids["record"]!)', '\(ids["madrigal"]!)', 1, '\(vignette)', now());
      COMMIT;
      """)
  }

  func remove() {
    _ = try? TestAdmin.query(
      """
      BEGIN;
      DELETE FROM lexico_record_vignettes WHERE id = '\(ids["version"]!)';
      DELETE FROM lexicographic_madrigals WHERE id = '\(ids["madrigal"]!)';
      DELETE FROM lexicographic_antiphons WHERE id = '\(ids["antiphon"]!)';
      DELETE FROM lexicographic_overtures WHERE id = '\(ids["overture"]!)';
      DELETE FROM url_histories WHERE entity_id = '\(ids["record"]!)';
      DELETE FROM lexico_records WHERE id = '\(ids["record"]!)';
      DELETE FROM lemmas WHERE id = '\(ids["lemma"]!)';
      COMMIT;
      """)
  }
}
