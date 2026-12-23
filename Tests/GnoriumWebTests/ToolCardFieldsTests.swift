import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A tool card is fully transparent (user, 2026-10-07): every key of what
/// the model sent and received is a datum under its raw name, JSON parsed
/// into nested datums—never printed—in the JSON's own key order, and a
/// live card reads exactly as the recorded one. White is what the model
/// produces, gray what it is given (user, 2026-10-10): every card is a
/// plain white container, an argument datum is white, and a result, a
/// stub, the tools it is offered are gray boxes of gray datums—never a
/// depth's alternating tint. Markup it sent or read is code. Bookkeeping
/// blocks (usage, any unknown type) show nowhere, Raw included.
@Suite("Tool card fields", .serialized)
struct ToolCardFieldsTests {
  static let toolDefinitions =
    #"[{"type":"function","function":{"name":"read_conventions","description":"The exact recorded conventions tool.","parameters":{"type":"object","properties":{"section":{"type":"string","description":"Section as requested."}},"additionalProperties":false},"strict":true}},{"type":"function","function":{"name":"web_search","description":"Search the recorded web sources.","parameters":{"type":"object","properties":{"query":{"type":"string"}}}}},{"type":"function","function":{"name":"save_page","description":"Save this page with its original schema.","parameters":{"type":"object","properties":{"page":{"type":"integer"}}}}},{"type":"function","function":{"name":"write_tei","description":"Write the page's TEI.","parameters":{"type":"object","properties":{"tei":{"type":"string"}}}}}]"#

