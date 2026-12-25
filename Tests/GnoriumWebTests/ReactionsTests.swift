import Foundation
import Testing
import WebTests
import WebTestsTesting

/// A locution's reactions (user, 2026-10-12, 2026-10-15): one row under
/// the controls, the pills most reacted first and the picker at its end;
/// each pill one chip hugging its emoji and count, the reader's own held
/// pressed, naming who reacted when hovered; a count opens who reacted, a
/// table in a dialog loaded into the page—a second pass of the page's
/// hydration, which leaves every ⓘ and its time as they were.
@Suite("Reactions", .serialized)
struct ReactionsTests {
  @Test(arguments: [BrowserEngine.chrome])
  func aCountOpensWhoReactedAndTheSecondPassLeavesTheTimes(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let reader = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let other: TestAdmin
    do { other = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false) }
    catch { try await reader.remove(after: error) }
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: reader) }
    catch {
      try? await other.remove()
      try await reader.remove(after: error)
    }
    let locutionID = UUID().uuidString
    func removeLocution() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM reactions WHERE reactable_id = '\(locutionID)';
        DELETE FROM locutions WHERE id = '\(locutionID)';
        COMMIT;
        """)
    }
    do {
      let readerID = try reader.column("id")
      let otherID = try other.column("id")
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(readerID)',
                  'The long s is consistent through the page.', now());
        INSERT INTO reactions (id, reactable_type, reactable_id, author_id, emoji, created_at)
          VALUES (gen_random_uuid(), 'locution', '\(locutionID)', '\(readerID)', '🎉', now() - interval '2 hours'),
                 (gen_random_uuid(), 'locution', '\(locutionID)', '\(otherID)', '🎉', now() - interval '1 hour'),
                 (gen_random_uuid(), 'locution', '\(locutionID)', '\(otherID)', '👍', now());
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [reader.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(locutionID)")
        try await expect(locution).toBeAttached()
        // Reactions are only on locutions: the thread's acts—here the
        // madrigal's creation—carry no picker and no pills.
        let creation = page.locator("#creation-\(scratch.madrigalID)")
        try await expect(creation).toBeAttached()
        try await expect(creation.locator(".reaction-picker-trigger")).toHaveCount(0)
        try await expect(creation.locator(".reactions-reaction")).toHaveCount(0)
        try await expect(locution.locator(".reaction-picker-trigger")).toHaveCount(1)
        // Counted by the thread, most reacted first—two 🎉, the reader's
        // among them, before one 👍, though the picker lists 👍 first.
        let party = locution.locator(".reactions-reaction").nth(0)
        let thumbs = locution.locator(".reactions-reaction").nth(1)
        try await expect(party.locator(".reactions-emoji")).toHaveText("🎉")
        try await expect(party).toHaveAttribute("data-reacted", "true")
        try await expect(party.locator(".reactions-count")).toHaveText("2")
        try await expect(thumbs.locator(".reactions-emoji")).toHaveText("👍")
        try await expect(thumbs).toHaveAttribute("data-reacted", "false")
        // Dedicated pills row above the controls row; inside `.reactions-row`,
        // the picker trigger sits before `.reactions-controls` on one line.
        let layout = try await locution.evaluate(
          """
          (el) => {
            const chips = el.querySelector('.reactions-chips');
            const row = el.querySelector('.reactions-row');
            const pills = [...chips.querySelectorAll('.reactions-reaction')].map(p => p.getBoundingClientRect());
            const picker = row.querySelector('.reaction-picker-trigger').getBoundingClientRect();
            const controls = row.querySelector('.reactions-controls').getBoundingClientRect();
            const middle = picker.top + picker.height / 2;
            return [
              chips.nextElementSibling === row,
              chips.getBoundingClientRect().bottom <= row.getBoundingClientRect().top,
              pills.length === 2,
              picker.right <= controls.left,
              !el.querySelector('.reactions-controls .reaction-picker-trigger'),
              middle > controls.top && middle < controls.bottom,
            ].join(' ');
          }
          """)
        #expect(layout == .string("true true true true true true"), "Pills row above picker + controls row: \(layout)")
        // One chip: emoji and count in one button, the picker's height, and
        // no form: a pill never toggles.
        let chip = try await party.evaluate(
          """
          (el) => {
            const buttons = el.querySelectorAll('button');
            const trigger = el.closest('.reactions-view').querySelector('.reaction-picker-trigger');
            return [buttons.length, !el.querySelector('form'), !!buttons[0].querySelector('.reactions-emoji'),
              !!buttons[0].querySelector('.reactions-count'),
              Math.abs(buttons[0].getBoundingClientRect().height - trigger.getBoundingClientRect().height) < 0.5].join(' ');
          }
          """)
        #expect(chip == .string("1 true true true true"), "One chip: \(chip)")
        // Each pill hugs what it holds: a longer count, a wider pill, and
        // the other pill as it was.
        let hugs = try await locution.evaluate(
          """
          (el) => {
            const [a, b] = el.querySelectorAll('.reactions-reaction');
            const before = [a.getBoundingClientRect().width, b.getBoundingClientRect().width];
            const count = a.querySelector('.reactions-count'), text = count.textContent;
            count.textContent = '120K';
            const after = [a.getBoundingClientRect().width, b.getBoundingClientRect().width];
            count.textContent = text;
            return Math.abs(before[0] - before[1]) < 1 && after[0] > after[1] + 8 && Math.abs(after[1] - before[1]) < 0.5
              && !el.querySelector('[data-count-width]');
          }
          """)
        #expect(hugs == .bool(true), "Each pill as wide as its own content")

        // Hovered, a pill names who reacted, first as the dialog lists them.
        let bubble = page.locator(".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content")
        try await party.locator(".reactions-count-button").hover()
        try await expect(bubble).toHaveText("\(other.username) and \(reader.username)")
        try await thumbs.locator(".reactions-count-button").hover()
        try await expect(bubble).toHaveText(other.username)
        try await page.mouse.move(x: 0, y: 0)
        try await expect(bubble).toHaveCount(0)

        // A pill pressed anywhere, its emoji too, opens who reacted; it
        // toggles nothing (user, 2026-10-15).
        let openDialog = page.locator(".reactions-reactors-dialog.dialog-view:modal")
        try await thumbs.locator(".reactions-emoji").click()
        try await expect(openDialog).toBeAttached()
        try await page.keyboard.press("Escape")
        try await expect(openDialog).toHaveCount(0)
        try await expect(thumbs).toHaveAttribute("data-reacted", "false")
        try await expect(thumbs.locator(".reactions-count")).toHaveText("1")

        // Reacting is the picker's, the reader's own selected in it. A
        // choice updates in place immediately and keeps the picker open for
        // multi-reacting; reconciling with the server preserves sort order
        // and updates reactor names.
        let trigger = locution.locator(".reaction-picker-trigger")
        let choice = { (emoji: String) in
          let encoded = emoji.addingPercentEncoding(
            withAllowedCharacters: CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
          ) ?? emoji
          return locution.locator(".reaction-picker-choices form[action$='/\(encoded)'] button")
        }
        try await trigger.click()
        try await expect(choice("🎉")).toHaveAttribute("aria-pressed", "true")
        try await expect(choice("👍")).toHaveAttribute("aria-pressed", "false")
        try await choice("👍").click()
        try await expect(thumbs).toHaveAttribute("data-reacted", "true")
        try await expect(thumbs.locator(".reactions-count")).toHaveText("2")
        // Picker stays open after clicking an emoji, with updated selection.
        try await expect(locution.locator(".reaction-picker-choices")).toBeVisible()
        try await expect(choice("👍")).toHaveAttribute("aria-pressed", "true")
        // A tie at two: 🎉, reacted with first, stays first.
        try await expect(party.locator(".reactions-emoji")).toHaveText("🎉")
        try await expect(locution.locator(".reactions-row > .reactions-lead > .reaction-picker-view .reaction-picker-trigger"))
          .toHaveCount(1)
        try await page.mouse.move(x: 0, y: 0)
        try await expect(bubble).toHaveCount(0)
        try await thumbs.locator(".reactions-count-button").hover()
        try await expect(bubble).toHaveText("\(reader.username) and \(other.username)")
        // Picker is still open: clicking 👍 again directly takes it back.
        try await choice("👍").click()
        try await expect(thumbs).toHaveAttribute("data-reacted", "false")
        try await expect(thumbs.locator(".reactions-count")).toHaveText("1")
        try await expect(choice("👍")).toHaveAttribute("aria-pressed", "false")
        try await expect(locution.locator(".reaction-picker-choices")).toBeVisible()
        // Escape closes the open picker.
        try await page.keyboard.press("Escape")
        try await expect(locution.locator(".reaction-picker-choices")).toBeHidden()
        try await page.mouse.move(x: 0, y: 0)
        let icons = "[...document.querySelectorAll('.reactions-when')].every(w => w.querySelector('svg'))"
        #expect(try await page.evaluate(icons, as: Bool.self), "Every ⓘ holds its icon")

        // The count opens who reacted: newest first, the reader last.
        let count = party.locator(".reactions-count-button")
        try await expect(count).toHaveAttribute("aria-label", "2 reactions: 🎉, show who reacted")
        try await count.click()
        let dialog = page.locator(".reactions-reactors-dialog.dialog-view:modal")
        try await expect(dialog).toBeAttached()
        try await expect(dialog.locator(".modal-dialog-title .reactions-emoji")).toHaveText("🎉")
        let table = dialog.locator(".reactors-view .table-tbody tr")
        try await expect(table).toHaveCount(2)
        try await expect(table.nth(0)).toContainText(other.username)
        try await expect(table.nth(1)).toContainText(reader.username)

        // Loading it ran the page's time hydration again: every ⓘ keeps its
        // icon, and its bubble still holds when, in the reader's clock.
        #expect(try await page.evaluate(icons, as: Bool.self), "A second pass leaves every ⓘ its icon")
        let stamps = try await page.evaluate(
          """
          [...document.querySelectorAll('[data-local-time-iso]')].every(w => {
            const sig = [w.dataset.localTimeIso || '', w.dataset.localTimeFormat || '', w.dataset.localTimePrefix || '', w.dataset.localTimeSuffix || ''].join('|');
            return w.dataset.localTimeWritten === sig;
          })
          """, as: Bool.self)
        #expect(stamps, "Each stamp written once, in the reader's clock")

        // Filtering loads into the dialog, never the page.
        let address = try await page.evaluate("location.href", as: String.self)
        let field = dialog.locator(".filter-bar-view input[type='text']").first
        try await field.fill(other.username)
        try await field.press("Enter")
        try await expect(table).toHaveCount(1)
        #expect(try await page.evaluate("location.href", as: String.self) == address)

        // Escape closes it, and the focus is back on the count.
        try await page.keyboard.press("Escape")
        try await expect(dialog).toHaveCount(0)
        #expect(try await page.evaluate(
          "document.activeElement.classList.contains('reactions-count-button')", as: Bool.self))

        // The picker's framed box is a medium button's height, border
        // included—40, small's 32 under the phone step at 320—as the pills
        // and the picker trigger are (user, 2026-10-15).
        let picker = locution.locator(".reaction-picker-choices")
        let frame = """
          (() => { const el = document.querySelector('#locution-\(locutionID)');
            return [el.querySelector('.reaction-picker-choices').getBoundingClientRect().height,
              el.querySelector('.reactions-reaction button').getBoundingClientRect().height
                - el.querySelector('.reaction-picker-trigger').getBoundingClientRect().height]; })()
          """
        try await locution.locator(".reaction-picker-trigger").click()
        try await expect(locution.locator(".reaction-picker-choices.reaction-picker-settled")).toBeVisible()
        #expect(try await page.evaluate(frame, as: [Double].self) == [40, 0])
        try await page.setViewport(width: 320, height: 812)
        #expect(try await page.evaluate(frame, as: [Double].self) == [32, 0])
        try await page.keyboard.press("Escape")
        try await expect(picker).toBeHidden()
        try await page.expectNoErrors()
      }
    } catch {
      removeLocution()
      scratch.remove()
      try? await other.remove()
      try await reader.remove(after: error)
    }
    removeLocution()
    scratch.remove()
    try await other.remove()
    try await reader.remove()
  }

  /// Two-row footer + `[⋯]` action menu + `WrapToStackView` chips round-trip
  /// across desktop and narrow phone widths: Row 1 `.reactions-row` keeps
  /// `[☺+] [M↓] [⋯] (i)` on one horizontal row at 1440px, 375px, and 320px;
  /// clicking `[⋯]` opens the top-layer 1-column menu of 4 full-width subtle
  /// pill buttons and Escape closes it; Row 2 `.reactions-decisions` sits
  /// directly underneath `.reactions-row` with `.locution-call-actions`; and
  /// `.reactions-chips` wraps from 8 pills on 1 row at 1440px into a balanced
  /// 4×2 grid at 375px and 320px and unstacks cleanly back to 1 row at 1440px.
  @Test(arguments: [BrowserEngine.chrome])
  func mergedReactionsRowAndChipsWrapAndUnstackAcrossViewports(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }
    let locutionID = UUID().uuidString
    func removeLocution() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM reactions WHERE reactable_id = '\(locutionID)';
        DELETE FROM locutions WHERE id = '\(locutionID)';
        COMMIT;
        """)
    }
    do {
      let adminID = try admin.column("id")
      let emojis = ["👍", "👎", "❤️", "🎉", "😄", "🤔", "👀", "🚀"]
      let reactionValues = emojis.enumerated().map { idx, emoji in
        "(gen_random_uuid(), 'locution', '\(locutionID)', '\(adminID)', '\(emoji)', now() - interval '\(emojis.count - idx) minutes')"
      }.joined(separator: ",\n")
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, kind, call_status, query, created_at)
          VALUES ('\(locutionID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(adminID)',
                  '@gnorium Check the catchword on frame 1.', 'call', 'pending', 'Check the catchword on frame 1.', now());
        INSERT INTO reactions (id, reactable_type, reactable_id, author_id, emoji, created_at)
          VALUES \(reactionValues);
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: Viewport(width: 1440, height: 900), cookies: [admin.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let locution = page.locator("#locution-\(locutionID)")
        let chips = locution.locator(".reactions-chips")
        let trigger = locution.locator(".reactions-actions-trigger")
        let menu = locution.locator(".reactions-actions-menu")
        let actions = locution.locator(".locution-actions")
        try await expect(chips.locator(".reactions-reaction")).toHaveCount(8)
        try await expect(actions.locator(":scope > *")).toHaveCount(4)
        try await expect(menu).toBeHidden()

        // Clicking `[⋯]` opens the top-layer `:popover-open` 1-column menu of
        // 4 full-width subtle pills (`aria-controls` matches menu id), and
        // Escape closes it and restores `document.activeElement` to `[⋯]`.
        try await expect(trigger).toHaveAttribute("aria-controls", "actions-\(locutionID)-menu")
        try await expect(menu).toHaveAttribute("id", "actions-\(locutionID)-menu")
        try await trigger.click()
        try await expect(menu).toBeVisible()
        try await expect(trigger).toHaveAttribute("aria-expanded", "true")
        let menuTopLayerAndHit = try await menu.evaluate("""
          (el) => {
            const items = [...el.querySelectorAll('.locution-actions > *')];
            const rects = items.map(n => n.getBoundingClientRect());
            const oneCol = rects.length === 4
              && rects.every((r, i) => i === 0 || r.top >= rects[i - 1].bottom + 7)
              && rects.every(r => Math.abs(r.left - rects[0].left) <= 1 && Math.abs(r.width - rects[0].width) <= 1);
            const inTopLayer = typeof el.showPopover !== 'function' || el.matches(':popover-open');
            const firstRect = rects[0];
            const hit = firstRect
              ? document.elementFromPoint(firstRect.left + firstRect.width / 2, firstRect.top + firstRect.height / 2)
              : null;
            const unobstructed = !!hit && el.contains(hit);
            return oneCol && inTopLayer && unobstructed;
          }
          """).bool == true
        #expect(menuTopLayerAndHit, "[⋯] menu opens unobstructed in top layer with 4 equal-width 1-column pills")
        try await page.keyboard.press("Escape")
        try await expect(menu).toBeHidden()
        try await expect(trigger).toHaveAttribute("aria-expanded", "false")
        let menuLeftTopLayer = try await menu.evaluate(
          "el => typeof el.showPopover !== 'function' || !el.matches(':popover-open')").bool == true
        #expect(menuLeftTopLayer, "[⋯] menu leaves top layer on Escape")
        try await expect(trigger).toBeFocused()

        let rowSummary = """
          (el) => {
            const groupRows = (nodes) => {
              const rows = [];
              for (const node of nodes) {
                const r = node.getBoundingClientRect();
                const found = rows.find(row => Math.abs(row.top - r.top) <= 3);
                if (found) found.items.push(r);
                else rows.push({ top: r.top, items: [r] });
              }
              return rows.sort((a, b) => a.top - b.top);
            };
            const row = el.querySelector('.reactions-row');
            const controls = [
              row.querySelector('.reaction-picker-trigger'),
              ...row.querySelector('.reactions-raw-info').children,
            ];
            const order = controls.map(c =>
              c.classList.contains('reaction-picker-trigger') ? 'picker'
              : c.classList.contains('locution-markdown-toggle') ? 'raw'
              : c.classList.contains('reactions-links') ? 'links'
              : c.classList.contains('reactions-actions') ? 'actions'
              : c.classList.contains('reactions-when') ? 'info' : 'other').join('>');
            const boxes = controls.map(c => c.getBoundingClientRect());
            const middles = boxes.map(b => b.top + b.height / 2);
            const rowOneLine = boxes.length === 4
              && middles.every(m => Math.abs(m - middles[0]) <= 2)
              && boxes.every((b, i) => i === 0 || boxes[i - 1].right <= b.left + 1);
            const decisions = el.querySelector('.reactions-decisions');
            const decisionsBelowRow = !!decisions
              && !!decisions.querySelector(':scope > .locution-call-actions')
              && row.getBoundingClientRect().bottom <= decisions.getBoundingClientRect().top + 1;
            const chipsEl = el.querySelector('.reactions-chips');
            const chipNodes = [...chipsEl.querySelectorAll(':scope > .reactions-reaction')];
            const chipRows = groupRows(chipNodes);
            const chipRowCounts = chipRows.map(r => r.items.length).join(',');
            const chipsAligned = chipRows.length === 2 && chipRows[0].items.length === 4 && chipRows[1].items.length === 4
              && [0, 1, 2, 3].every(i => Math.abs(chipRows[0].items[i].left - chipRows[1].items[i].left) <= 1.5);
            return JSON.stringify({
              order,
              rowOneLine,
              decisionsBelowRow,
              chipsStacked: chipsEl.dataset.wrapStacked,
              chipsDisplay: getComputedStyle(chipsEl).display,
              chipRowCounts,
              chipsAligned,
            });
          }
          """
        let settled = "new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(1))))"

        // Desktop (1440px): Row 1 in `picker>raw>actions>info` order on 1 row,
        // Row 2 `.reactions-decisions` underneath; 8 reaction pills on 1 row.
        try await expect(chips).toHaveAttribute("data-wrap-stacked", "false")
        _ = try await page.evaluate(settled, as: Int.self)
        let desktopBefore = try await locution.evaluate(rowSummary).string ?? ""
        #expect(
          desktopBefore == #"{"order":"picker>raw>actions>info","rowOneLine":true,"decisionsBelowRow":true,"chipsStacked":"false","chipsDisplay":"flex","chipRowCounts":"8","chipsAligned":false}"#,
          "Desktop 1440px layout: \(desktopBefore)")
        try await page.expectNoHorizontalOverflow()

        // Narrow phone widths (375px and 320px): Row 1 stays on 1 crisp row,
        // balanced 4×2 `.reactions-chips`, zero horizontal overflow.
        for width in [375, 320] {
          try await page.setViewport(width: width, height: 812)
          try await expect(chips).toHaveAttribute("data-wrap-stacked", "true")
          _ = try await page.evaluate(settled, as: Int.self)
          let narrow = try await locution.evaluate(rowSummary).string ?? ""
          #expect(
            narrow == #"{"order":"picker>raw>actions>info","rowOneLine":true,"decisionsBelowRow":true,"chipsStacked":"true","chipsDisplay":"grid","chipRowCounts":"4,4","chipsAligned":true}"#,
            "Narrow \(width)px layout: \(narrow)")
          try await page.expectNoHorizontalOverflow()
        }

        // Widen back to 1440px: `.reactions-chips` unstacks cleanly to 1 row
        // with no sticky data-wrap-stacked state and zero horizontal overflow.
        try await page.setViewport(width: 1440, height: 900)
        try await expect(chips).toHaveAttribute("data-wrap-stacked", "false")
        _ = try await page.evaluate(settled, as: Int.self)
        let desktopAfter = try await locution.evaluate(rowSummary).string ?? ""
        #expect(desktopAfter == desktopBefore, "Widened back to 1440px: \(desktopAfter) vs \(desktopBefore)")
        try await page.expectNoHorizontalOverflow()
        try await page.expectNoErrors()
      }
    } catch {
      removeLocution()
      scratch.remove()
      try await admin.remove(after: error)
    }
    removeLocution()
    scratch.remove()
    try await admin.remove()
  }

  /// Full 5-control human footer `[☺+] [M↓] [⚓] [⋯] (i)` when a human locution
  /// has related reply notes: verifies exact control ordering across 1440px,
  /// 375px, and 320px, confirms bare `(i)` sits at the very end after `[⋯]`,
  /// confirms `[⚓]` opens its 1-column related-acts popover with jump links,
  /// and confirms opening a second `[⋯]` menu closes the first and Escape
  /// restores `document.activeElement` to `[⋯]`.
  @Test(arguments: [BrowserEngine.chrome])
  func fullFiveControlHumanFooterOrdersControlsAndOpensAnchorPopover(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let scratch: ScratchCommit
    do { scratch = try ScratchCommit(owner: admin) }
    catch { try await admin.remove(after: error) }
    let parentID = UUID().uuidString
    let reply1ID = UUID().uuidString
    let reply2ID = UUID().uuidString
    func removeLocutions() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM reactions WHERE reactable_id IN ('\(parentID)', '\(reply1ID)', '\(reply2ID)');
        DELETE FROM locutions WHERE id IN ('\(reply2ID)', '\(reply1ID)', '\(parentID)');
        COMMIT;
        """)
    }
    do {
      let adminID = try admin.column("id")
      _ = try TestAdmin.query(
        """
        BEGIN;
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, content, created_at)
          VALUES ('\(parentID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(adminID)',
                  'Check the spelling of the catchword on frame 1.', now() - interval '3 minutes');
        INSERT INTO locutions (id, locutable_type, locutable_id, author_id, parent_id, content, created_at)
          VALUES ('\(reply1ID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(adminID)', '\(parentID)',
                  'Confirmed against the top line of frame 2.', now() - interval '2 minutes'),
                 ('\(reply2ID)', 'bibliographic_madrigal', '\(scratch.madrigalID)', '\(adminID)', '\(parentID)',
                  'Second confirmation from the collation note.', now() - interval '1 minute');
        COMMIT;
        """)
      try await withPage(engine, gnorium, viewport: Viewport(width: 1440, height: 900), cookies: [admin.cookie]) { page in
        try await page.openHydrated(scratch.madrigalPath)
        let parent = page.locator("#locution-\(parentID)")
        let reply1 = page.locator("#locution-\(reply1ID)")
        try await expect(parent).toBeAttached()
        try await expect(reply1).toBeAttached()

        let checkFiveControls = """
          (el) => {
            const row = el.querySelector('.reactions-row');
            const controls = [
              row.querySelector('.reaction-picker-trigger'),
              ...row.querySelector('.reactions-raw-info').children,
            ];
            const order = controls.map(c =>
              c.classList.contains('reaction-picker-trigger') ? 'picker'
              : c.classList.contains('locution-markdown-toggle') ? 'raw'
              : c.classList.contains('reactions-links') ? 'links'
              : c.classList.contains('reactions-actions') ? 'actions'
              : c.classList.contains('reactions-when') ? 'info' : 'other').join('>');
            const boxes = controls.map(c => c.getBoundingClientRect());
            const middles = boxes.map(b => b.top + b.height / 2);
            const oneLine = boxes.length === 5
              && middles.every(m => Math.abs(m - middles[0]) <= 2)
              && boxes.every((b, i) => i === 0 || boxes[i - 1].right <= b.left + 1);
            const infoIsBareLast = controls[4]?.classList.contains('reactions-when')
              && !controls[4]?.querySelector('button')
              && controls[3]?.classList.contains('reactions-actions');
            return JSON.stringify({ order, oneLine, infoIsBareLast });
          }
          """

        for width in [1440, 375, 320] {
          try await page.setViewport(width: width, height: 812)
          _ = try await page.evaluate(
            "new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(1))))",
            as: Int.self)
          let summary = try await parent.evaluate(checkFiveControls).string ?? ""
          #expect(
            summary == #"{"order":"picker>raw>links>actions>info","oneLine":true,"infoIsBareLast":true}"#,
            "5-control human footer at \(width)px: \(summary)")
          try await page.expectNoHorizontalOverflow()
        }

        // `[⚓]` opens its 1-column monospace popover with both related reply jump links.
        try await page.setViewport(width: 1440, height: 900)
        let anchorTrigger = parent.locator(".reactions-links-trigger")
        try await anchorTrigger.click()
        let anchorPopover = page.locator(".tooltip-view[data-portal='true'][data-visible='true'] .reactions-links-bubble")
        try await expect(anchorPopover).toBeVisible()
        try await expect(anchorPopover.locator("a.reactions-links-note[href='#locution-\(reply1ID)']")).toHaveCount(1)
        try await expect(anchorPopover.locator("a.reactions-links-note[href='#locution-\(reply2ID)']")).toHaveCount(1)
        let popoverOneCol = try await anchorPopover.evaluate(
          """
          (el) => {
            const notes = [...el.querySelectorAll('a.reactions-links-note')];
            const rects = notes.map(n => n.getBoundingClientRect());
            return notes.length === 2
              && rects[1].top >= rects[0].bottom - 0.5
              && Math.abs(rects[1].left - rects[0].left) <= 1.5;
          }
          """).bool == true
        #expect(popoverOneCol, "[⚓] popover stacks related notes in 1 column")
        try await page.keyboard.press("Escape")
        try await expect(anchorPopover).toHaveCount(0)

        // Opening a second `[⋯]` menu closes the first; Escape restores focus to `[⋯]`.
        // Use `parent` and `reply2` (separated by `reply1`) so neither popover
        // overlaps the other's trigger button regardless of flip direction.
        let reply2 = page.locator("#locution-\(reply2ID)")
        let parentMore = parent.locator(".reactions-actions-trigger")
        let parentMenu = parent.locator(".reactions-actions-menu")
        let replyMore = reply2.locator(".reactions-actions-trigger")
        let replyMenu = reply2.locator(".reactions-actions-menu")
        try await expect(parentMore).toHaveAttribute("aria-controls", "actions-\(parentID)-menu")
        try await expect(replyMore).toHaveAttribute("aria-controls", "actions-\(reply2ID)-menu")

        try await replyMore.click()
        try await expect(replyMenu).toBeVisible()
        try await expect(replyMore).toHaveAttribute("aria-expanded", "true")
        let replyPopoverOpen = try await replyMenu.evaluate(
          "el => typeof el.showPopover !== 'function' || el.matches(':popover-open')").bool == true
        #expect(replyPopoverOpen, "reply [⋯] menu opens via native popover top layer")

        try await parentMore.click()
        try await expect(replyMenu).toBeHidden()
        try await expect(replyMore).toHaveAttribute("aria-expanded", "false")
        try await expect(parentMenu).toBeVisible()
        try await expect(parentMore).toHaveAttribute("aria-expanded", "true")
        let parentPopoverOpen = try await parentMenu.evaluate(
          "el => typeof el.showPopover !== 'function' || el.matches(':popover-open')").bool == true
        #expect(parentPopoverOpen, "parent [⋯] menu opens via native popover top layer")

        try await page.keyboard.press("Escape")
        try await expect(parentMenu).toBeHidden()
        try await expect(parentMore).toHaveAttribute("aria-expanded", "false")
        try await expect(parentMore).toBeFocused()
        try await page.expectNoErrors()
      }
    } catch {
      removeLocutions()
      scratch.remove()
      try await admin.remove(after: error)
    }
    removeLocutions()
    scratch.remove()
    try await admin.remove()
  }
}
