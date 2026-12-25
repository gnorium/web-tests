import Foundation
import Testing
import WebTests
import WebTestsTesting

/// One Suggest is one revision (user, 2026-10-08): an object's Revise
/// page files whatever was changed—its fields, any number of markups
/// edited in its reader, the prompts of the process it would be committed
/// for—as one row, accepted whole; each diff is drawn live where it is made,
/// and the revision's page draws each in the record's tree. Suggest lands
/// on the object's own page at the suggestion's locution; the revision is
/// accepted or rejected there or on its own page, and each object's
/// Revisions page is read-only. Prompts are in force only once the
/// object is committed. A process's prompt page is read-only. All of it
/// under a throwaway contributor's account; Chrome, desktop.
@Suite("Revise pages", .serialized)
struct RevisePagesTests {
  /// The object's page at a suggestion's locution in its thread.
  static func atLocution(_ path: String) -> @Sendable (URL) -> Bool {
    { url in url.path == path && (url.fragment ?? "").hasPrefix("revision-") }
  }

  /// Revise opens on the image the object's reader is showing (user,
  /// 2026-10-10): the Evidence roster's selected row, carried as
  /// `?frame=` into the Revise link as the reader turns; the Revise
  /// page's reader and editor open there, and its way back to the object
  /// (the breadcrumb) names the image on screen too.
  @Test(arguments: [BrowserEngine.chrome])
  func reviseOpensOnTheImageOnScreen(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor)
    let services = (1...3).map { "https://web-tests.invalid/iiif/p\($0)" }
    let objectURL = "/mission-control/madrigals/bibliographic/\(commit.madrigalID)"
    do {
      let pages = (1...3).map {
        #"<pb n=\"\#($0)\" facs=\"https://web-tests.invalid/iiif/p\#($0)/full/1300,/0/default.jpg\"/><p>Line \#($0)</p>"#
      }.joined()
      _ = try TestAdmin.query(
        """
        UPDATE bibliographic_madrigals SET
          proposed_content_json = '{"teiXml":"<TEI><text><body>\(pages)</body></text></TEI>"}'
        WHERE id = '\(commit.madrigalID)'
        """)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated(commit.madrigalPath)
        let rows = page.locator("#madrigal-frames .roster-row")
        try await expect(rows).toHaveCount(3)
        let revise = page.locator("a[data-value='revise']")
        try await expect(revise).toHaveAttribute("href", "\(objectURL)/revise")
        // Item 3 selected: the reader on image 3, Revise opening there.
        try await rows.nth(2).click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the madrigal at image 3") { $0.query == "frame=3" }
        try await expect(page.locator("#madrigal-frames .roster-row-selected"))
          .toHaveAttribute("data-computorium-session-id", "2")
        try await expect(revise).toHaveAttribute("href", "\(objectURL)/revise?frame=3")
        try await revise.click()
        try await expect(page).toHaveURL("the Revise page at image 3") {
          $0.path == "\(objectURL)/revise" && $0.query == "frame=3"
        }
        let viewer = page.locator(".revise-bibliographic-object .artifact-view")
        try await expect(viewer).toHaveAttribute("data-artifact-hydrated", "true")
        try await expect(viewer.locator(".artifact-page-nav .page-box")).toHaveValue("3")
        try await expect(viewer.locator(".tei-page[data-active='true']")).toHaveAttribute("data-service-id", services[2])
        try await expect(viewer.locator(".tei-page[data-active='true'] .tei-page-edit textarea")).toHaveCount(1)
        // The way back names the image on screen, and follows the pager.
        let back = page.locator(".breadcrumb-link[href='\(objectURL)?frame=3']")
        try await expect(back).toHaveCount(1)
        try await viewer.locator(".pagination-prev").first.click()
        try await expect(viewer.locator(".artifact-page-nav .page-box")).toHaveValue("2")
        try await expect(page).toHaveURL("the Revise page at image 2") { $0.query == "frame=2" }
        let backAtTwo = page.locator(".breadcrumb-link[href='\(objectURL)?frame=2']")
        try await expect(backAtTwo).toHaveCount(1)
        try await backAtTwo.click()
        try await expect(page).toHaveURL("the madrigal at image 2") {
          $0.path == commit.madrigalPath && $0.query == "frame=2"
        }
        try await expect(page.locator("#madrigal-frames .roster-row-selected"))
          .toHaveAttribute("data-computorium-session-id", "1")
        // The object's pager turns the roster and the Revise link alike.
        let reader = page.locator(".madrigal-object .artifact-view")
        try await expect(reader).toHaveAttribute("data-artifact-hydrated", "true")
        try await reader.locator(".pagination-next").first.click()
        try await expect(page.locator("#madrigal-frames .roster-row-selected"))
          .toHaveAttribute("data-computorium-session-id", "2")
        try await expect(revise).toHaveAttribute("href", "\(objectURL)/revise?frame=3")
        try await reader.locator(".pagination-prev").first.click()
        try await reader.locator(".pagination-prev").first.click()
        try await expect(page.locator("#madrigal-frames .roster-row-selected"))
          .toHaveAttribute("data-computorium-session-id", "0")
        try await expect(revise).toHaveAttribute("href", "\(objectURL)/revise")
      }
    } catch {
      commit.remove()
      try await contributor.remove(after: error)
    }
    commit.remove()
    try await contributor.remove()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func oneSuggestFilesFieldsAndMarkupsAsOneRevision(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let user = try contributor.column("id")
    // The witness's pages served on this machine: the ring is checked
    // with the image shown too, which needs an image to show.
    let fixture = try await FixtureServer.threePageManifest()
    defer { fixture.stop() }
    let commit = try ScratchCommit(owner: contributor, sourceURL: fixture.baseURL + "/manifest.json")
    func remove() {
      _ = try? TestAdmin.query("DELETE FROM revisions WHERE requested_by_user_id = '\(user)'")
      commit.remove()
    }
    do {
      // Two images; the digitization's required provider.
      _ = try TestAdmin.query(
        #"""
        UPDATE bibliographic_madrigals SET
          metadata_json = (metadata_json::jsonb || '{"title":"Web tests original title","provider":"folger_shakespeare_library"}'::jsonb)::text,
          proposed_content_json = '{"teiXml":"<TEI><text><body><pb n=\"1\" facs=\"\#(fixture.baseURL)/page-1/full/1300,/0/default.jpg\"/><div><p>Old line</p></div><pb n=\"2\" facs=\"\#(fixture.baseURL)/page-2/full/1300,/0/default.jpg\"/><p>Kept line</p><pb n=\"3\" facs=\"\#(fixture.baseURL)/page-3/full/1300,/0/default.jpg\"/></body></text></TEI>"}'
        WHERE id = '\#(commit.madrigalID)'
        """#)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        // The process's page is read-only and has no associated line (the vignette page does).
        let processURL = "/mission-control/prompts/bibliographic/explication"
        try await page.openHydrated(processURL)
        try await expect(page.locator("a[href='\(processURL)/revise']")).toHaveCount(0)
        try await expect(page.locator(".associated-links-view")).toHaveCount(0)

        try await page.openHydrated("\(commit.madrigalPath)/revise")
        try await expect(page.locator(".testament-tree-diff-view")).toHaveCount(1)
        try await expect(page.locator(".tei-page-edit textarea")).toHaveCount(3)
        // One Suggest, at the end: none per page, no Diff toggle, no scope,
        // and no prompt: a process's prompts are revised on a palinode of
        // their vignette (user, 2026-10-20).
        try await expect(page.locator("button[type='submit']").filter(hasText: "Suggest")).toHaveCount(1)
        try await expect(page.locator(".testament-suggest")).toHaveCount(0)
        try await expect(page.locator(".prompt-revision-fields-diff-toggle")).toHaveCount(0)
        try await expect(page.locator("input[name='scope']")).toHaveCount(0)
        try await expect(page.locator(".prompt-revision-fields-view")).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()

        // Opening the formatted editor alone files no diff or revision.
        try await page.locator("button[type='submit']").filter(hasText: "Suggest").click()
        try await expect(page.locator(".alert-view").filter(hasText: "Nothing was changed."), timeout: .seconds(15)).toBeVisible()
        let untouched = try TestAdmin.query("SELECT count(*) FROM revisions WHERE revisable_id = '\(commit.madrigalID)'")
        #expect(untouched.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        try await page.openHydrated("\(commit.madrigalPath)/revise")

        // The fields and a markup, each diff drawn as it is made.
        try await page.locator("[data-revise-form] input[name='title']").first.fill("Web tests title")
        // The editor opens on the stored text formatted, as Raw shows it
        // (`TEIView.shownCode`, user 2026-11-05: stored TEI is formatted;
        // this one was written before, on one line), headed as every view
        // of a page is (user, 2026-10-14): this document declares no
        // renditions, so no header.
        let initial = try await page.evaluate(
          "(() => document.querySelector('.tei-page-edit textarea').value)()", as: String.self)
        #expect(
          initial == "<TEI xmlns=\"http://www.tei-c.org/ns/1.0\">\n<text><body>\n<div>\n  <p>Old line</p>\n</div>\n</body></text>\n</TEI>",
          "The editor's initial text: \(initial)")
        _ = try await page.evaluate(
          """
          (() => {
            const area = document.querySelector('.tei-page-edit textarea')
            area.value = area.value.replace('Old line', 'New line')
            area.dispatchEvent(new Event('input', { bubbles: true }))
            return true
          })()
          """, as: Bool.self)
        try await expect(page.locator(".testament-diff[data-edited='true']")).toHaveCount(1)
        // Byte for byte, against what the editor showed (user, 2026-10-15):
        // the paragraph's one line changed.
        let code = page.locator(".testament-diff[data-edited='true'] .diff-view[data-diff-mode='code']")
        try await expect(code.locator(".diff-row[data-diff-line='removed']")).toHaveCount(1)
        try await expect(code.locator(".diff-row[data-diff-line='inserted']")).toHaveCount(1)
        // Headed both sides: the document's four lines around it, and the
        // division's two.
        try await expect(code.locator(".diff-row[data-diff-line='unchanged']")).toHaveCount(6)
        if let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] {
          _ = try await page.evaluate(
            "(() => { document.querySelector(\".testament-diff[data-edited='true'] .diff-view\").scrollIntoView({block: 'center'}); return 1 })()",
            as: Int.self)
          try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("code-diff.png"))
        }
        try await page.locator(".revision-form button[type='submit']").click()
        // Back on the madrigal, at the suggestion's locution.
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the madrigal at its locution", where: Self.atLocution(commit.madrigalPath))
        let stored = try TestAdmin.query(
          """
          SELECT count(*) || ' ' || bool_and(content_json IS NOT NULL)::text || ' '
            || max(json_array_length(pages_json::json)) || ' ' || bool_and(prompt_changes_json IS NULL)::text
          FROM revisions WHERE requested_by_user_id = '\(user)'
          """)
        #expect(stored == "1 true 1 true", "One row holding both, no prompt: \(stored)")
      }
      let id = try TestAdmin.query("SELECT upper(id::text) FROM revisions WHERE requested_by_user_id = '\(user)'")
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        // The thread says who suggested it, its size and what it changed,
        // each linked, and offers an admin its verdicts.
        // The suggester's avatar on their event (the key alone: the
        // src is what the page needs of it).
        _ = try TestAdmin.query("UPDATE users SET avatar_key = 'avatars/\(user)/webtest.webp' WHERE id = '\(user)'")
        try await page.openHydrated(commit.madrigalPath)
        _ = try TestAdmin.query("UPDATE users SET avatar_key = NULL WHERE id = '\(user)'")
        let event = page.locator("#revision-\(id)")
        try await expect(event.locator(".avatar-view img").first)
          .toHaveAttribute("src", "/avatars/\(user)?v=webtest")
        try await expect(event).toContainText("suggested revision")
        try await expect(event.locator(".diff-size-added")).toBeVisible()
        try await expect(event.locator(".thread-event-changed a").first).toBeVisible()
        try await expect(event.locator("form[action$='/accept'] button")).toHaveCount(1)
        try await expect(event.locator("form[action$='/reject'] button")).toHaveCount(1)
        // Reactions are only on locutions: the suggestion takes none.
        try await expect(event.locator(".reaction-picker-trigger")).toHaveCount(0)
        try await expect(event.locator(".reactions-reaction")).toHaveCount(0)
        try await Self.expectChangedLinksLand(page, revision: id, on: "\(commit.madrigalPath)/revisions/\(id)")

        // Its page draws each diff where it is made: the record's tree,
        // the markup under its image; no prompts.
        try await page.openHydrated("\(commit.madrigalPath)/revisions/\(id)")
        try await expect(page.locator(".testament-tree-diff-view")).toHaveCount(1)
        // Under no heading of its own: the source diff, both sides laid out.
        try await expect(page.getByText("Markup of image 1")).toHaveCount(0)
        let pageDiff = page.locator(".testament-diff[data-edited='true'] .diff-view[data-diff-mode='code']").first
        try await expect(pageDiff).toBeAttached()
        // The page's diff is code against code, under Raw alone (user,
        // 2026-10-10): hidden with the rendering, shown with the markup,
        // and no rendered diff at all.
        try await expect(page.locator(".testament-diff .diff-view[data-diff-mode='rendered']")).toHaveCount(0)
        try await expect(pageDiff).toBeHidden()
        try await page.locator(".artifact-xml-toggle button").first.click()
        try await expect(pageDiff).toBeVisible()
        try await page.locator(".artifact-xml-toggle button").first.click()
        try await expect(pageDiff).toBeHidden()
        // The changed page's markup pane alone wears the ring (user,
        // 2026-10-09): never the whole card, the image pane or the pager's
        // number; the diff under it stands unboxed, as a changed field's
        // Diff line does.
        let unringed = try await page.evaluate(
          """
          (() => {
            const slot = document.querySelector(".testament-diff[data-edited='true']")
            if (!slot) return 'no diff'
            const boxed = [slot, ...slot.querySelectorAll('.frame-diff-view')].filter((el) => {
              const style = getComputedStyle(el)
              return style.borderTopStyle !== 'none' || style.outlineStyle !== 'none'
            })
            const viewer = document.querySelector('.artifact-view')
            const markup = viewer.querySelector('.artifact-markup')
            const pager = viewer.querySelector('.artifact-page-nav input')
            if (markup.dataset.diffState !== 'changed') return `markup ${markup.dataset.diffState}`
            if (viewer.dataset.diffState || (pager && pager.dataset.diffState)) return 'card or pager ringed'
            const frame = markup.closest('.artifact-markup-box')
            if (!frame || frame.dataset.ring !== 'changed' || getComputedStyle(frame).outlineStyle === 'none') return 'markup unringed'
            return boxed.length === 0 ? 'ok' : `boxed ${boxed.length}`
          })()
          """, as: String.self)
        #expect(unringed == "ok", "The change ring is not on the markup pane alone: \(unringed)")
        // The ring on all four sides of the pane, border and outline in the
        // state's color (a modification orange), the pane's box wearing
        // both, the outline just outside the border (user, 2026-11-05:
        // "Draw the ring outside", so it never lies over the page's
        // outermost pixel), in the 1px the box keeps clear inside the
        // viewer that clips it; the pane itself without padding; the TEI
        // view and its rendered layer with no inset of their own (user,
        // 2026-11-05: none on any pane, the text edge to edge as the image
        // is). With the image put away and shown alike.
        let ring = """
          (() => {
            const probe = document.createElement('span'); document.body.append(probe)
            probe.style.borderColor = 'var(--border-color-orange)'
            const orange = getComputedStyle(probe).borderTopColor; probe.remove()
            const card = document.querySelector('.artifact-view')
            const pane = card.querySelector('.artifact-markup')
            const box = pane.closest('.artifact-markup-box')
            const style = getComputedStyle(box)
            for (const side of ['Top', 'Right', 'Bottom', 'Left']) {
              if (style['border' + side + 'Style'] !== 'solid') return side + ' border ' + style['border' + side + 'Style']
              if (style['border' + side + 'Color'] !== orange) return side + ' border ' + style['border' + side + 'Color']
              if (getComputedStyle(pane)['padding' + side] !== '0px') return side + ' padding ' + getComputedStyle(pane)['padding' + side]
            }
            if (style.outlineStyle !== 'solid' || style.outlineColor !== orange) return 'outline ' + style.outlineStyle + ' ' + style.outlineColor
            if (style.outlineWidth !== '1px' || style.outlineOffset !== '0px') return 'outline ' + style.outlineWidth + ' at ' + style.outlineOffset
            if (getComputedStyle(box, '::after').content !== 'none') return 'a ring layer stands over the pane'
            const viewer = card.querySelector('.artifact-viewer-container')
            const a = viewer.getBoundingClientRect(), b = box.getBoundingClientRect()
            const flush = (x, y) => Math.abs(x - y) < 1
            // In from the viewer by the outline's 1px alone.
            if (!flush(a.left + viewer.clientLeft + 1, b.left) || !flush(a.top + viewer.clientTop + 1, b.top) || !flush(a.bottom - viewer.clientTop - 1, b.bottom)) return 'inset ' + [b.left - a.left - viewer.clientLeft, b.top - a.top - viewer.clientTop, a.bottom - viewer.clientTop - b.bottom].join(' ')
            if (card.dataset.canvasShown === 'false' && !flush(a.right - viewer.clientLeft - 1, b.right)) return 'inset at the end ' + (a.right - viewer.clientLeft - b.right)
            const view = pane.querySelector('.tei-view')
            const inner = getComputedStyle(view)
            if (inner.paddingLeft !== '0px' || inner.paddingTop !== '0px') return 'view inset ' + inner.padding
            const text = getComputedStyle(view.querySelector("[data-layer='rendering']"))
            if (text.paddingLeft !== '0px' || text.paddingTop !== '0px') return 'text inset ' + text.padding
            if (!flush(view.getBoundingClientRect().left, b.left + 1)) return 'view ' + (view.getBoundingClientRect().left - b.left)
            return 'ok ' + card.dataset.canvasShown
          })()
          """
        let putAway = try await page.evaluate(ring, as: String.self)
        #expect(putAway == "ok false", "Image put away: \(putAway)")
        try await page.locator(".artifact-canvas-toggle button").first.click()
        try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "true")
        #expect(try await page.evaluate(ring, as: String.self) == "ok true", "Image shown")
        // Ringed, the label still stands at the header row's own padding, the
        // ring moving nothing (user, 2026-11-05: "label without padding would
        // look wack, remove additional padding we added but not 0 it, keep
        // header overall padding"; TEILayoutTests has it unringed).
        #expect(
          try await page.evaluate("!!document.querySelector('.artifact-markup-box').dataset.ring", as: Bool.self),
          "the pane's box is ringed")
        let aligned = try await page.evaluate(TEILayoutTests.labelAtTheRowsPadding, as: String.self)
        #expect(aligned == "ok", "Ringed, label and the header row's padding: \(aligned)")
        // Canvas shown: read the pixels.
        RingPixels.expectTwoPixels(try await RingPixels.read(page, colorVariable: "--border-color-orange"), "desktop, image shown")
        try await page.locator(".artifact-canvas-toggle button").first.click()
        try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "false")
        RingPixels.expectTwoPixels(try await RingPixels.read(page, colorVariable: "--border-color-orange"), "desktop, image put away")
        // Scrolled (the code under the ring), the phone, and zoomed.
        _ = try await page.evaluate(
          """
          (() => {
            for (const el of document.querySelectorAll('.artifact-markup-box, .artifact-markup-box *')) {
              if (el.scrollHeight > el.clientHeight) el.scrollTop = 40
              if (el.scrollWidth > el.clientWidth) el.scrollLeft = 20
            }
            return 1
          })()
          """, as: Int.self)
        RingPixels.expectTwoPixels(try await RingPixels.read(page, colorVariable: "--border-color-orange"), "desktop, scrolled")
        for (name, viewport) in [
          ("phone", Viewport.phone), ("zoomed 2x", Viewport(width: 1400, height: 900, deviceScaleFactor: 2)),
          ("phone, image shown", Viewport.phone),
        ] {
          try await page.setViewport(viewport)
          if name.hasSuffix("image shown") {
            try await page.locator(".artifact-canvas-toggle button").first.click()
            try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "true")
          }
          RingPixels.expectTwoPixels(try await RingPixels.read(page, colorVariable: "--border-color-orange"), name)
        }
        try await page.setViewport(.desktop)
        if try await page.evaluate("document.querySelector('.artifact-view').dataset.canvasShown", as: String.self) == "true" {
          try await page.locator(".artifact-canvas-toggle button").first.click()
        }
        try await expect(page.locator(".artifact-view")).toHaveAttribute("data-canvas-shown", "false")
        try await expect(page.locator(".prompt-change-view")).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()
        // Its verdicts here too, posting to the thread's routes. No
        // Locution row in its Pedigree: a locution is an event in a thread,
        // not an object.
        try await expect(page.locator("form#revision-accept[action$='/revisions/\(id)/accept']")).toHaveCount(1)
        try await expect(page.locator(".pedigree-view").getByText("Locution", exact: true)).toHaveCount(0)

        // Accepted from the thread, back at its locution.
        try await page.openHydrated(commit.madrigalPath)
        try await expect(page.locator(".prompt-previews-slot"), timeout: .seconds(20))
          .toHaveAttribute("aria-busy", "false")
        // The madrigal's Evidence roster marks explication (user,
        // 2026-10-09): a first reading's pages green discs, markup added;
        // never a Computorium status.
        let roster = page.locator("#madrigal-frames")
        try await expect(roster.locator(".roster-status[data-mark='disc'][data-tone='green']").first).toBeAttached()
        try await expect(roster.locator(".roster-status[data-status]")).toHaveCount(0)
        try await page.locator("#revision-\(id) form[action$='/accept'] button").click()
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the madrigal at its locution", where: Self.atLocution(commit.madrigalPath))
        try await expect(page.locator("#revision-\(id)-verdict-1")).toContainText("as accepted")

        // The unified Revisions list filtered to this madrigal reads it,
        // keeping Object ID in the filter bar and linking its own page.
        try await page.openHydrated("/mission-control/revisions/bibliographic?objectID=\(commit.madrigalID)")
        try await expect(page.locator("input[name='objectID']")).toHaveValue(commit.madrigalID)
        try await expect(page.locator("a[href$='/revisions/\(id)']")).toHaveCount(1)
        try await expect(page.locator("form[action$='/accept'], form[action$='/reject']")).toHaveCount(0)
      }
      let document = try TestAdmin.query(
        "SELECT proposed_content_json::json ->> 'teiXml' FROM bibliographic_madrigals WHERE id = '\(commit.madrigalID)'")
      #expect(document.contains("New line") && document.contains("Kept line"), "Accepted, the markup is the madrigal's: \(document)")
      let title = try TestAdmin.query(
        "SELECT metadata_json::json ->> 'title' FROM bibliographic_madrigals WHERE id = '\(commit.madrigalID)'")
      #expect(title == "Web tests title", "and its fields: \(title)")
      let status = try TestAdmin.query("SELECT status FROM revisions WHERE id = '\(id)'")
      #expect(status == "accepted", "Accepted whole: \(status)")
    } catch {
      remove()
      try await admin.remove()
      try await contributor.remove(after: error)
    }
    remove()
    try await admin.remove()
    try await contributor.remove()
  }

  @Test(arguments: [BrowserEngine.chrome])
  func autocompactionPairIsNestedRevisableAndMergedOnItsPalinode(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let user = try contributor.column("id")
    let parent = "bibliographic_arbitration"
    let slot = parent + "_autocompaction"
    let palinode = try ScratchPromptOverture(slot: parent, owner: admin)
    // One vignette holds the process's every prompt (user, 2026-10-17).
    let active = try TestAdmin.query("SELECT vignette_id FROM active_prompt_vignettes WHERE slot = '\(parent)'")
    func remove() {
      palinode.remove()
    }
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(palinode.path)/revise")
        // The autocompaction prompt is one text, like the continuation's:
        // one accordion, no system prompt (user, 2026-10-24).
        let auto = page.locator("#prompt-revision-autocompaction-\(slot)")
        try await expect(auto).toHaveAttribute("data-expanded", "false")
        try await expect(page.locator("textarea[name='prompt-system-\(slot)']")).toHaveCount(0)
        try await expect(page.locator("#prompt-revision-process-\(parent)")).toHaveAttribute("data-expanded", "true")
        try await auto.locator(".accordion-summary").first.click()
        try await expect(auto).toHaveAttribute("data-open-finished", "true")
        _ = try await page.evaluate(
          """
          (() => {
            const area = document.querySelector("textarea[name='prompt-task-\(slot)']")
            area.value += '\\nWeb tests summarizer task.'
            area.dispatchEvent(new Event('input', { bubbles: true }))
            return true
          })()
          """, as: Bool.self)
        try await page.locator(".revision-form button[type='submit']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the overture at its revision", where: Self.atLocution(palinode.path))
        let changed = page.locator(".thread-event-changed")
        // Each part by its path, its steps apart by the breadcrumb's chevron,
        // the list joined as English joins it (user, 2026-10-14).
        let paths = try await changed.evaluate(
          "e => [...e.querySelectorAll('.thread-path')].map(p => [...p.children].filter(c => !c.classList.contains('breadcrumb-separator-view')).map(c => c.textContent).join(' › ')).join(' | ')")
        #expect(
          paths.string == "Arbitration › Autocompaction Prompt",
          "\(paths)")
        let joined = try await changed.evaluate(
          "e => e.querySelector('.list-sentence-lead').textContent + '|' + [...e.childNodes].filter(n => n.nodeType === 3).map(n => n.textContent).join('|')")
        #expect(joined.string?.hasPrefix("Modified") == true, "\(joined)")
        // In a white box of its own, as a call's Attached line is (user,
        // 2026-10-17): said of the revision, not words of the thread.
        try await expect(page.locator(".list-sentence-view.thread-event-changed")).toHaveCount(1)
        try await expect(changed).toHaveCSS("border-top-style", "solid")
      }
      let id = try TestAdmin.query("SELECT upper(id::text) FROM revisions WHERE requested_by_user_id = '\(user)'")
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated("\(palinode.path)/revisions/\(id)")
        // Its page's Prompts: its process alone, its pairs nested; the
        // changed autocompaction pair open on its diffs, its process with
        // it, the rest closed (user, 2026-10-10).
        try await expect(page.locator(".prompt-change-heading")).toHaveText("Prompts")
        try await expect(page.locator("#prompt-change-process-\(parent)")).toHaveAttribute("data-expanded", "true")
        try await expect(page.locator("#prompt-change-\(parent)_autocompaction-task")).toHaveAttribute("data-expanded", "true")
        try await expect(page.locator("#prompt-change-\(parent)-system")).toHaveAttribute("data-expanded", "false")
        try await expect(page.locator("#prompt-change-process-bibliographic_explication")).toHaveCount(0)
        try await expect(page.locator(".prompt-change-view .diff-view")).toHaveCount(1)
        try await page.locator("button[form='revision-accept']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the overture at its revision", where: Self.atLocution(palinode.path))
        // Accepted, the palinode's body draws it against the prompts in force.
        let body = page.locator("#prompt-overture-body")
        try await expect(body.locator("#prompt-change-\(parent)_autocompaction-task")).toHaveCount(1)
        try await expect(body).toContainText("Web tests summarizer task.")
        try await page.openHydrated("\(palinode.path)/revise")
        try await expect(page.locator("textarea[name='prompt-task-\(slot)']")).toContainText("Web tests summarizer task.")
      }
      let still = try TestAdmin.query("SELECT vignette_id FROM active_prompt_vignettes WHERE slot = '\(parent)'")
      #expect(still == active, "Acceptance merges the working copy; activation waits for the Permit")
    } catch {
      remove()
      try await admin.remove()
      try await contributor.remove(after: error)
    }
    remove()
    try await admin.remove()
    try await contributor.remove()
  }

  /// Each process's Prompts list its nodes in the order they come into
  /// play (`PromptNode`, user, 2026-10-25): the system prompt, the task
  /// prompt template, then the one-text nodes—reminder, subagent,
  /// autocompaction, continuation, none with a system prompt—and last an
  /// Integration where the process has one (user, 2026-10-26). Read on each
  /// process's palinode's Revise page.
  @Test(arguments: [BrowserEngine.chrome])
  func eachProcessListsItsNodesInTheirOrder(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    var palinodes: [ScratchPromptOverture] = []
    do {
      for slot in ["bibliographic_arbitration", "bibliographic_explication"] {
        palinodes.append(try ScratchPromptOverture(slot: slot, owner: contributor))
      }
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        for palinode in palinodes {
          let slot = palinode.slot
          try await page.openHydrated("\(palinode.path)/revise")
          let order = try await page.evaluate(
            """
            (() => {
              const content = document.querySelector('#prompt-revision-process-\(slot) .prompt-revision-fields-process-content');
              if (!content) return 'missing';
              const named = [...content.querySelectorAll('.accordion-view')].filter(a => a.parentElement.closest('.accordion-view') === content.closest('.accordion-view'));
              return named.map(a => a.querySelector('.accordion-summary').textContent.trim()).join(' | ');
            })()
            """, as: String.self)
          let nodes = "System Prompt | Task Prompt | Reminder Prompt | Subagent Prompt | Autocompaction Prompt | Continuation Prompt"
          #expect(order == (slot == "bibliographic_explication" ? nodes + " | Integration" : nodes), "\(slot): \(order)")
          let continuation = "\(slot)_continuation"
          try await expect(page.locator("textarea[name='prompt-task-\(continuation)']")).toHaveCount(1)
          try await expect(page.locator("textarea[name='prompt-system-\(continuation)']")).toHaveCount(0)
          // Its own process alone.
          try await expect(page.locator(".prompt-revision-fields-process")).toHaveCount(1)
          try await page.expectNoErrors()
        }
      }
    } catch {
      palinodes.forEach { $0.remove() }
      try await contributor.remove(after: error)
    }
    palinodes.forEach { $0.remove() }
    try await contributor.remove()
  }

  /// A long text's diff box follows the caret (user, 2026-10-08): redrawn
  /// on every keystroke, it scrolls itself—never the page—so the row of the
  /// line being edited is in view. The Revise page has the record rule over
  /// its work, Verbose on it, as the object's page does. A fragment fetched
  /// into a page names its stylesheets in its `Link` header.
  @Test(arguments: [BrowserEngine.chrome])
  func passageDiffFollowsTheCaret(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let commit = try ScratchCommit(owner: contributor)
    let slot = "bibliographic_explication"
    let palinode = try ScratchPromptOverture(slot: slot, owner: contributor)
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(commit.madrigalPath)/revise")
        try await expect(page.locator(".apparatus-rule-view + .revise-bibliographic-object")).toHaveCount(1)
        try await expect(page.locator(".apparatus-rule-view .verbose-toggle-button-view, .apparatus-rule-view button").first)
          .toBeVisible()

        // A prompt's diff, on its process's palinode's Revise page (user,
        // 2026-10-20).
        try await page.openHydrated("\(palinode.path)/revise")
        let prompts = page.locator(".prompt-revision-fields-view .prompt-revision-fields-process[data-process='\(slot)']")
        try await expect(prompts.locator("#prompt-revision-process-\(slot)")).toHaveAttribute("data-expanded", "true")
        try await prompts.locator("#prompt-revision-system-accordion-\(slot) .accordion-summary").first.click()
        try await expect(prompts.locator("#prompt-revision-system-accordion-\(slot)"))
          .toHaveAttribute("data-open-finished", "true")
        try await prompts.locator("#prompt-revision-system-accordion-\(slot) .prompt-text-markdown-toggle button").first.click()
        try await expect(page.locator("textarea[name='prompt-system-\(slot)']")).toBeVisible()
        let result = try await page.evaluate(
          """
          (() => {
            const area = document.querySelector("textarea[name='prompt-system-\(slot)']")
            const lines = Array.from({ length: 60 }, (_, i) => 'Web tests line ' + (i + 1)).join('\\n')
            area.value = area.value + '\\n' + lines
            area.focus({ preventScroll: true })
            area.setSelectionRange(area.value.length, area.value.length)
            const pageY = window.scrollY
            area.dispatchEvent(new Event('input', { bubbles: true }))
            const box = area.closest('[data-field-diff-view]').querySelector('[data-diff-annotation] .diff-box')
            const rows = box.querySelectorAll('.diff-row')
            const last = rows[rows.length - 1].getBoundingClientRect()
            const frame = box.getBoundingClientRect()
            return [box.scrollTop > 0, last.top >= frame.top && last.bottom <= frame.bottom + 1,
              window.scrollY === pageY].join(' ')
          })()
          """, as: String.self)
        #expect(result == "true true true", "scrolled, the caret's row in view, the page still: \(result)")

        // Scrolled back to its top and clicked into (to select or read),
        // the diff stays where the reader put it: the editor's losing focus
        // redraws nothing, scrolls nothing, and moves no focus (user,
        // 2026-10-11).
        let box = page.locator("[data-field-diff-view]:has(textarea[name='prompt-system-\(slot)']) [data-diff-annotation] .diff-box")
        _ = try await box.evaluate(
          "el => { el.scrollTop = 0; el.querySelector('.diff-row').scrollIntoView({ block: 'center' }); el.scrollTop = 0; return true }")
        let before = try await page.evaluate("JSON.stringify([window.scrollY])", as: String.self)
        try await box.locator(".diff-row").first.click()
        let after = try await page.evaluate(
          """
          (() => { const box = document.querySelector("[data-field-diff-view]:has(textarea[name='prompt-system-\(slot)']) [data-diff-annotation] .diff-box")
            return JSON.stringify({ top: box.scrollTop, y: window.scrollY, active: document.activeElement?.tagName ?? '' }) })()
          """, as: String.self)
        #expect(after.contains("\"top\":0"), "the diff stayed at its top: \(after)")
        #expect(after.contains("\"y\":\(before.dropFirst().dropLast())"), "the page did not move: \(before) → \(after)")
        #expect(!after.contains("TEXTAREA"), "focus stayed off the editor: \(after)")

        // A fragment—the record's prompts, fetched into an object's page—
        // names the sheets its render registered.
        let link = try await page.evaluate(
          """
          (async () => {
            const response = await fetch('\(commit.madrigalPath)', { headers: { Accept: 'text/html' } })
            const html = await response.text()
            const source = new DOMParser().parseFromString(html, 'text/html')
              .querySelector('.prompt-previews-view')?.dataset.sourceUrl
            if (!source) return 'no prompts section'
            const fragment = await fetch(source, { headers: { Accept: 'text/html' } })
            return fragment.headers.get('Link') ?? 'none'
          })()
          """, as: String.self)
        #expect(link.contains("rel=stylesheet"), "Link: \(link)")
      }
    } catch {
      palinode.remove()
      commit.remove()
      try await contributor.remove(after: error)
    }
    palinode.remove()
    commit.remove()
    try await contributor.remove()
  }

  /// A code editor's text replaced whole, as typed: selected, then the
  /// markup inserted over it; the hidden textarea follows.
  static func replaceCode(_ code: Locator, with markup: String, page: Page) async throws {
    _ = try await code.evaluate(
      "e => { e.focus(); const r = document.createRange(); r.selectNodeContents(e); getSelection().removeAllRanges(); getSelection().addRange(r); return true }")
    try await page.keyboard.insertText(markup)
  }

  /// A lexicographic madrigal's Revise page offers what a bibliographic
  /// one's does, in parallel (user, 2026-10-07): its record's identity and
  /// each sentiment's definition and usage, in its Sentiments tree (no
  /// label since gnorium-web 95fe7ab3f, 2026-10-20). A
  /// change is one revision of its fields, in the madrigal's thread, that
  /// an admin accepts there—written into the madrigal—and reverts.
  /// An epilogue's value in the record's language is revised the same
  /// way—its sentiment's row in the tree, its box in the record's language
  /// the one open (user, 2026-11-03)—the session's confidence cleared once
  /// a person changed it.
  @Test(arguments: [BrowserEngine.chrome])
  func lexicographicFieldsAreRevisedAsBibliographicOnesAre(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let user = try contributor.column("id")
    let word = try ScratchWord(owner: contributor, pending: true)
    // Translation is only of a record not in English: the epilogue's.
    let french = try ScratchWord(owner: contributor, language: "fra")
    let epilogue = UUID().uuidString
    func remove() {
      _ = try? TestAdmin.query(
        """
        BEGIN;
        DELETE FROM revisions WHERE requested_by_user_id = '\(user)';
        DELETE FROM lexicographic_epilogues WHERE id = '\(epilogue)';
        COMMIT;
        """)
      word.remove()
      french.remove()
    }
    func content() throws -> String {
      try TestAdmin.query(
        "SELECT proposed_content_json FROM lexicographic_madrigals WHERE id = '\(word.madrigalID)'")
    }
    do {
      _ = try TestAdmin.query(
        """
        INSERT INTO lexicographic_epilogues (id, lexico_record_id, lexico_record_vignette_id, sentiment_id, tei,
            target, status, submitted_by_user_id, summary, value_translation_json)
          VALUES ('\(epilogue)', '\(french.recordID)', '\(french.versionID)', '\(french.leaf)',
            '<sense><def>A leaf sense.</def></sense>', 'value', 'pending', (SELECT id FROM users WHERE username = 'gnorium'), 'Web tests.',
            '{"languageCode":"fra","tei":"<def xml:lang=\\"fr\\">Un sens feuille.</def>","confidence":"clear","reason":"Web tests."}');
        """)
      let madrigalPath = "/mission-control/madrigals/lexicographic/\(word.madrigalID)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(madrigalPath)/revise")
        // Every sentiment's value is its heading's one box (user,
        // 2026-11-02): no `<sense>` editor.
        try await expect(page.locator("textarea[name='sentiment-0-value']")).toHaveValue("A branch sense.")
        try await expect(page.locator(".sense-editor-view")).toHaveCount(0)
        try await expect(page.locator("textarea[name='sentiment-0-label'], textarea[name='sentiment-1-label']")).toHaveCount(0)
        // One field a usage axis, as Submit Sentiment draws them (user, 2026-10-09).
        for kind in ["grammar", "register", "domain", "region", "currency"] {
          try await expect(page.locator("input[name='sentiment-1-\(kind)']")).toBeAttached()
        }
        try await expect(page.locator("[data-item-list='sentiment-1-usage']")).toHaveCount(0)
        try await page.expectNoHorizontalOverflow()
        // Edited in its box; its diff is drawn as it is made, as a
        // bibliographic field's is.
        let box = page.locator("textarea[name='sentiment-1-value']")
        try await expect(box).toHaveValue("A leaf sense.")
        try await box.fill("A leaf sense, defined.")
        try await expect(page.locator("[data-diff-annotation][data-visible='true']").first).toBeAttached()
        // And one of its usage fields: a Register.
        let register = page.locator(".dropdown-view:has(input[name='sentiment-1-register'])")
        try await register.locator(".dropdown-trigger").click()
        try await register.locator(".dropdown-option[data-value='poetic']").click()
        try await page.keyboard.press("Escape")
        try await expect(page.locator("input[name='sentiment-1-register']")).toHaveValue("poetic")
        try await page.locator(".revision-form button[type='submit']").click()
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the madrigal at its locution", where: Self.atLocution(madrigalPath))
      }
      let id = try TestAdmin.query(
        "SELECT upper(id::text) FROM revisions WHERE requested_by_user_id = '\(user)' AND revisable_type = 'lexicographicMadrigal' AND content_json IS NOT NULL AND status = 'pending'"
      )
      #expect(!id.isEmpty, "A revision of the madrigal is filed")
      #expect(try content().contains("<def>A leaf sense.</def>"), "The madrigal stands until it is accepted")

      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        let revisionPath = "\(madrigalPath)/revisions/\(id)"
        try await page.openHydrated(revisionPath)
        // The changed sentiment's row by its number, its value's diff at its box.
        try await expect(page.locator(".record-node-number").filter(hasText: "1.1").first).toBeAttached()
        try await expect(page.locator("#sentiment-1-value")).toBeAttached()
        try await expect(page.locator(".diff-view").first).toBeAttached()
        try await expect(page.locator("form#revision-accept")).toHaveCount(1)
        try await expect(page.locator(".pedigree-view").getByText("Locution", exact: true)).toHaveCount(0)

        // Its thread, as a bibliographic madrigal's: what it changed,
        // linked, and its verdicts.
        try await page.openHydrated(madrigalPath)
        let event = page.locator("#revision-\(id)")
        // Its value and its one usage field (under Metadata, user 2026-11-19),
        // each step of it a link to its place on the page (user, 2026-10-16):
        // two items, five links.
        let changed = event.locator(".thread-event-changed")
        try await expect(changed).toHaveText("Modified Sentiment 1.1. Value and Sentiment 1.1. Metadata Register.")
        try await expect(changed.locator("a")).toHaveCount(5)
        // Each on the revision's own page, at its field there (user, 2026-10-09).
        for (field, labels) in [("value", ["Sentiment 1.1.", "Value"]), ("register", ["Sentiment 1.1.", "Metadata", "Register"])] {
          let links = changed.locator("a[href='\(revisionPath)?source=code#sentiment-1-\(field)']")
          try await expect(links).toHaveCount(labels.count)
          for (i, label) in labels.enumerated() {
            try await expect(links.nth(i)).toHaveText(label)
          }
        }
        try await Self.expectChangedLinksLand(page, revision: id, on: revisionPath)
        try await page.openHydrated(madrigalPath)
        try await expect(page.locator(".prompt-previews-slot"), timeout: .seconds(20))
          .toHaveAttribute("aria-busy", "false")
        try await page.expectNoErrors()
        try await event.locator("form[action$='/accept'] button").click()
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the madrigal at its locution", where: Self.atLocution(madrigalPath))
        #expect(try content().contains("<def>A leaf sense, defined.</def>"), "Accepted, its definition is written into the madrigal, as TEI")
        try await expect(page.locator("#revision-\(id)-verdict-1")).toContainText("as accepted")
        try await page.locator("#revision-\(id)-verdict-1 form[action$='/revert'] button").click()
        // Every verdict stays an act of the thread (user, 2026-10-10): the
        // acceptance, then its revert, which nothing can be done about.
        try await expect(page.locator("#revision-\(id)-verdict-2"), timeout: .seconds(15)).toContainText("as reverted")
        try await expect(page.locator("#revision-\(id)-verdict-1")).toContainText("as accepted")
        // One verb, the outcome colored; the act a later one acted on says so
        // under it, a link to that act (user, 2026-10-11).
        try await expect(page.locator("#revision-\(id)-verdict-1 .thread-event-outcome[data-tone='green']")).toHaveText("accepted")
        try await expect(page.locator("html"), timeout: .seconds(15)).toHaveAttribute("data-wasm-status", "started")
        try await page.locator("#revision-\(id)-verdict-1 .reactions-links-trigger").click()
        let note = page.locator(".tooltip-view[data-portal='true'][data-visible='true'] .tooltip-content a.reactions-links-note[href='#revision-\(id)-verdict-2']")
        try await expect(note).toHaveText("↓ Evaluated")
        try await expect(note).toHaveAttribute("data-tone", "gray")
        try await page.keyboard.press("Escape")
        // The revert undid the verdict: the revision is pending again, its
        // Accept and Reject on the suggestion, nothing on either act.
        try await expect(page.locator(
          "#revision-\(id)-verdict-1 form[action$='/revert'], #revision-\(id)-verdict-2 form[action$='/revert'], "
            + "#revision-\(id)-verdict-2 form[action$='/accept']")).toHaveCount(0)
        try await expect(page.locator("#revision-\(id) form[action$='/accept']")).toHaveCount(1)
        #expect(try TestAdmin.query("SELECT status || ' ' || (evaluated_at IS NULL)::text FROM revisions WHERE id = '\(id)'") == "pending true")
        #expect(!(try content().contains("A leaf sense, defined.")), "Reverted, it comes back out")
        #expect(try content().contains("<def>A leaf sense.</def>"), "The TEI's definition as it was")
      }

      // An epilogue's value in the record's language, the same way: its
      // sentiment's heading box, the record's own language first, the one
      // box open; no `<sense>` editor.
      let epiloguePath = "/mission-control/epilogues/lexicographic/\(epilogue)"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(epiloguePath)/revise")
        try await expect(page.locator(".sense-editor-view")).toHaveCount(0)
        let box = page.locator("textarea[name='sentiment-translation']")
        try await expect(box).toBeVisible()
        try await expect(box).toHaveValue("Un sens feuille.")
        try await expect(page.locator(".sentiment-value-native").first).toHaveAttribute("lang", "fr")
        // Its English value is not translation's: frozen, read as a
        // disabled field is (`NodeValueView` .read, user, 2026-11-03), posting
        // nothing.
        try await expect(page.locator(".sentiment-value-english #sentiment-value.node-value-box")).toHaveCount(1)
        try await expect(page.locator("textarea[name='sentiment-value']")).toHaveCount(0)
        try await box.fill("Un sens feuille, corrigé.")
        try await expect(page.locator("[data-diff-annotation][data-visible='true']").first).toBeAttached()
        // The XML switch shows the `<sense>` it makes, read-only.
        try await page.locator(".apparatus-rule-xml-toggle").click()
        let xml = page.locator(".sentiment-value-xml .code-code").first
        try await expect(xml).toBeVisible()
        try await expect(xml).toContainText("<def xml:lang=\"fr\">Un sens feuille, corrigé.</def>")
        try await page.locator(".apparatus-rule-xml-toggle").click()
        try await expect(box).toBeVisible()
        try await page.expectNoErrors()
        try await page.expectNoHorizontalOverflow()
        try await page.locator(".revision-form button[type='submit']").click()
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the epilogue at its locution", where: Self.atLocution(epiloguePath))
      }
      let epilogueRevision = try TestAdmin.query(
        "SELECT upper(id::text) FROM revisions WHERE requested_by_user_id = '\(user)' AND revisable_type = 'lexicographicEpilogue' AND content_json IS NOT NULL"
      )
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(epiloguePath)
        let event = page.locator("#revision-\(epilogueRevision)")
        try await expect(event.locator(".thread-event-changed"))
          .toHaveText("Modified Sentiment 1.1. Value.")
        let epilogueRevisionPath = "\(epiloguePath)/revisions/\(epilogueRevision)"
        try await expect(
          event.locator(".thread-event-changed a[href='\(epilogueRevisionPath)?source=code#sentiment-translation']")
        ).toHaveCount(2)
        try await Self.expectChangedLinksLand(page, revision: epilogueRevision, on: epilogueRevisionPath)
        try await page.openHydrated(epiloguePath)
        try await expect(page.locator(".prompt-previews-slot"), timeout: .seconds(20))
          .toHaveAttribute("aria-busy", "false")
        try await event.locator("form[action$='/accept'] button").click()
        try await expect(page, timeout: .seconds(15))
          .toHaveURL("the epilogue at its locution", where: Self.atLocution(epiloguePath))
        let stored = try TestAdmin.query(
          "SELECT value_translation_json FROM lexicographic_epilogues WHERE id = '\(epilogue)'")
        #expect(stored.contains("Un sens feuille, corrigé."), "stored: \(stored)")
        #expect(stored.contains("\"confidence\":\"\""), "A person's value has no confidence: \(stored)")
        // The epilogue's page reads it, its confidence "—".
        try await page.openHydrated(epiloguePath)
        try await expect(page.getByText("Un sens feuille, corrigé.").first).toBeAttached()
        // "See associated revisions" opens the unified Revisions list filtered
        // to this epilogue's Object ID.
        try await expect(
          page.locator("a[href='/mission-control/revisions/lexicographic?objectID=\(epilogue)']")
        ).toHaveCount(1)
        try await expect(
          page.locator("a[href^='/mission-control/epilogues/lexicographic/'][href$='/revisions']")
        ).toHaveCount(0)

        // The unified Revisions list filtered to this epilogue reads it,
        // keeping Object ID explicit in the filter bar.
        try await page.openHydrated("/mission-control/revisions/lexicographic?objectID=\(epilogue)")
        try await expect(page.locator("input[name='objectID']")).toHaveValue(epilogue)
        try await expect(page.locator("a[href$='/revisions/\(epilogueRevision)']").first).toBeAttached()
        try await expect(page.locator("form[action$='/accept'], form[action$='/reject']")).toHaveCount(0)
      }
    } catch {
      remove()
      try await admin.remove()
      try await contributor.remove(after: error)
    }
    remove()
    try await admin.remove()
    try await contributor.remove()
  }

  /// An accepted revision a later accepted one built on cannot be reverted
  /// alone: its Revert stays enabled, and pressing it shows the one
  /// refusal sentence in a warning above it, as a form shows an action it
  /// refuses—in place on the client, and by the server's answer (the page
  /// at the warning) without it (user, 2026-10-11). The later one's Revert
  /// is given.
  @Test(arguments: [BrowserEngine.chrome])
  func aRevertALaterChangeBuiltOnSaysWhyWhenPressed(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let slot = "bibliographic_explication"
    let palinode = try ScratchPromptOverture(slot: slot, owner: admin)
    let palinodePath = palinode.path
    let user = try admin.column("id")
    let a = UUID().uuidString
    let b = UUID().uuidString
    let refused = "A later accepted revision changed the same lines, so revert that one first."
    func remove() {
      palinode.remove()
    }
    do {
      let system = try ScratchPromptOverture.inForce(slot, "system_prompt")
      let task = try ScratchPromptOverture.inForce(slot, "task_prompt")
      let afterA = system + "\nWeb tests A."
      let afterB = system + "\nWeb tests A, then B."
      for (id, previous, proposed, offset) in [(a, system, afterA, 2), (b, afterA, afterB, 1)] {
        try palinode.insertRevision(
          id: id, user: user, previousSystem: previous, proposedSystem: proposed, task: task, minutes: offset)
      }
      let revert = "#revision-\(a)-verdict-1 form[action$='/revert']"
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(palinodePath)
        for id in [a, b] {
          try await page.locator("#revision-\(id) form[action$='/accept'] button").click()
          // Accepted, the server answers with the page at the revision
          // (`#revision-<id>`): waited for, then its verdict read there.
          try await expect(page).toHaveURL("at #revision-\(id)") {
            $0.fragment == "revision-\(id)"
          }
          try await page.waitForLoadState()
          try await expect(page.locator("html"), timeout: .seconds(20)).toHaveAttribute("data-wasm-status", "started")
          try await expect(page.locator("#revision-\(id)-verdict-1")).toContainText("as accepted")
        }
        // Enabled, its gate's alert hidden until pressed; pressed, shown,
        // the form not sent (`ActionGateView`).
        let button = page.locator("\(revert) button")
        let alert = page.locator("#revision-\(a)-verdict-1 .action-gate-alert")
        try await expect(button).toBeEnabled()
        try await expect(alert).toBeHidden()
        try await button.click()
        try await expect(alert).toBeVisible()
        try await expect(alert).toContainText(refused)
        let status = try TestAdmin.query("SELECT status FROM revisions WHERE id = '\(a)'")
        #expect(status.trimmingCharacters(in: .whitespacesAndNewlines) == "accepted")
        // Its own page: the header's Revert enabled, the same warning when
        // pressed.
        try await page.openHydrated("\(palinodePath)/revisions/\(a)")
        try await expect(page.locator("button[form='revision-revert']")).toBeEnabled()
        try await page.locator("button[form='revision-revert']").click()
        try await expect(page.locator(".action-gate-alert").filter(hasText: refused)).toBeVisible()
        try await page.expectNoErrors()
      }
      // Without the client (the form sent as a browser sends it, no
      // script in the way): the server answers with the page at the warning.
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        try await page.openHydrated(palinodePath)
        _ = try await page.evaluate("(() => { HTMLFormElement.prototype.submit.call(document.querySelector(\"\(revert)\")); return 1 })()", as: Int.self)
        let alert = page.locator("#revision-\(a)-verdict-1 .action-gate-alert")
        try await expect(alert, timeout: .seconds(15)).toBeVisible()
        try await expect(alert).toContainText(refused)
        let at = try await page.url()
        #expect(at.hasSuffix("#refused-\(a)-revert"), "At the warning: \(at)")
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }

  /// A prompt revision that clashes with a change accepted on its palinode
  /// since it was suggested shows the clash before acceptance—its Old diff
  /// and New diff—and its Accept, pressed, says why (user, 2026-10-11,
  /// 2026-10-20). Nothing is forwarded to another object. The list compares
  /// one revision with the palinode as opened, or two with each other. A
  /// part's anchor on the Revise page opens the accordions on its way.
  @Test(arguments: [BrowserEngine.chrome])
  func aClashShowsBeforeAcceptanceAndRevisionsCompare(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let admin = try await TestAdmin.create(baseURL: gnorium.baseURL)
    let slot = "bibliographic_explication"
    let palinode = try ScratchPromptOverture(slot: slot, owner: admin)
    let path = palinode.path
    let user = try admin.column("id")
    let a = UUID().uuidString
    let b = UUID().uuidString
    let c = UUID().uuidString
    let refused =
      "This change clashes with one accepted or put in force since it was suggested: see its Old diff and New diff, and suggest it again."
    func remove() { palinode.remove() }
    do {
      let system = try ScratchPromptOverture.inForce(slot, "system_prompt")
      let task = try ScratchPromptOverture.inForce(slot, "task_prompt")
      // A, accepted, adds a line to the system prompt; C, pending and
      // suggested before A was accepted, adds another at the same place:
      // they clash. B adds a line elsewhere, after A.
      try palinode.insertRevision(
        id: a, user: user, previousSystem: system, proposedSystem: system + "\nWeb tests A.", task: task,
        status: "accepted", minutes: 2)
      try palinode.insertRevision(
        id: b, user: user, previousSystem: system + "\nWeb tests A.", proposedSystem: "Web tests B.\n" + system + "\nWeb tests A.",
        task: task, minutes: 1)
      try palinode.insertRevision(
        id: c, user: user, previousSystem: system, proposedSystem: system + "\nWeb tests C.", task: task, minutes: 3)
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [admin.cookie]) { page in
        // Its thread: suggested, never forwarded.
        try await page.openHydrated(path)
        try await expect(page.locator("#revision-\(c)")).toContainText("suggested revision")
        try await expect(page.getByText("forwarded")).toHaveCount(0)
        // Its page: the clash, and Accept refused.
        try await page.openHydrated("\(path)/revisions/\(c)")
        try await expect(page.locator(".revision-filing-view")).toHaveCount(0)
        let clash = page.locator(".prompt-clash-view")
        try await expect(clash.locator(".prompt-clash-label").filter(hasText: "Old diff")).toHaveCount(1)
        try await expect(clash.locator(".prompt-clash-label").filter(hasText: "New diff")).toHaveCount(1)
        try await expect(clash.locator(".thread-path")).toContainText("Explication")
        try await expect(clash).toContainText("Web tests C.")
        try await expect(clash).toContainText("Web tests A.")
        try await page.locator("button[form='revision-accept']").click()
        try await expect(page.locator(".action-gate-alert").filter(hasText: refused)).toBeVisible()
        let status = try TestAdmin.query("SELECT status FROM revisions WHERE id = '\(c)'")
        #expect(status.trimmingCharacters(in: .whitespacesAndNewlines) == "pending")

        try await page.openHydrated("/mission-control/revisions/bibliographic?objectID=\(palinode.id)")
        try await expect(page.locator("input[name='objectID']")).toHaveValue(palinode.id)
        // One ticked: compared with the palinode as opened.
        let compare = page.locator(".revisions-compare button")
        try await expect(compare).toBeDisabled()
        try await page.locator("input[name='row-selection'][value='\(a)']").check()
        try await expect(compare).toBeEnabled()
        try await compare.click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the compare page", where: { $0.absoluteString.contains("/revisions/compare?to=\(a)") })
        try await expect(page.locator("h1, .page-heading").first).toContainText("Compare Bibliographic Overture Revisions")
        try await expect(page.locator(".revision-compare-header-view")).toContainText("As fashioned")
        try await expect(page.locator(".tooltip-content a[href$='/revisions/\(a)']")).toHaveCount(1)
        try await expect(page.locator(".pedigree-view")).toContainText("Overture ID")
        try await expect(page.locator(".pedigree-view")).toContainText(palinode.id)
        try await expect(page.locator(".pedigree-view")).not.toContainText("As fashioned")
        try await expect(page.locator("button[form='revision-revert'], button[form='revision-accept']")).toHaveCount(0)
        // Two ticked: compared with each other, the older first.
        try await page.openHydrated("/mission-control/revisions/bibliographic?objectID=\(palinode.id)")
        try await page.locator("input[name='row-selection'][value='\(a)']").check()
        try await page.locator("input[name='row-selection'][value='\(b)']").check()
        try await page.locator(".revisions-compare button").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the compare page", where: { $0.absoluteString.contains("/revisions/compare?from=") })
        try await expect(page.locator(".revision-compare-header-view .revision-compare-header-identifier")).toHaveCount(2)
        try await expect(page.locator(".tooltip-content a[href$='/revisions/\(a)']")).toHaveCount(1)
        try await expect(page.locator(".tooltip-content a[href$='/revisions/\(b)']")).toHaveCount(1)
        try await expect(page.locator(".pedigree-view")).toContainText("Overture ID")
        try await expect(page.locator(".pedigree-view")).toContainText(palinode.id)
        try await expect(page.locator(".pedigree-view")).not.toContainText(a)
        try await expect(page.locator(".pedigree-view")).not.toContainText(b)
        let compared = page.locator(".prompt-change-view .prompt-text-comparison:has(.prompt-text-diff)")
        try await expect(compared).toHaveCount(1)
        try await expect(compared.nth(0)).toContainText("Web tests")
        // A part's anchor, arrived at from elsewhere: the accordions on the
        // way open and it is scrolled to; and on a change of fragment.
        let target = "prompt-revision-system-accordion-\(slot)"
        try await page.openHydrated("\(path)/revise#\(target)")
        try await expect(page.locator("#\(target)"), timeout: .seconds(10)).toHaveAttribute("data-expanded", "true")
        try await expect(page.locator("#prompt-revision-process-\(slot)")).toHaveAttribute("data-expanded", "true")
        let shown = try await page.evaluate(
          "(() => { const r = document.getElementById('\(target)').getBoundingClientRect(); return r.top < innerHeight && r.bottom > 0; })()",
          as: Bool.self)
        #expect(shown, "Scrolled to the part")
        let taskPart = "prompt-revision-task-accordion-\(slot)"
        _ = try await page.evaluate("(() => { location.hash = '\(taskPart)'; return 1 })()", as: Int.self)
        try await expect(page.locator("#\(taskPart)"), timeout: .seconds(10)).toHaveAttribute("data-expanded", "true")
        try await page.expectNoErrors()
      }
    } catch {
      remove()
      try await admin.remove(after: error)
    }
    remove()
    try await admin.remove()
  }

  /// Every step of every item of a revision's "Modified" line (on the page
  /// open now) links to its revision's own page in source mode, where an
  /// element holds its anchor—an image's node its row; an image's
  /// turns the reader there instead, and XML opens the reader with XML on
  /// (user, 2026-10-09, 2026-10-16).
  static func expectChangedLinksLand(_ page: Page, revision id: String, on revisionPath: String) async throws {
    let hrefs = try await page.evaluate(
      "JSON.stringify([...document.querySelectorAll('#revision-\(id) .thread-event-changed a')].map(a => a.getAttribute('href')))"
    ).string ?? "[]"
    let links = try JSONDecoder().decode([String].self, from: Data(hrefs.utf8))
    #expect(!links.isEmpty, "a Modified line")
    for link in links {
      let parts = link.split(separator: "#", maxSplits: 1).map(String.init)
      #expect(
        parts.count == 2 && parts[0] == "\(revisionPath)?source=code",
        "\(link) is on \(revisionPath) in source mode")
      guard parts.count == 2, !parts[1].hasPrefix("image-") else { continue }
      // A canvas path's XML step: the reader, its XML on (user, 2026-10-16).
      if parts[1] == "reader" {
        // Loaded afresh, as following the link from the madrigal does: the
        // last step left this same page open without the hash, where going
        // to it with one only scrolls and nothing hydrates again.
        try await page.openHydrated(link)
        _ = try await page.reload()
        try await expect(page.locator("html"), timeout: .seconds(20))
          .toHaveAttribute("data-wasm-status", "started")
        try await expect(page.locator(".artifact-view .artifact-xml-toggle[data-pressed='true']").first).toBeAttached()
        continue
      }
      try await page.openHydrated(parts[0])
      try await expect(page.locator("[id='\(parts[1])']")).toBeAttached()
    }
  }

  /// One Suggest on a palinode changes several prompts of its process at
  /// once (user, 2026-10-14, 2026-10-20): Arbitration's system prompt, its
  /// task template and its continuation in one revision. Refused first—an
  /// autocompaction prompt that names a variable—the page comes back
  /// (422) with every value as it was typed, byte for byte, why right above
  /// Suggest, and the field marked; corrected, the one revision holds each.
  @Test(arguments: [BrowserEngine.chrome])
  func oneSuggestChangesSeveralPromptsAndARefusalKeepsEveryValue(engine: BrowserEngine) async throws {
    if let reason = TestAdmin.unavailableReason() { try Test.cancel(Comment(rawValue: reason)) }
    guard gnorium.engines.contains(engine) else { return }
    let contributor = try await TestAdmin.create(baseURL: gnorium.baseURL, admin: false)
    let user = try contributor.column("id")
    let arbitration = "bibliographic_arbitration"
    let auto = arbitration + "_autocompaction"
    let continuation = arbitration + "_continuation"
    let palinode = try ScratchPromptOverture(slot: arbitration, owner: contributor)
    func remove() { palinode.remove() }
    do {
      try await withPage(engine, gnorium, viewport: .desktop, cookies: [contributor.cookie]) { page in
        try await page.openHydrated("\(palinode.path)/revise")
        // Each edit as a person makes it: the value set, its input sent.
        // The values carry what a round trip could lose: CRLF, a leading
        // line break, markup, quotes, and a 90 KB prompt.
        let edited = try await page.evaluate(
          """
          (() => {
            const set = (selector, value) => {
              const area = document.querySelector(selector)
              area.value = value
              area.dispatchEvent(new Event('input', { bubbles: true }))
              return area.value
            }
            const long = 'A line of a long prompt, with <tags> & "quotes".\\n'.repeat(1900)
            const system = document.querySelector("textarea[name='prompt-system-\(arbitration)']").value
            const task = document.querySelector("textarea[name='prompt-task-\(arbitration)']").value
            return JSON.stringify({
              system: set("textarea[name='prompt-system-\(arbitration)']", '\\n' + system + '\\n' + long),
              task: set("textarea[name='prompt-task-\(arbitration)']", task + '\\r\\nCite the image, "always".'),
              continuation: set("textarea[name='prompt-task-\(continuation)']", 'Carry on, <never> & "again".'),
              auto: set("textarea[name='prompt-task-\(auto)']", 'Summarize the turns {transcript}.'),
            })
          })()
          """, as: String.self)
        #expect(edited.utf8.count > 90_000)
        try await page.locator(".revision-form button[type='submit']").click()

        // The page again, at its own address, saying why above Suggest.
        let form = page.locator(".revision-form-view")
        let alert = form.locator(".alert-view").filter(hasText: "Unknown variable {transcript}, an autocompaction prompt is sent as written.")
        try await expect(alert, timeout: .seconds(15)).toBeVisible()
        try await expect(page).toHaveURL("the Revise page, not a redirect") { $0.path.hasSuffix("/revise") && $0.query == nil }
        // The field it is of, marked where it stands.
        try await expect(page.locator("#prompt-revision-autocompaction-\(auto) .field-validation-message-view"))
          .toContainText("{transcript}")
        // Every value as it was typed.
        let restored = try await page.evaluate(
          """
          (() => new Promise(done => setTimeout(() => done(JSON.stringify({
            system: document.querySelector("textarea[name='prompt-system-\(arbitration)']").value,
            task: document.querySelector("textarea[name='prompt-task-\(arbitration)']").value,
            continuation: document.querySelector("textarea[name='prompt-task-\(continuation)']").value,
            auto: document.querySelector("textarea[name='prompt-task-\(auto)']").value,
          })), 500)))()
          """, as: String.self)
        #expect(restored == edited, "Every value kept byte for byte")
        let nothing = try TestAdmin.query("SELECT count(*) FROM revisions WHERE requested_by_user_id = '\(user)'")
        #expect(nothing.trimmingCharacters(in: .whitespacesAndNewlines) == "0", "Nothing refused is filed")

        // Corrected, the autocompaction left as it was: one revision.
        _ = try await page.evaluate(
          """
          (() => {
            const area = document.querySelector("textarea[name='prompt-task-\(auto)']")
            area.value = area.defaultValue
            area.dispatchEvent(new Event('input', { bubbles: true }))
            return true
          })()
          """, as: Bool.self)
        try await page.locator(".revision-form button[type='submit']").click()
        try await expect(page, timeout: .seconds(15)).toHaveURL("the overture at its locution", where: Self.atLocution(palinode.path))
        let stored = try TestAdmin.query(
          """
          SELECT count(*) || ' ' || string_agg(c ->> 'prompt', ',' ORDER BY c ->> 'prompt')
          FROM revisions, json_array_elements(prompt_changes_json::json) AS c
          WHERE requested_by_user_id = '\(user)'
          """)
        #expect(stored == "2 continuation,main", "One revision, both prompts: \(stored)")
        let rows = try TestAdmin.query("SELECT count(*) FROM revisions WHERE requested_by_user_id = '\(user)'")
        #expect(rows.trimmingCharacters(in: .whitespacesAndNewlines) == "1")
        // Its "Modified" line names each part.
        let changed = page.locator(".thread-event-changed").last
        try await expect(changed).toContainText("Continuation Prompt")
        try await expect(changed).toContainText("Task Prompt")
      }
    } catch {
      remove()
      try await contributor.remove(after: error)
    }
    remove()
    try await contributor.remove()
  }
}