  static let conventions =
    #"{"ok": true, "tool": "read_conventions", "version": "3", "content": "Rule one.\nRule two."}"#
  static let search =
    #"{"ok": true, "tool": "web_search", "results": [{"url": "https://example.org/page", "title": "Page", "published_date": "2024-05-01", "text": "The page's text."}, {"url": "https://example.org/other", "title": "Other", "text": "Other text."}]}"#
  static let saved =
    #"{"ok": true, "tool": "save_page", "saved": "1", "findings_count": 0, "note": null, "features": {"blank": ["blank"], "counts": {"lines": 0, "hands": 2}}, "findings": [{"kind": "gap", "flags": [false, true]}]}"#
  static let tei = (1...40).map { #"<p n="\#($0)">Line \#($0)</p>"# }.joined(separator: "\n")
  static let written = #"{"ok": true, "tool": "write_tei", "tei_len": 1200}"#
  static let stub =
    #"{"ok": true, "tool": "read_conventions", "compacted": true, "note": "Stubbed; call again."}"#
  static let usage =
    #"[{"process":"explication","call_id":"model_1","provider":"DeepSeek","model":"deepseek-flash","input_tokens":23172,"output_tokens":1381,"reasoning_tokens":1241,"cost_usd":0.05463,"latency_ms":30312.5,"started_at":1,"finished_at":2}]"#

  /// Each datum of the card as `depth|label=value`, a group's value `{}`, a
  /// table's value `table:col1,col2;r0c0|r0c1;r1c0|r1c1`.
  static func signature(_ id: String) -> String {
    """
    (() => {
      const card = document.getElementById('\(id)').closest('.computorium-session-tool-call');
      return [...card.querySelectorAll('.accordion-content .datum-view')].map(d => {
        let depth = 0;
        for (let p = d.parentElement; p && p !== card; p = p.parentElement) if (p.classList.contains('tool-field-group')) depth++;
        const label = d.querySelector(':scope > .datum-label').textContent.trim();
        let value;
        if (d.classList.contains('tool-field-group')) {
          value = '{}';
        } else if (d.classList.contains('tool-field-table')) {
          const cols = [...d.querySelectorAll('thead th')].map(th => th.textContent.trim()).join(',');
          const rows = [...d.querySelectorAll('tbody tr')].map(tr => [...tr.querySelectorAll('td')].map(td => td.textContent.trim()).join('|')).join(';');
          value = 'table:' + cols + ';' + rows;
        } else {
          value = d.querySelector(':scope > .datum-value').textContent.trim();
        }
        return depth + '|' + label + '=' + value;
      }).join('\\n');
    })()
    """
  }

  struct Wrappers: Decodable {
    let count: Int
    let bare: Bool
    let flush: Bool
  }

  struct Grounds: Decodable {
    let thinking: Bool
    let argument: Bool
    let box: Bool
    let result: Bool
    let cardCount: Int
    let boxCount: Int
    let cardsOff: String
    let boxesOff: String
    let surfaces: Int
  }

  /// The labels under `selector`, in document order.
  static func labels(_ selector: String) -> String {
    "[...document.querySelectorAll('\(selector) .datum-label')].map(l => l.textContent.trim()).join(' ')"
  }

  static func blocks(prefix: String) -> [[String: String]] {
    [
      ["type": "tools", "content": toolDefinitions],
      ["type": "thinking", "content": String(repeating: "Thinking through the recorded page.\n\n", count: 80)],
      ["type": "usage", "content": usage],
      ["type": "tool", "name": "read_conventions", "arguments": "{}", "result": conventions, "status": "ok", "call_id": "\(prefix)rc"],
      ["type": "tool", "name": "web_search", "arguments": #"{"query": "sea"}"#, "result": search, "status": "ok", "call_id": "\(prefix)ws"],
      ["type": "tool", "name": "save_page", "arguments": #"{"page": 1}"#, "result": saved, "status": "ok", "call_id": "\(prefix)sp"],
      ["type": "tool", "name": "web_search", "arguments": #"{"query": "x"}"#, "result": #"{"ok": false, "error": "timed out"}"#, "status": "error", "call_id": "\(prefix)fx"],
      ["type": "draft", "content": #"{"bookkeeping": "never shown"}"#],
      [
        "type": "compaction", "mode": "micro", "micro": "1", "tokens_before": "100", "tokens_after": "60",
        "stubbed": "\(prefix)rc\tread_conventions\t{}\t40\t\(stub.utf8.count)\t\(stub)",
      ],
      // Recorded before each model call (user, 2026-10-10).
      ["type": "tools", "content": toolDefinitions],
      ["type": "thinking", "content": "Writing the page."],
      [
        "type": "tool", "name": "write_tei",
        "arguments": String(decoding: try! JSONSerialization.data(withJSONObject: ["tei": tei]), as: UTF8.self),
        "result": written, "status": "ok", "call_id": "\(prefix)wt",
      ],
      // The request that answers after the last tool result.
      ["type": "tools", "content": toolDefinitions],
    ]
  }

  @Test(arguments: [BrowserEngine.chrome], Layout.allCases)
  func everyKeyIsADatumLiveAsRecorded(engine: BrowserEngine, layout: Layout) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let antiphonID = UUID().uuidString
    let nocturneID = UUID().uuidString
    let name = "tool-fields-live-\(UUID().uuidString).html"
    let file = WebTestServer.publicDirectory.appendingPathComponent(name)
    func cleanUp() {
      try? FileManager.default.removeItem(at: file)
      _ = try? TestAdmin.query(
        SessionTrace.delete(table: "bibliographic_explication_nocturne_instances", where: "id='\(nocturneID)'")
          + "DELETE FROM bibliographic_explication_nocturnes WHERE id IN (SELECT nocturne_id FROM bibliographic_explication_nocturne_instances WHERE id='\(nocturneID)'); DELETE FROM bibliographic_antiphons WHERE id='\(antiphonID)';")
      work.remove()
    }
    do {
      let user = try admin.column("id")
      let trace = Self.blocks(prefix: "") + [[
        "type": "text",
        "content": "Done.\n\n| Column | Identifier | Source | Detail |\n| --- | --- | --- | --- |\n| 1 | 01A27823-8FE8-8050-8402-8F59E419124E | https://example.org/long/path/for/horizontal/scroll/check | Verified wide markdown table row |\n",
      ]]
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status)
          VALUES ('\(antiphonID)', '\(work.madrigalID)', '\(user)', '[]', 'submitted');
        INSERT INTO bibliographic_explication_nocturnes (id, bibliographic_antiphon_id, submission_id, process, frame, instance_count)
         VALUES (md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, '\(antiphonID)', (SELECT batch_id FROM bibliographic_overtures WHERE id = '\(work.overtureID)'), 'explication', '1', 1)
         ON CONFLICT (id) DO UPDATE SET instance_count = bibliographic_explication_nocturnes.instance_count + 1;
        INSERT INTO bibliographic_explication_nocturne_instances (id, nocturne_id, instance, provider, model, result, nocturne_batch_id, duration_ms, created_at)
        VALUES ('\(nocturneID)', md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, 1, 'DeepSeek', 'deepseek-flash', 'passed', gen_random_uuid(), 1200, now());
        \(try SessionTrace.append(trace, table: "bibliographic_explication_nocturne_instances", id: nocturneID))
        COMMIT;
        """)
      let antiphon = "/mission-control/antiphons/bibliographic/\(antiphonID)"
      var recorded: [String] = []
      try await withPage(engine, gnorium, viewport: layout.viewport(for: engine), cookies: [admin.cookie]) { page in
        try await page.openHydrated(antiphon)
        #expect(try await page.evaluate("""
          (() => {
            const body = document.querySelector('.computorium-session-output-thinking-body');
            return getComputedStyle(body).maxHeight === '256px' && getComputedStyle(body).overflowY === 'auto'
              && body.clientHeight <= 256 && body.scrollHeight > body.clientHeight;
          })()
          """, as: Bool.self), "Thinking remains an inner 256px scrollport")
        let session = page.locator(".computorium-session-view")
        // The header's status chip keeps its own vocabulary: a submitted
        // antiphon's is the green inbox (user, 2026-10-25).
        #expect(try await page.evaluate("""
          (() => {
            const chip = document.querySelector('.computorium-core-header-status-chip')
            const probe = document.createElement('span'); document.body.append(probe)
            probe.style.color = 'var(--color-green)'; const green = getComputedStyle(probe).color; probe.remove()
            return chip.classList.contains('info-chip-green') && chip.textContent.trim() === 'Submitted'
              && !!chip.querySelector('.inbox-icon-view')
              && getComputedStyle(chip.querySelector('.info-chip-text') || chip).color === green
          })()
          """, as: Bool.self), "The Submitted chip is the green inbox")
        // The tools go with every request, but the chat template writes
        // them once, into the system turn: the trace's three identical sets
        // draw one card, never one per round (user, 2026-10-21).
        let tools = session.locator(".computorium-session-tools")
        try await expect(tools).toHaveCount(1)
        // Its name, then its JSON switch at the header's end, as a tool
        // call's card (user, 2026-10-16: 378b642a0).
        try await expect(tools.first.locator(".accordion-title .computorium-session-tools-name")).toHaveText("Tools")
        try await expect(tools.first.locator(".accordion-title .computorium-session-tool-call-json-toggle")).toHaveCount(1)
        #expect(try await page.evaluate(
          "!document.querySelector('.computorium-session-tools details').hasAttribute('open')", as: Bool.self),
          "The Tools card is collapsed by default, like a compaction card")
        try await tools.first.locator(".accordion-summary").first.click()
        try await expect(tools.first.locator(".tool-result-box-view")).toHaveCount(1)
        let toolsLabels = try await page.evaluate(
          "[...document.querySelector('.computorium-session-tools .tool-result-box-view > .tool-fields-view > .tool-field-group').querySelectorAll('.datum-label')].map(l => l.textContent.trim()).join(' ')",
          as: String.self)
        #expect(
          toolsLabels == "tools[0] type function name description parameters type properties section type description additionalProperties strict",
          "A tool's schema, every key in the JSON's own order: \(toolsLabels)")
        // The transcript's order: Tools, thinking, the calls, the
        // compaction, thinking, the write, the text. The microcompaction
        // keeps the conversation, so no second Tools card follows it.
        let orderJS = """
          [...document.querySelector('.computorium-session-output-content').querySelectorAll(
            '.computorium-session-tools, .computorium-session-output-thinking, .computorium-session-tool-call, .computorium-session-compaction, .computorium-session-output-rendered')]
            .map(e => e.className.replace('computorium-session-', '').split(' ')[0]).join(' ')
          """
        let order = try await page.evaluate(orderJS, as: String.self)
        #expect(order == "tools output-thinking tool-call tool-call tool-call tool-call compaction output-thinking tool-call output-rendered", "Stream order: \(order)")
        try await expect(session.locator(".computorium-session-tool-call-definition")).toHaveCount(0)
        // read_conventions: its content—the conventions—under `content`,
        // and every envelope key beside it, as the JSON wrote them.
        let conventions = page.locator("#computorium-session-tool-rc")
        try await conventions.locator(".accordion-summary").first.click()
        let signature = try await page.evaluate(Self.signature("computorium-session-tool-rc"), as: String.self)
        #expect(
          signature.hasPrefix("0|ok=true\n0|tool=read_conventions\n0|version=3\n0|content=Rule one.\nRule two."),
          "read_conventions shows every key in the JSON's order: \(signature)")
        // The card keeps the result as the model read it, then one line
        // down to the compaction that stubbed it; the stub itself, key by
        // key in one gray box, sits on the compaction card, where the
        // model received it (stream order is time order).
        #expect(signature.hasSuffix("0|content=Rule one.\nRule two."), "the call keeps only its original result: \(signature)")
        #expect(!signature.contains("compacted"), "the stub's keys are not repeated under the call: \(signature)")
        try await expect(conventions.locator(".computorium-session-tool-stub .link-view")).toHaveText("stubbed by microcompaction · 40 → 91 tokens")
        try await expect(conventions.locator(".computorium-session-tool-stub .datum-view")).toHaveCount(0)
        // The card retains the recorded stub until first opened. Verify that
        // opening it draws the fields on demand.
        let stub = session.locator(".computorium-session-compaction-stubs li")
        try await expect(stub.locator(".computorium-session-compaction-stub-json")).toHaveCount(1)
        try await expect(stub.locator(".tool-result-box-view")).toHaveCount(0)
        try await session.locator(".computorium-session-compaction-rendered .accordion-summary").first.click()
        try await expect(page.locator(".computorium-session-compaction-stubs li > .tool-result-box-view")).toHaveCount(1)
        try await expect(page.locator(".computorium-session-compaction-stubs li .link-view")).toHaveAttribute("href", "#computorium-session-tool-rc")
        let stubLabels = try await page.evaluate(Self.labels(".computorium-session-compaction-stubs"), as: String.self)
        #expect(stubLabels == "ok tool compacted note", "The compaction card shows every key of its stub, in order: \(stubLabels)")
        let gray = try await page.evaluate("""
          (() => {
            const box = document.querySelector('.computorium-session-compaction-stubs li > .tool-result-box-view');
            const result = document.querySelector('#computorium-session-tool-rc').closest('.computorium-session-tool-call').querySelector('.computorium-session-tool-call-result-box');
            return getComputedStyle(box).backgroundColor === getComputedStyle(result).backgroundColor
              && getComputedStyle(box).borderTopWidth === getComputedStyle(result).borderTopWidth;
          })()
          """, as: Bool.self)
        #expect(gray, "A stub sits on the same gray box a result does")
        // A card's body is drawn when it is first opened (user, 2026-10-16):
        // the search's and the save's, read below.
        for id in ["computorium-session-tool-ws", "computorium-session-tool-sp"] {
          let card = page.locator("#\(id)")
          try await card.locator(".accordion-summary").first.click()
          try await expect(card.locator(".accordion-content .datum-view").first).toBeAttached()
          try await expect(card).toHaveAttribute("data-open-finished", "true")
        }
        // White sends, gray sees: the thinking card, every card, and arguments
        // sit directly on the page's white ground; results, stubs, and tool
        // schemas sit in gray `ToolResultBoxView`s with borderless transparent
        // datums—no redundant input boxes or alternating depth tints.
        let grounds = try await page.evaluate("""
          (() => {
            const probe = document.createElement('span'); document.body.append(probe)
            const token = (name) => { probe.style.backgroundColor = 'var(--background-color-' + name + ')'; return getComputedStyle(probe).backgroundColor }
            const [white, seen] = [token('base'), token('neutral-subtle')]; probe.remove()
            const bg = (el) => getComputedStyle(el).backgroundColor
            const clear = (c) => c === 'rgba(0, 0, 0, 0)' || c === 'transparent'
            const cards = [...document.querySelectorAll('.computorium-session-output-thinking-rendered, .computorium-session-tool-call-rendered, .computorium-session-tools-rendered, .computorium-session-compaction-rendered')]
            const thinking = document.querySelector('.computorium-session-output-thinking-rendered')
            const argument = document.querySelector('#computorium-session-tool-ws .computorium-session-tool-call-args .datum-view > .datum-value')
            const resultBox = document.querySelector('#computorium-session-tool-ws .computorium-session-tool-call-result-box')
            const result = resultBox.querySelector('.datum-view > .datum-value')
            const boxes = [...document.querySelectorAll('.tool-result-box-view')]
            return {
              thinking: bg(thinking) === white, argument: clear(bg(argument)) && getComputedStyle(argument).borderTopWidth === '0px',
              box: bg(resultBox) === seen, result: clear(bg(result)) && getComputedStyle(result).borderTopWidth === '0px' && seen !== white,
              cardCount: cards.length, boxCount: boxes.length,
              cardsOff: cards.filter(c => bg(c) !== white).map(c => c.className + '=' + bg(c)).join(','),
              boxesOff: boxes.filter(b => bg(b) !== seen).map(b => b.className + '=' + bg(b)).join(','),
              surfaces: document.querySelectorAll('.computorium-session-view .surface').length,
            }
          })()
          """, as: Grounds.self)
        #expect(grounds.thinking, "The thinking card is white: \(grounds)")
        #expect(grounds.argument, "An argument datum is borderless transparent on white card: \(grounds)")
        #expect(grounds.box && grounds.result, "A result box is gray with borderless transparent datums: \(grounds)")
        #expect(grounds.cardCount >= 9 && grounds.cardsOff.isEmpty, "No card alternates: every card white: \(grounds)")
        #expect(grounds.boxCount >= 5 && grounds.boxesOff.isEmpty, "Every seen box gray: \(grounds)")
        #expect(grounds.surfaces == 0, "The transcript takes no depth tint: \(grounds)")
        let cardBlanking = try await page.evaluate("""
          (() => {
            const bad = [];
            for (const sel of ['.computorium-session-tool-call', '.computorium-session-tools', '.computorium-session-compaction', '.computorium-session-output-thinking']) {
              const els = [...document.querySelectorAll(sel)];
              if (els.length === 0) { bad.push('missing ' + sel); continue; }
              for (const el of els) {
                const cv = getComputedStyle(el).contentVisibility;
                if (cv && cv !== 'visible') { bad.push(sel + ' contentVisibility=' + cv); break; }
              }
            }
            return bad.join('; ');
          })()
          """, as: String.self)
        #expect(cardBlanking.isEmpty, "No scroll-blanking content-visibility on session cards: \(cardBlanking)")
        // A card header's dot is its own vocabulary (never the roster's
        // marks): green for a call that came back, red for one that
        // failed, orange for a compaction (user, 2026-10-10).
        #expect(try await page.evaluate("""
          (() => {
            const probe = document.createElement('span'); document.body.append(probe)
            const tone = (name) => { probe.style.color = 'var(--color-' + name + ')'; return getComputedStyle(probe).color }
            const [green, red, orange] = [tone('green'), tone('red'), tone('orange')]; probe.remove()
            const color = (id) => getComputedStyle(document.getElementById(id).closest('.computorium-session-tool-call').querySelector('.computorium-session-tool-call-mark .icon-view')).color
            const compaction = getComputedStyle(document.querySelector('.computorium-session-compaction-mark .icon-view')).color
            return [color('computorium-session-tool-rc') === green, color('computorium-session-tool-fx') === red, compaction === orange].join(' ')
          })()
          """, as: String.self) == "true true true", "ok green, failed red, compaction orange")
        // The call's inputs and what came back stand 16 apart; fields inside a
        // hairline list separate via 8px padding and 1px hairline borders.
        #expect(try await page.evaluate("""
          (() => {
            const card = document.querySelector('#computorium-session-tool-ws').closest('.computorium-session-tool-call');
            const content = card.querySelector('.accordion-content');
            const fields = card.querySelector('.computorium-session-tool-call-args');
            if (!fields) return 'missing-args';
            return getComputedStyle(content).rowGap + ' ' + getComputedStyle(fields).rowGap;
          })()
          """, as: String.self) == "16px 0px", "Inputs and output 16 apart, hairline fields 0 gap")
        // A web search: uniform array of 2 plain objects collapses into a
        // horizontal-scroll hairline table in exact first-seen key order with
        // no spurious vertical scrollbar.
        let search = try await page.evaluate(Self.signature("computorium-session-tool-ws"), as: String.self)
        for line in [
          "0|query=sea",
          "0|results=table:url,title,published_date,text;https://example.org/page|Page|2024-05-01|The page's text.;https://example.org/other|Other|—|Other text.",
        ] {
          #expect(search.contains(line), "web_search shows \(line): \(search)")
        }
        #expect(try await page.evaluate("""
          (() => {
            const sc = document.querySelector('#computorium-session-tool-ws .tool-fields-table-scroll');
            const val = document.querySelector('#computorium-session-tool-ws .tool-field-table > .datum-value');
            if (!sc || !val) return false;
            const cs = getComputedStyle(sc);
            const vcs = getComputedStyle(val);
            return cs.overflowY === 'hidden' && cs.flexShrink === '0' && sc.scrollHeight <= sc.clientHeight + 1
              && cs.borderTopWidth === '0px' && cs.borderTopLeftRadius === '0px'
              && vcs.paddingInlineStart === '16px' && vcs.borderInlineStartWidth === '1px';
          })()
          """, as: Bool.self), "Auto-table is nested on the 16px rail, sharp, unboxed, and never gets a spurious vertical scrollbar")
        #expect(try await page.evaluate("""
          (() => {
            const groups = [...document.querySelectorAll('#computorium-session-tool-sp .tool-field-group:not(:last-child)')];
            if (groups.length === 0) return false;
            return groups.every(g => {
              const v = g.querySelector(':scope > .datum-value');
              return v && Math.abs(g.getBoundingClientRect().bottom - v.getBoundingClientRect().bottom) <= 1.5;
            });
          })()
          """, as: Bool.self), "Nested group vertical rail meets its bottom hairline divider flush with no floating gap")
        // Nested objects recurse; 1+ plain-object arrays render as tables; an
        // array of plain values is its text; zero is a number and false a
        // boolean; no JSON is printed.
        let saved = try await page.evaluate(Self.signature("computorium-session-tool-sp"), as: String.self)
        for line in [
          "0|page=1", "0|findings_count=0", "0|note=null", "0|features={}", "1|blank=[\"blank\"]", "1|counts={}", "2|lines=0",
          "2|hands=2", "0|findings=table:kind,flags;gap|[false, true]",
        ] {
          #expect(saved.contains(line), "save_page shows \(line): \(saved)")
        }
        #expect(saved.contains("2|lines=0\n2|hands=2"), "Nested keys keep the JSON's order: \(saved)")
        // Every value kind—string, number, boolean, null, array of plain
        // values—is the field's content directly: no wrapper inside the
        // value box. A multi-line string is plain mono text at the field's
        // inset, no box in the box; only markup is a code view, flush.
        // A datum box is large: 12 inside its 1px border (user, 2026-10-10).
        let wrappers = try await page.evaluate("""
          (() => {
            const plain = [...document.querySelectorAll('#computorium-session-tool-sp .datum-view:not(.tool-field-group):not(.tool-field-table) > .datum-value')];
            const bare = plain.every(v => v.children.length === 1 && v.firstElementChild.classList.contains('datum-text') && v.firstElementChild.children.length === 0);
            const block = document.querySelector('#computorium-session-tool-rc .tool-field-block');
            const field = block.closest('.datum-value');
            const cs = getComputedStyle(block);
            const flush = cs.borderTopWidth === '0px' && cs.backgroundColor === 'rgba(0, 0, 0, 0)' && cs.paddingTop === '0px'
              && block.getBoundingClientRect().top - field.getBoundingClientRect().top <= 1.5
              && field.getBoundingClientRect().bottom - block.getBoundingClientRect().bottom <= 1.5;
            return { count: plain.length, bare, flush };
          })()
          """, as: Wrappers.self)
        #expect(wrappers.count >= 8 && wrappers.bare, "Plain values have no inner wrapper: \(wrappers)")
        #expect(wrappers.flush, "A multi-line value is sans text at the field's inset, no box: \(wrappers)")
        // TEI keeps its newlines. Its argument group owns the 256px
        // scrollport so each field inside can expand without nested scroll.
        let write = page.locator("#computorium-session-tool-wt")
        try await write.locator(".accordion-summary").first.click()
        let markup = try await page.evaluate("""
          (() => {
            const datum = document.querySelector('#computorium-session-tool-wt .computorium-session-tool-call-args .tool-field-multiline');
            const block = datum.querySelector('.tool-field-block');
            const cs = getComputedStyle(block);
            const group = datum.closest('.tool-fields-view'), scroll = getComputedStyle(group);
            return !datum.querySelector('.code-view') && !datum.querySelector('.code-code')
              && datum.classList.contains('tool-field-multiline') && !datum.classList.contains('tool-field-markup')
              && block.textContent.includes('\\n') && cs.whiteSpace === 'pre-wrap'
              // The block is set in sans (gnorium-web 819783bd3, ToolFieldsView),
              // inside the arguments box's mono (a7a1e2bf5): never the box's font.
              && cs.fontFamily === getComputedStyle(document.body).fontFamily && !cs.fontFamily.includes('Mono')
              && cs.maxHeight === 'none' && block.clientHeight > 256
              && scroll.maxHeight === '256px' && scroll.overflowY === 'auto'
              && group.clientHeight <= 256 && group.scrollHeight > group.clientHeight;
          })()
          """, as: Bool.self)
        #expect(markup, "The TEI argument preserves line breaks within a single 256px scrollport")
        for text in [signature, search, saved] {
          #expect(!text.contains("={\"") && !text.contains("[{"), "No object is printed as JSON: \(text)")
        }
        // Bookkeeping the model never saw is nowhere between the cards.
        // Raw is the chat template's text, else the prompts as sent (the
        // session's one Raw, 2026-10-16): a trace without a template has
        // none of its text.
        let content = session.locator(".computorium-session-output-content")
        try await expect(content).not.toContainText("input_tokens")
        try await expect(content).not.toContainText("bookkeeping")
        try await expect(session.locator(".chat-template-raw-view")).toHaveCount(0)
        #expect(try await page.evaluate("""
          (() => {
            const sc = document.querySelector('.computorium-session-output-rendered .markdown-table-scroll');
            if (!sc) return false;
            const cs = getComputedStyle(sc);
            return cs.overflowY === 'hidden' && cs.flexShrink === '0' && sc.scrollHeight <= sc.clientHeight + 1;
          })()
          """, as: Bool.self), "Rendered markdown table has zero spurious vertical scrollbar")
        // Deeply nested objects indent consistently at 16px without dotted keys
        // and scroll sideways inside `.tool-fields-view` without widening the page.
        #expect(try await page.evaluate("""
          (() => {
            const host = document.querySelector('#computorium-session-tool-sp .tool-result-box-fields');
            if (!host) return false;
            const wrapper = document.createElement('div');
            wrapper.className = 'datum-view tool-field tool-field-group';
            let cur = wrapper;
            for (let d = 0; d < 12; d++) {
              const lbl = document.createElement('div'); lbl.className = 'datum-label'; lbl.textContent = 'd' + d;
              const val = document.createElement('div'); val.className = 'datum-value';
              const txt = document.createElement('div'); txt.className = 'datum-text';
              const mem = document.createElement('div'); mem.className = 'tool-field-members';
              txt.appendChild(mem); val.appendChild(txt); cur.appendChild(lbl); cur.appendChild(val);
              if (d === 11) {
                const leaf = document.createElement('div'); leaf.className = 'datum-view tool-field';
                leaf.innerHTML = '<div class="datum-label">leaf</div><div class="datum-value"><div class="datum-text">deep-value-payload</div></div>';
                mem.appendChild(leaf);
              } else {
                const next = document.createElement('div'); next.className = 'datum-view tool-field tool-field-group';
                mem.appendChild(next); cur = next;
              }
            }
            host.appendChild(wrapper);
            const scrollsLocally = getComputedStyle(host).overflowX === 'auto'
              && (host.clientWidth < 380 ? host.scrollWidth > host.clientWidth : true);
            const noPageOverflow = document.documentElement.scrollWidth <= window.innerWidth + 1;
            wrapper.remove();
            return scrollsLocally && noPageOverflow;
          })()
          """, as: Bool.self), "Deeply nested ToolFieldsView scrolls sideways locally without page overflow")
        recorded = [signature, search, saved]
        try await page.expectNoHorizontalOverflow()

        // Live: the same stream frames render the same datums, the Tools
        // card at every round, and nothing for bookkeeping.
        let original = try await page.evaluate("fetch('\(antiphon)').then(r=>r.text())", as: String.self)
        let chunks = (Self.blocks(prefix: "live_") + [["type": "text", "content": "Done."]]).map { block -> String in
          var block: [String: Any] = block
          if block["type"] as? String != "tool", block["type"] as? String != "compaction" {
            block["text"] = block["content"]
          }
          block["image"] = "1"
          return String(decoding: try! JSONSerialization.data(withJSONObject: block), as: UTF8.self)
        }
        let chunksJS = String(decoding: try JSONSerialization.data(withJSONObject: chunks), as: UTF8.self)
        let mock = """
          <script>
          window.EventSource=class {
            constructor(url) { this.handlers={}; setTimeout(()=>{
              this.emit('start','{}');
              for (const chunk of \(chunksJS)) this.emit('chunk', chunk);
            },500); }
            addEventListener(name,fn) { (this.handlers[name]??=[]).push(fn); }
            emit(name,data) { for(const fn of this.handlers[name]??[])fn({data}); }
            close() {}
          };
          </script>
          """
        // The mock tells the trace from its first block, as a watch with
        // no resume claim is told it: the page's claim (`TraceResume`,
        // 251f5a4ee) would have the watch carry on after the recorded
        // cards and draw every card twice.
        try original.replacingOccurrences(of: "<head>", with: "<head>" + mock)
          .replacingOccurrences(of: "data-auto-watch=\"0\"", with: "data-auto-watch=\"1\"")
          .replacingOccurrences(of: #"data-trace-resume="[^"]*""#, with: #"data-trace-resume="""#, options: .regularExpression)
          .write(to: file, atomically: true, encoding: .utf8)
        try await page.openHydrated("/\(name)")
        try await expect(page.locator("#computorium-session-tool-live_wt")).toBeAttached()
        // Each body drawn when its card is first opened, as a recorded one's.
        for id in ["live_rc", "live_ws", "live_sp", "live_wt"] {
          let card = page.locator("#computorium-session-tool-\(id)")
          try await card.locator(".accordion-summary").first.click()
          try await expect(card).toHaveAttribute("data-open-finished", "true")
        }
        try await page.locator(".computorium-session-tools").first.locator(".accordion-summary").first.click()
        try await expect(page.locator("#computorium-session-tool-live_rc .computorium-session-tool-stub .link-view")).toBeAttached()
        try await expect(page.locator("#computorium-session-tool-live_rc .computorium-session-tool-stub .datum-view")).toHaveCount(0)
        var live: [String] = []
        for id in ["computorium-session-tool-live_rc", "computorium-session-tool-live_ws", "computorium-session-tool-live_sp"] {
          live.append(try await page.evaluate(Self.signature(id), as: String.self))
        }
        #expect(live == recorded, "A live card reads as the recorded one")
        let liveOrder = try await page.evaluate(orderJS, as: String.self)
        #expect(liveOrder == order, "The live transcript keeps the recorded order: \(liveOrder)")
        try await expect(page.locator(".computorium-session-tools .tool-result-box-view").first).toBeAttached()
        try await expect(page.locator("#computorium-session-tool-live_wt .tool-field-block")).toBeAttached()
        try await expect(page.locator("#computorium-session-tool-live_wt .code-view")).toHaveCount(0)
        // Live cards take the same grounds as recorded ones.
        #expect(try await page.evaluate("""
          (() => {
            const probe = document.createElement('span'); document.body.append(probe)
            const token = (name) => { probe.style.backgroundColor = 'var(--background-color-' + name + ')'; return getComputedStyle(probe).backgroundColor }
            const [white, seen] = [token('base'), token('neutral-subtle')]; probe.remove()
            const bg = (el) => getComputedStyle(el).backgroundColor
            const clear = (c) => c === 'rgba(0, 0, 0, 0)' || c === 'transparent'
            const cards = [...document.querySelectorAll('.computorium-session-output-thinking-rendered, .computorium-session-tool-call-rendered, .computorium-session-tools-rendered, .computorium-session-compaction-rendered')]
            const argument = document.querySelector('#computorium-session-tool-live_ws .computorium-session-tool-call-args .datum-view > .datum-value')
            const box = document.querySelector('#computorium-session-tool-live_ws .computorium-session-tool-call-result-box')
            return [cards.length >= 9, cards.every(c => bg(c) === white), clear(bg(argument)), bg(box) === seen].join(' ')
          })()
          """, as: String.self) == "true true true true", "Live cards (9+) white, live argument transparent on white, live result box gray")
        try await expect(page.locator(".computorium-session-output-content")).not.toContainText("input_tokens")
        try await expect(page.locator(".computorium-session-output-content")).not.toContainText("bookkeeping")
        try await page.expectNoErrors()
      }
    } catch {
      cleanUp()
      try await admin.remove(after: error)
    }
    cleanUp()
    try await admin.remove()
  }

  /// Builds 39 realistic tool schemas (~114 KB total) matching the heavy
  /// antiphon payload that previously froze or trapped WASM: a 52 KB multiline
  /// `edit_tei` description with XML/HTML characters plus a 12-level deeply
  /// nested parameter schema (~52 DOM levels).
  static func largeToolDefinitions() throws -> String {
    let editTEILine =
      #"Rule: preserve <pb n="A1v" facs="https://example.org/iiif/1"/> &amp; <hi rend="italic">"literal"</hi> markup cleanly."#
    var editTEIDescLines: [String] = []
    var descBytes = 0
    var lineNum = 1
    while descBytes < 52_000 {
      let line = "Line \(lineNum): \(editTEILine)"
      editTEIDescLines.append(line)
      descBytes += line.utf8.count + 1
      lineNum += 1
    }
    let editTEIDescription = editTEIDescLines.joined(separator: "\n")

    // Build a 13-level nested JSON object schema (~52 DOM nesting levels):
    // tool -> parameters -> properties -> level_1 -> properties -> ... -> level_6.
    var deepSchema: [String: Any] = [
      "type": "string",
      "description": "Deepest leaf payload at depth 13.",
      "enum": ["alpha", "beta", "gamma"],
    ]
    for level in stride(from: 6, through: 1, by: -1) {
      deepSchema = [
        "type": "object",
        "description": "Nested schema level \(level).",
        "properties": [
          "level_\(level)": deepSchema,
          "flag_\(level)": ["type": "boolean", "description": "Toggle at level \(level)."],
        ],
        "additionalProperties": false,
      ]
    }

    var schemas: [[String: Any]] = [
      [
        "type": "function",
        "function": [
          "name": "edit_tei",
          "description": editTEIDescription,
          "parameters": deepSchema,
          "strict": true,
        ],
      ]
    ]
    for index in 2...39 {
      schemas.append([
        "type": "function",
        "function": [
          "name": "tool_\(index)",
          "description": String(
            repeating: "Recorded tool \(index) with structured schema parameters and <xml> notes. ",
            count: 14),
          "parameters": [
            "type": "object",
            "properties": [
              "target": ["type": "string", "description": "Target identifier for tool \(index)."],
              "limit": ["type": "integer", "description": "Maximum items to inspect."],
              "options": [
                "type": "object",
                "properties": [
                  "mode": ["type": "string", "enum": ["fast", "full"]],
                  "include_raw": ["type": "boolean"],
                  "filters": [
                    "type": "object",
                    "properties": [
                      "kind": ["type": "string", "description": "Filter kind for tool \(index)."],
                      "depth": ["type": "integer", "description": "Traversal depth limit."],
                    ],
                  ],
                ],
              ],
            ],
            "required": ["target"],
            "additionalProperties": false,
          ],
          "strict": true,
        ],
      ])
    }
    let data = try JSONSerialization.data(withJSONObject: schemas, options: [])
    return String(decoding: data, as: UTF8.self)
  }

  @Test(arguments: [BrowserEngine.chrome])
  func largeToolsAccordionOpensWithoutFreezingOrTrapping(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let work = try ScratchWork(owner: admin)
    let antiphonID = UUID().uuidString
    let nocturneID = UUID().uuidString
    func cleanUp() {
      _ = try? TestAdmin.query(
        SessionTrace.delete(table: "bibliographic_explication_nocturne_instances", where: "id='\(nocturneID)'")
          + "DELETE FROM bibliographic_explication_nocturnes WHERE id IN (SELECT nocturne_id FROM bibliographic_explication_nocturne_instances WHERE id='\(nocturneID)'); DELETE FROM bibliographic_antiphons WHERE id='\(antiphonID)';")
      work.remove()
    }
    do {
      let user = try admin.column("id")
      let largeTools = try Self.largeToolDefinitions()
      #expect(largeTools.utf8.count > 100_000, "Large tools payload should exceed 100 KB: \(largeTools.utf8.count)")
      let trace: [[String: String]] = [
        ["type": "tools", "content": largeTools],
        ["type": "thinking", "content": "Inspecting the page."],
        ["type": "text", "content": "Done."],
      ]
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO bibliographic_antiphons (id, bibliographic_madrigal_id, requested_by_user_id, image_service_ids_json, processing_status)
          VALUES ('\(antiphonID)', '\(work.madrigalID)', '\(user)', '[]', 'submitted');
        INSERT INTO bibliographic_explication_nocturnes (id, bibliographic_antiphon_id, submission_id, process, frame, instance_count)
         VALUES (md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, '\(antiphonID)', (SELECT batch_id FROM bibliographic_overtures WHERE id = '\(work.overtureID)'), 'explication', '1', 1)
         ON CONFLICT (id) DO UPDATE SET instance_count = bibliographic_explication_nocturnes.instance_count + 1;
        INSERT INTO bibliographic_explication_nocturne_instances (id, nocturne_id, instance, provider, model, result, nocturne_batch_id, duration_ms, created_at)
        VALUES ('\(nocturneID)', md5('head:' || ('\(antiphonID)'):: text || ':' || coalesce(('1')::text, ''))::uuid, 1, 'DeepSeek', 'deepseek-flash', 'passed', gen_random_uuid(), 1200, now());
        \(try SessionTrace.append(trace, table: "bibliographic_explication_nocturne_instances", id: nocturneID))
        COMMIT;
        """)
      let antiphon = "/mission-control/antiphons/bibliographic/\(antiphonID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(antiphon)
        let tools = page.locator(".computorium-session-tools").first
        let details = tools.locator("details").first
        let jsonToggle = tools.locator(".computorium-session-tool-call-json-toggle button").first

        try await expect(tools).toBeAttached()
        try await expect(tools.locator(".tool-result-box-view")).toHaveCount(0)

        // Clicking `{}` while the Tools card is closed must NOT eagerly
        // materialize all 39 tool definition boxes or open the accordion.
        try await jsonToggle.click()
        try await expect(tools).toHaveAttribute("data-json", "true")
        try await expect(tools.locator(".tool-result-box-view")).toHaveCount(0)
        #expect(try await page.evaluate(
          "!document.querySelector('.computorium-session-tools details').hasAttribute('open')", as: Bool.self),
          "Clicking JSON toggle leaves a closed Tools accordion closed")
        #expect(try await page.evaluate(
          "document.documentElement.getAttribute('data-wasm-callback-error') === null", as: Bool.self),
          "No WASM trap when toggling JSON on a closed Tools card")

