import Foundation
import Testing
import WebTests
import WebTestsTesting

/// Real WASM hydration with a local reaction response; no accounts or live data.
@Suite("Reaction stability")
struct ReactionStabilityTests {
  @Test
  func pickingAnEmojiUpdatesInPlaceAndKeepsTheControlRowStill() async throws {
    let workspace = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = workspace.appendingPathComponent("gnorium-web/Public")
    guard FileManager.default.fileExists(atPath: assets.appendingPathComponent("client.wasm").path)
    else { try Test.cancel("Build the local client with make client first") }
    let html = """
      <!doctype html><html><head><meta charset="utf-8"><link rel="icon" href="data:,"><link rel="stylesheet" href="/reaction-picker.css"><style>
      :root{--spacing-4:4px;--spacing-8:8px;--spacing-12:12px;--border-width-base:1px;--border-color-subtle:rgb(185,185,185);--border-radius-base:12px;--background-color-base:white;--color-base:black;--page-gutter:16px;--z-index-popover:100;--font-family-emoji:serif;--transition-duration-medium:250ms;--transition-timing-function-user:ease-out;--transition-property-fade:opacity}
      body { margin: 0; } .reactions-view { display:flex; flex-direction:column; gap:8px; }
      .reactions-chips { display:flex; flex-wrap:wrap; align-items:center; gap:8px; } .reactions-chips:empty { display:none; }
      .reaction-picker-view { display:contents; } .reactions-row { display:flex; flex-wrap:wrap; align-items:center; gap:8px; width:100%; }
      .reactions-lead { display:inline-flex; flex-wrap:wrap; align-items:center; gap:8px; }
      .reactions-controls { display:inline-flex; flex-wrap:nowrap; align-items:center; column-gap:8px; }
      .reactions-raw-info { display:inline-flex; align-items:center; gap:8px; }
      .reactions-actions { position:relative; display:inline-flex; align-items:center; }
      .reactions-actions-menu { position:fixed; inset:auto; margin:0; padding:12px; background:white; border:1px solid rgb(185,185,185); border-radius:12px; }
      .reactions-actions-menu[data-open='false'], .reactions-actions-menu[hidden] { display:none; }
      button { height:40px; } .reactions-chips button { height:40px; }
      </style></head><body><div style="height:900px">Locution above</div>
      <div class="reactions-view" data-reaction-id="fixture">
      <div class="reactions-chips"></div>
      <div class="reactions-row"><div class="reactions-lead"><div class="reaction-picker-view">
      <button class="reaction-picker-trigger" aria-controls="react-fixture-choices" aria-label="Add reaction">Add reaction</button>
      </div><div class="reactions-controls"><div class="reactions-raw-info"><button class="locution-markdown-toggle">Raw</button><div class="reactions-actions"><button type="button" class="reactions-actions-trigger" aria-label="More actions" aria-expanded="false" aria-haspopup="true" aria-controls="actions-fixture-menu">⋯</button><div id="actions-fixture-menu" class="reactions-actions-menu" data-open="false" hidden><div class="locution-actions"><a href="#reply">Respond</a></div></div></div><span class="reactions-when" tabindex="0">ⓘ</span></div></div></div></div>
      <div class="reaction-picker-view"><div class="reaction-picker-choices" id="react-fixture-choices" hidden>
      <div class="reaction-picker-choices-content"><form action="/react/thumb" method="post"><button type="submit" aria-pressed="false">👍</button></form></div>
      </div></div></div>
      <div style="height:1000px">Locution below</div><script src="/loader.js"></script></body></html>
      """
    let fragment = """
      <div class="reactions-view"><div class="reactions-chips"><span class="reactions-reaction" data-reacted="true" data-count="1">
      <button type="button" class="reactions-count-button"><span class="reactions-emoji">👍</span><span class="reactions-count">1</span></button>
      </span></div><div class="reactions-row"></div>
      <div class="reaction-picker-view"><div class="reaction-picker-choices"><div class="reaction-picker-choices-content">
      <form action="/react/thumb" method="post"><button type="submit" aria-pressed="true">👍</button></form>
      </div></div></div></div>
      """
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/reaction-picker.css": .init(contentType: "text/css", body: try Data(contentsOf: assets.appendingPathComponent("style-sheets/reaction-picker-view.css"))),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/react/thumb": .init(contentType: "text/html", body: Data(fragment.utf8)),
    ])
    defer { server.stop() }
    let configuration = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, configuration, viewport: .desktop) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      let motion = try await page.evaluate(#"""
        (async()=>{
          const trigger=document.querySelector('.reaction-picker-trigger'), panel=document.querySelector('.reaction-picker-choices'), content=panel.firstElementChild;
          const sample=()=>({height:panel.getBoundingClientRect().height,border:(s=>s.borderTopWidth+' '+s.borderBottomWidth)(getComputedStyle(panel)),opacity:Number(getComputedStyle(content).opacity)});
          const seekHalf=async()=>{
            const anims=panel.getAnimations({subtree:true});
            for(const a of anims){a.pause();const d=Number(a.effect?.getTiming().duration)||250;a.currentTime=d*0.5;}
            await new Promise(r=>requestAnimationFrame(r));
            const s=sample();
            for(const a of anims){a.play();}
            await Promise.all(anims.map(a=>a.finished.catch(()=>null)));
            await new Promise(r=>requestAnimationFrame(r));
            return s;
          };
          const finishAll=async()=>{
            const anims=panel.getAnimations({subtree:true});
            for(const a of anims){a.finish();}
            await new Promise(r=>requestAnimationFrame(r));
          };
          trigger.click();const opening=await seekHalf();const full=sample();
          trigger.click();const closing=await seekHalf();const hidden=panel.hidden;
          trigger.click();
          const midAnims=panel.getAnimations({subtree:true});
          for(const a of midAnims){a.pause();a.currentTime=60;a.play();}
          trigger.click();
          const revAnims=panel.getAnimations({subtree:true});
          for(const a of revAnims){a.pause();a.currentTime=50;a.play();}
          trigger.click();
          await Promise.all(panel.getAnimations({subtree:true}).map(a=>a.finished.catch(()=>null)));
          await new Promise(r=>requestAnimationFrame(r));
          const reopened=!panel.hidden && panel.classList.contains('reaction-picker-settled') && panel.getBoundingClientRect().height===full.height;
          trigger.click();await finishAll();
          return {opening,full,closing,hidden,reopened};
        })()
        """#, as: Motion.self)
      #expect(motion.opening.height > 0 && motion.opening.height < motion.full.height)
      #expect(motion.closing.height > 0 && motion.closing.height < motion.full.height)
      // The frame is the panel's own border, whole at every height.
      #expect(motion.opening.border == "1px 1px" && motion.closing.border == "1px 1px")
      #expect(motion.opening.opacity > 0 && motion.opening.opacity < 1)
      #expect(motion.closing.opacity > 0 && motion.closing.opacity < 1)
      #expect(motion.hidden && motion.reopened)
      try await page.getByRole(.button, name: "Add reaction").click()
      try await expect(page.locator(".reaction-picker-choices")).toBeVisible()
      let before = try await page.evaluate("""
        (async () => {
          for(let i=0;i<30;i++) await new Promise(r=>requestAnimationFrame(r));
          return document.querySelector('.reactions-row').getBoundingClientRect().top;
        })()
        """, as: Double.self)
      try await page.locator(".reaction-picker-choices button").click()
      try await expect(page.locator(".reactions-chips .reactions-reaction")).toHaveCount(1)
      try await expect(page.locator(".reactions-chips .reactions-emoji")).toHaveText("👍")
      try await expect(page.locator(".reactions-chips .reactions-count")).toHaveText("1")
      // Picker stays open after clicking an emoji, updating selection in place.
      try await expect(page.locator(".reaction-picker-choices")).toBeVisible()
      try await expect(page.locator(".reaction-picker-choices button")).toHaveAttribute("aria-pressed", "true")
      try await expect(page).toHaveURL(server.baseURL + "/")
      let after = try await page.evaluate("document.querySelector('.reactions-row').getBoundingClientRect().top", as: Double.self)
      #expect(abs(before - after) <= 1, "the reactions row does not jump when reacting")
      // Pills live in their dedicated row above `.reactions-row`; `.reactions-row`
      // holds `.reactions-lead` (picker trigger + `.reactions-controls`), and
      // `.reactions-controls` wraps `.reactions-raw-info` (`Raw`, `[⋯]` `.reactions-actions`, `ⓘ`).
      let viewOrder = try await page.evaluate(
        "[...document.querySelector('.reactions-view').children].slice(0, 2).map(e => e.className).join(' | ')", as: String.self)
      #expect(viewOrder == "reactions-chips | reactions-row", Comment(rawValue: viewOrder))
      let rowOrder = try await page.evaluate(
        "[...document.querySelector('.reactions-row').children].map(e => e.className).join(' | ')", as: String.self)
      #expect(rowOrder == "reactions-lead", Comment(rawValue: rowOrder))
      let leadOrder = try await page.evaluate(
        "[...document.querySelector('.reactions-lead').children].map(e => e.className).join(' | ')", as: String.self)
      #expect(leadOrder == "reaction-picker-view | reactions-controls", Comment(rawValue: leadOrder))
      let controlsOrder = try await page.evaluate(
        "[...document.querySelector('.reactions-controls').children].map(e => e.className).join(' | ')", as: String.self)
      #expect(controlsOrder == "reactions-raw-info", Comment(rawValue: controlsOrder))
      let rawInfoOrder = try await page.evaluate(
        "[...document.querySelector('.reactions-raw-info').children].map(e => e.className).join(' | ')", as: String.self)
      #expect(rawInfoOrder == "locution-markdown-toggle | reactions-actions | reactions-when", Comment(rawValue: rawInfoOrder))
      // Escape closes the open picker; clicking outside and re-clicking trigger also close it.
      try await page.keyboard.press("Escape")
      try await expect(page.locator(".reaction-picker-choices")).toBeHidden()
      try await page.getByRole(.button, name: "Add reaction").click()
      try await expect(page.locator(".reaction-picker-choices")).toBeVisible()
      try await page.getByText("Locution below").click()
      try await expect(page.locator(".reaction-picker-choices")).toBeHidden()
      try await page.getByRole(.button, name: "Add reaction").click()
      try await expect(page.locator(".reaction-picker-choices")).toBeVisible()
      try await page.getByRole(.button, name: "Add reaction").click()
      try await expect(page.locator(".reaction-picker-choices")).toBeHidden()
      // `[⋯]` action menu inside `.reactions-raw-info` opens and closes via Escape with focus restored.
      let moreTrigger = page.locator(".reactions-actions-trigger")
      let moreMenu = page.locator(".reactions-actions-menu")
      try await expect(moreTrigger).toHaveAttribute("aria-controls", "actions-fixture-menu")
      try await moreTrigger.click()
      try await expect(moreMenu).toBeVisible()
      try await expect(page.getByRole(.link, name: "Respond")).toHaveCount(1)
      try await page.keyboard.press("Escape")
      try await expect(moreMenu).toBeHidden()
      try await expect(moreTrigger).toBeFocused()
      try await expect(page.getByRole(.button, name: "Raw")).toHaveCount(1)
      try await page.expectNoErrors()
    }
  }
  struct Motion: Decodable {
    struct Sample: Decodable { let height: Double; let border: String; let opacity: Double }
    let opening: Sample; let full: Sample; let closing: Sample; let hidden: Bool; let reopened: Bool
  }
}
