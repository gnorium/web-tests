import Foundation
import Testing
import WebTests
import WebTestsTesting

/// The Watchtower on the home page links each permitted record-vignette
/// figure to the records it shows, and that page's filter names the same status.
@Suite("Watchtower")
struct WatchtowerTests {
  /// The Watchtower's links into the public records.
  static let permitLinks = "a.live-figure-body[href*='-records?']"

  @Test(arguments: gnorium.engines)
  func permitLinksOpenMatchingFilters(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      let links = page.locator(Self.permitLinks)
      let count = try await links.count()
      try #require(count > 0, "the Watchtower shows no permit links")

      for index in 0..<count {
        if index > 0 { try await page.openHydrated("/") }
        let link = page.locator(Self.permitLinks).nth(index)
        let phrase = try await link.textContent()
        let href = try #require(try await link.getAttribute("href"))

        try await link.click()
        try await expect(page, timeout: .seconds(15)).toHaveURL(href)
        try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")

        // The filter row whose field is the status filter, however it is
        // labeled today.
        // The process the link filters by (its `status`), as the filter
        // names it: a permit link is named by what it lists ("biblio-record").
        let status = try #require(
          URLComponents(string: href)?.queryItems?.first { $0.name == "status" }?.value, "\(phrase) filters no status")
        let row = try await Self.statusRow(page)
        let selected = row.locator(".filter-bar-value-select .dropdown-selected-text")
        try await expect(selected).not.toHaveText("")
        let shown = try await selected.textContent()
        #expect(shown.lowercased().contains(status), "\(phrase): the filter reads \(shown), not \(status)")
      }
    }
  }

  /// A Permit's record vignettes are figures, a pair a level (user,
  /// 2026-10-21), one a side alike in shape and wording, the level's mark
  /// before the count.
  @Test(arguments: gnorium.engines)
  func permittedRecordVignettesAreFiguresASide(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      let figures = page.locator(Self.permitLinks)
      try await expect(figures).toHaveCount(8)
      for index in 0..<8 {
        let figure = figures.nth(index)
        let text = try await figure.locator(".live-figure-text").textContent()
        #expect(
          text.range(of: #"^\d+ (postulated|calibrated|explicated|translated) (biblio|lexico)-record vignettes? \(1w\)$"#,
            options: .regularExpression) != nil, "\(text)")
        try await expect(figure.locator(".live-figure-mark svg")).toHaveCount(1)
      }
    }
  }

  /// Each process card carries its group's place in the flow (user,
  /// 2026-09-29): calibration 1, explication 2, translation 3; explication, of both kinds,
  /// and translation show one process and one card each.
  @Test(arguments: gnorium.engines)
  func processCardsCarryTheirGroupsNumber(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      for (process, numbers) in [
        ("Calibration", ["1", ""]), ("Explication", ["2", ""]), ("Translation", ["3", ""]),
      ] {
        let card = page.locator(".watchtower-processes-view[data-process='\(process)']").first
        try await expect(card.locator(".watchtower-process-number")).toHaveTexts(numbers)
        try await expect(card.locator(".watchtower-process-number .integral-icon-view")).toHaveCount(1)
      }
      // No heading over a process's block: the block names its process.
      try await expect(page.locator(".watchtower-group-name")).toHaveCount(0)
      try await expect(page.locator(".watchtower-process-name")).toHaveTexts(
        [
          "ARBITRATION", "CALIBRATION", "INTEGRATION", "ARBITRATION", "EXPLICATION", "INTEGRATION",
          "ARBITRATION", "TRANSLATION", "INTEGRATION", "ARBITRATION",
        ])
    }
  }

  /// The chain top to bottom (user, 2026-10-21): each Disputorium card
  /// over the machine its Commit moves forward to, the halftone between the
  /// overture and the madrigal; and every process box splits its figures
  /// into a Bibliographic and a Lexicographic column, one figure a row,
  /// pending first on calibration, explication and translation and on
  /// their objects (user, 2026-10-21).
  @Test(arguments: gnorium.engines)
  func theHalftoneStandsInTheChainAndProcessesSplitByKind(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      let chain = ["Figurant", "Overture", "Quatrain", "Halftone", "Antiphon", "Madrigal", "Serenade", "Epilogue"]
      let names = try await page.locator(".watchtower-ladder .watchtower-object-name-link").allTextContents()
      #expect(names.filter { chain.contains($0) } == chain, "the chain reads \(names)")
      let description = try await page.evaluate("""
        [...document.querySelectorAll('.watchtower-object-name-link')]
          .find(e => e.textContent.trim() === 'Halftone')
          ?.closest('.watchtower-object-view').querySelector('.watchtower-object-description')?.textContent.trim() ?? ''
        """, as: String.self)
      #expect(description == "The calibrated object people settle, then commit or permit.", "\(description)")
      // Each box's process, then its columns' headings and figures' words.
      let columns = try await page.evaluate("""
        [...document.querySelectorAll('.watchtower-process-figures')].map(box =>
          [box.closest('.watchtower-processes-view').getAttribute('data-process'),
           ...[...box.querySelectorAll('.watchtower-figure-columns-column')].map(column =>
            [column.querySelector('.watchtower-figure-columns-tab').textContent.trim(),
             ...[...column.querySelectorAll('.live-figure-text')].map(f => f.textContent.trim().replace(/^\\S+ /, ''))]
              .join('|'))])
        """, as: [[String]].self)
      // Arbitration on each of the four Disputorium objects, the halftone's
      // since 9bc3cbb91 (gnorium-web, 2026-10-21), and each unit process with
      // its integration subprocess.
      #expect(columns.count == 10, "calibration, explication, translation, their three integrations and four arbitrations: \(columns.count)")
      for box in columns {
        // Every status a nocturne can be in, as its lifecycle runs;
        // arbitration's sessions alike (user, 2026-10-21).
        let figures = "pending|running|passed (1w)|failed (1w)"
        #expect(Array(box.dropFirst()) == ["Bibliographic|\(figures)", "Lexicographic|\(figures)"], "\(box)")
      }
      // A call's every status, in order (user, 2026-10-21): pending
      // (awaiting Commit or queued: one figure), running, submitted (1w),
      // failed (1w); a nullified one is not a figure.
      let calls = try await page.evaluate("""
        [...document.querySelectorAll('[id^="live-region-watchtower-arbitration-"][id$="-figures"] .watchtower-figure-columns-column')]
          .map(column => [column.querySelector('.watchtower-figure-columns-tab').textContent.trim(),
            ...[...column.querySelectorAll('.live-figure-text')].map(f => f.textContent.trim().replace(/^\\S+ /, ''))]
            .join('|'))
        """, as: [String].self)
      #expect(!calls.isEmpty)
      for column in calls {
        #expect(column.hasSuffix("|pending|running|submitted (1w)|failed (1w)"), "\(column)")
      }
      // A machine's object: every status its enum has, in order—pending,
      // its process's in-flight status, submitted (1w), failed (1w).
      for (object, inFlight) in [("quatrain", "calibrating"), ("antiphon", "explicating"), ("serenade", "translating")] {
        let figures = try await page.evaluate("""
          [...document.querySelectorAll('#live-region-watchtower-\(object)-figures .watchtower-figure-columns-column')]
            .map(column => [column.querySelector('.watchtower-figure-columns-tab').textContent.trim(),
              ...[...column.querySelectorAll('.live-figure-text')].map(f => f.textContent.trim().replace(/^\\S+ /, ''))]
              .join('|'))
          """, as: [String].self)
        #expect(figures == ["Bibliographic|pending|\(inFlight)|submitted (1w)|failed (1w)",
          "Lexicographic|pending|\(inFlight)|submitted (1w)|failed (1w)"], "\(object): \(figures)")
      }
      let promoted = try await page.evaluate(
        "document.querySelector('.watchtower-view').textContent.toLowerCase().includes('promot')", as: Bool.self)
      #expect(!promoted, "nothing on the Watchtower is promoted")
    }
  }

  /// The Watchtower reads alive (user, 2026-10-21): every figure, on both
  /// sides, always shown with its count (0 included), wears its status's
  /// mark BEFORE its words ("◌ 0 pending"), in two vocabularies (as headers
  /// and rosters keep theirs):
  /// - a PROCESS box's figures (its evidence items' sessions) the level
  ///   marks: pending, the level its process starts from; running, the
  ///   rotating sector of the level it goes to; passed, the level it goes
  ///   to; failed, that mark in red. Arbitration's at its object's level:
  ///   an overture postulated, a halftone calibrated, a madrigal
  ///   explicated, an epilogue translated.
  /// - a machine's OBJECT figures (a quatrain, an antiphon, a serenade as a
  ///   whole) its header chip's marks: pending its pending ring (a
  ///   quatrain's dotted, an antiphon's plain, a serenade's disc), in
  ///   flight its turning mark, submitted the green inbox, failed the red
  ///   cross (a failure the machine retries counts as pending: failed
  ///   always needs a person). A call's too, at its object's level: pending
  ///   that level still, running it turning, submitted the check, failed
  ///   the red cross.
  /// - a Disputorium object's figures its chip's: pending its level's
  ///   pending mark (an overture's and a halftone's the dotted ring, a
  ///   madrigal's the ring, an epilogue's the disc), committed the
  ///   signature on both sides (a lexicographic epilogue's states are a
  ///   bibliographic one's), permitted the green stamp; a figurant's and a
  ///   palinode's submitted the green inbox (user, 2026-10-25); Arbitration's box's
  ///   passed the blue check, its work done. Neither stale nor hidden is a figure.
  /// A turning mark always turns, at zero too (its computed animation is
  /// never none, outside reduced motion); a still one never does.
  @Test(arguments: gnorium.engines)
  func computoriumFiguresWearTheirStatusMarks(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      struct Marked: Decodable {
        let owner: String
        let integration: Bool
        let text: String
        let mark: String
        let color: String
        let column: String
        let leads: Bool
        let animated: Bool
        let animation: String
        let gray: Bool
      }
      let figures = try await page.evaluate("""
        (() => {
          const kinds = ['rotating-dotted-ring-sector-view', 'rotating-ring-sector-with-disc-view',
            'rotating-ring-sector-view', 'rotating-sector-view', 'rotating-spoked-ring-sector-view',
            'ringed-disc-icon-view', 'dotted-ring-view', 'spoked-ring-view',
            'ring-icon-view', 'disc-icon-view', 'check-icon-view', 'inbox-icon-view', 'octagon-alert-icon-view', 'triangle-alert-icon-view',
            'signature-icon-view', 'stamp-icon-view']
          const owner = figure => {
            const box = figure.closest('.watchtower-processes-view')
            const region = figure.closest('.live-region-view')?.id ?? ''
            if (box) return box.getAttribute('data-process') + (region.includes('arbitration') ? ':' + region : '')
            return region
          }
          const probe = document.createElement('span'); document.body.append(probe)
          probe.style.color = 'var(--color-subtle)'; const subtle = getComputedStyle(probe).color; probe.remove()
          return [...document.querySelectorAll('.watchtower-view .live-figure-body')].map(body => {
            const mark = body.querySelector('.live-figure-mark')
            const shape = mark && mark.firstElementChild
            const kind = shape ? (kinds.find(k => shape.classList.contains(k)) ?? shape.getAttribute('class')) : ''
            const animated = !!mark && [...mark.querySelectorAll('*')].some(e => getComputedStyle(e).animationName !== 'none')
            const spin = mark ? [...mark.querySelectorAll('*')].map(e => getComputedStyle(e).animationName).find(n => n !== 'none') : undefined
            return { owner: owner(body), integration: body.closest('.watchtower-process-view')?.getAttribute('data-integration') === 'true',
              animation: spin ?? 'none', gray: !!mark && getComputedStyle(mark).color === subtle, text: body.querySelector('.live-figure-text').textContent.trim(),
              mark: kind, color: mark?.getAttribute('data-color') ?? '',
              column: body.closest('.watchtower-figure-columns-column')?.getAttribute('data-tab') ?? '',
              leads: !!mark && body.firstElementChild === mark, animated }
          })
        })()
        """, as: [Marked].self)
      // A process's level marks: starting level, rotating sector, target level.
      let levels: [String: (pending: String, running: String, done: String)] = [
        "calibration": ("dotted-ring-view", "rotating-ring-sector-view", "ring-icon-view"),
        "explication": ("ring-icon-view", "rotating-sector-view", "disc-icon-view"),
        "translation": ("disc-icon-view", "rotating-ring-sector-with-disc-view", "ringed-disc-icon-view"),
      ]
      // Arbitration's, at its object's level.
      let arbitrations: [String: (still: String, running: String)] = [
        "overture": ("dotted-ring-view", "rotating-dotted-ring-sector-view"),
        "halftone": ("ring-icon-view", "rotating-ring-sector-view"),
        "madrigal": ("disc-icon-view", "rotating-sector-view"),
        "epilogue": ("ringed-disc-icon-view", "rotating-ring-sector-with-disc-view"),
      ]
      // A machine's object's chip marks: its pending ring, its turning mark.
      let objects: [String: (pending: String, inFlight: String, word: String)] = [
        "quatrain": ("dotted-ring-view", "rotating-ring-sector-view", "calibrating"),
        "antiphon": ("ring-icon-view", "rotating-sector-view", "explicating"),
        "serenade": ("disc-icon-view", "rotating-ring-sector-with-disc-view", "translating"),
      ]
      // A Disputorium object's chip marks: pending, then committed.
      let disputorium: [String: (pending: String, committed: [String: String])] = [
        "overture": ("dotted-ring-view", [:]),
        "halftone": ("dotted-ring-view", [:]),
        "madrigal": ("ring-icon-view", [:]),
        "epilogue": ("disc-icon-view", [:]),
      ]
      var processes = 0
      var machines = 0
      var calls = 0
      var people = 0
      var records = 0
      // A Permit's record vignettes, each its level's mark in green
      // (`WatchtowerPermittedRecordsView`, gnorium-web aea2044fe).
      let vignettes = [
        "overture": "dotted-ring-view", "halftone": "ring-icon-view", "madrigal": "disc-icon-view",
        "epilogue": "ringed-disc-icon-view",
      ]
      for figure in figures {
        let word = figure.text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let count = Int(figure.text.prefix { $0.isNumber }) ?? 0
        let turns = ["running", "calibrating", "explicating", "translating"].contains(word)
        let wanted: String
        var color = "blue"
        if let process = levels[figure.owner.lowercased()] {
          wanted = word == "pending" ? process.pending : word == "running" ? process.running : process.done
          color = word == "failed" ? "red" : (figure.integration ? "magenta" : "blue")
          processes += 1
        } else if let level = arbitrations.first(where: { figure.owner.contains("arbitration-\($0.key)") })?.value {
          if figure.owner.lowercased().hasPrefix("arbitration:") {
            // Its process box's level marks; passed the blue check.
            wanted = word == "running" ? level.running : word == "passed" ? "check-icon-view" : level.still
            if word == "failed" { color = "red" }
          } else {
            // Its call's chip marks.
            switch word {
            case "pending": wanted = level.still
            case "running": wanted = level.running
            case "submitted": wanted = "inbox-icon-view"; color = "green"
            default: wanted = "octagon-alert-icon-view"; color = "red"
            }
            calls += 1
          }
        } else if let object = objects.first(where: { figure.owner.hasSuffix("watchtower-\($0.key)-figures") })?.value {
          switch word {
          case "pending": wanted = object.pending
          case object.word: wanted = object.inFlight
          case "submitted": wanted = "inbox-icon-view"; color = "green"
          default: wanted = "octagon-alert-icon-view"; color = "red"
          }
          machines += 1
        } else if let level = vignettes.first(where: { figure.owner.hasSuffix("watchtower-\($0.key)-permitted-records-figures") }) {
          wanted = level.value
          color = "green"
          records += 1
        } else if let entry = disputorium.first(where: { figure.owner.hasSuffix("watchtower-\($0.key)-figures") }) {
          let tab = figure.column
          switch word {
          case "pending": wanted = entry.value.pending
          case "committed": wanted = entry.value.committed[tab] ?? "signature-icon-view"
          // Input changed since its work was done: the orange triangle
          // (gnorium-web d1f9e1413, 2026-10-22).
          case "stale": wanted = "triangle-alert-icon-view"; color = "orange"
          default: wanted = "stamp-icon-view"; color = "green"
          }
          people += 1
        } else {
          // A register's row (a figurant, a palinode): submitted, the green inbox.
          wanted = "inbox-icon-view"; color = "green"
          people += 1
        }
        #expect(figure.leads, "\(figure.owner) \(figure.text): its mark leads its words")
        #expect(figure.mark == wanted, "\(figure.owner) \(figure.text): \(figure.mark), not \(wanted)")
        // The data-color stays the status color; only the painted color goes quiet.
        #expect(figure.color == color, "\(figure.owner) \(figure.text): \(figure.color), not \(color)")
        // At zero the mark is gray, as quiet as its label, and a turning
        // mark still turns (animation-name is its spin); above zero it wears
        // its color (user, 2026-10-21).
        #expect(figure.gray == (count == 0), "\(figure.owner) \(figure.text): gray \(figure.gray) at \(count)")
        #expect(figure.animated == turns, "\(figure.owner) \(figure.text) (\(count)): animated \(figure.animated)")
        #expect((figure.animation == "none") == !turns, "\(figure.owner) \(figure.text): animation-name \(figure.animation)")
      }
      // Three processes and their three integration subprocesses, and three machines, four statuses on both sides.
      #expect(processes == 48 && machines == 24, "\(processes) process figures, \(machines) object figures")
      // Four Disputorium objects of four figures (stale since d1f9e1413) and
      // the figurant's and four palinodes' one, both sides; a record
      // vignette figure a side for each of the four.
      #expect(people == 4 * 4 * 2 + 5 * 2, "\(people) Disputorium and register figures")
      #expect(records == 4 * 2, "\(records) record vignette figures")
      // Each nested Locution card's call: four statuses on both sides.
      #expect(calls > 0 && calls % 8 == 0, "\(calls) call figures")
    }
  }

  @Test(arguments: gnorium.engines)
  func nestedLocutionsAreCommittedOnce(engine: BrowserEngine) async throws {
    try await withPage(engine, gnorium) { page in
      try await page.openHydrated("/")
      let cards = page.locator(".watchtower-object-view:has(> .watchtower-object-header .watchtower-object-name-link)")
      let routes = try await page.evaluate("""
        [...document.querySelectorAll('.watchtower-object-name-link')]
          .filter(e => e.textContent === 'Locution')
          .map(e => [...e.closest('.watchtower-object-view').querySelectorAll(':scope > .watchtower-routes-view')]
            .map(r => [...r.querySelectorAll('.watchtower-routes-row > span')].map(s => s.textContent.trim()).join(' ')).join('|')).join('\\n')
        """, as: String.self)
      #expect(routes.split(separator: "\n").map(String.init) == Array(repeating: "commit ← locution|submit → locution", count: 4),
        "one Locution card an arbitration: the overture's, the halftone's (gnorium-web 9bc3cbb91), the madrigal's, the epilogue's")
      #expect(try await cards.count() > 0)
    }
  }

  static let statusLabels = ["Status"]

  static func statusRow(_ page: Page) async throws -> Locator {
    let rows = page.locator(".filter-bar-row")
    try await expect(rows.first).toBeVisible()
    var labels: [String] = []
    for row in try await rows.all() {
      let label = try await row.locator(".filter-bar-field-picker .dropdown-selected-text").textContent()
      if statusLabels.contains(label) { return row }
      labels.append(label)
    }
    throw WebTestError("No filter row is labeled \(statusLabels.joined(separator: " or ")); the rows are \(labels).")
  }
}