        // Switch JSON back off while still closed, then open the Tools accordion.
        try await jsonToggle.click()
        try await expect(tools).toHaveAttribute("data-json", "false")
        try await expect(tools.locator(".tool-result-box-view")).toHaveCount(0)

        try await tools.locator(".accordion-summary").first.click()
        try await expect(details).toHaveAttribute("data-open-finished", "true")
        try await expect(tools.locator(".tool-result-box-view")).toHaveCount(1)
        #expect(try await page.evaluate(
          "document.querySelectorAll('.computorium-session-tools .tool-result-box-view > .tool-fields-view > .tool-field-group').length === 39",
          as: Bool.self), "All 39 tool definitions render inside the single gray box")
        #expect(try await page.evaluate(
          "document.querySelector('.computorium-session-tools details').hasAttribute('open')", as: Bool.self),
          "Tools accordion opens cleanly with details[open]")
        #expect(try await page.evaluate(
          "document.documentElement.getAttribute('data-wasm-callback-error') === null", as: Bool.self),
          "No WASM trap when opening the 39-tool accordion")

        // Verify the 52 KB multiline description (with escaped XML) and the
        // 13-level deeply nested leaf datum rendered intact, with exact wrapper keys.
        #expect(try await page.evaluate("""
          (() => {
            const box = document.querySelector('.computorium-session-tools .tool-result-box-view');
            const block = box && box.querySelector('.tool-field-block');
            const labels = [...box.querySelectorAll('.datum-label')].map(el => el.textContent.trim());
            return !!block && block.textContent.length >= 52000
              && block.textContent.includes('<pb n="A1v" facs="https://example.org/iiif/1"/> &amp; <hi rend="italic">"literal"</hi>')
              && labels[0] === 'tools[0]' && labels.includes('type') && labels.includes('function')
              && labels.includes('tools[38]') && labels.includes('level_6') && labels.includes('level_1');
          })()
          """, as: Bool.self), "52 KB edit_tei description, wrapper keys, and 13-level nested schema render intact")

        // Toggling `{}` JSON on/off while open switches cleanly without trapping.
        try await jsonToggle.click()
        try await expect(tools).toHaveAttribute("data-json", "true")
        #expect(try await page.evaluate("""
          (() => {
            const pre = document.querySelector('.computorium-session-tools .computorium-session-tools-json');
            const box = document.querySelector('.computorium-session-tools .computorium-session-tool-definition');
            return !!pre && getComputedStyle(pre).display === 'block'
              && !!box && getComputedStyle(box).display === 'none'
              && document.documentElement.getAttribute('data-wasm-callback-error') === null;
          })()
          """, as: Bool.self), "Toggling JSON on while open displays the raw JSON without trapping")

        try await jsonToggle.click()
        try await expect(tools).toHaveAttribute("data-json", "false")
        #expect(try await page.evaluate("""
          (() => {
            const pre = document.querySelector('.computorium-session-tools .computorium-session-tools-json');
            const box = document.querySelector('.computorium-session-tools .computorium-session-tool-definition');
            return !!pre && getComputedStyle(pre).display === 'none'
              && !!box && getComputedStyle(box).display !== 'none'
              && document.querySelectorAll('.computorium-session-tools .tool-result-box-view').length === 1
              && document.querySelectorAll('.computorium-session-tools .tool-result-box-view > .tool-fields-view > .tool-field-group').length === 39
              && document.documentElement.getAttribute('data-wasm-callback-error') === null;
          })()
          """, as: Bool.self), "Toggling JSON off while open restores the single gray box with all 39 tools cleanly")

        try await page.expectNoErrors()
      }
    } catch {
      cleanUp()
      try await admin.remove(after: error)
    }
    cleanUp()
    try await admin.remove()
  }
}
