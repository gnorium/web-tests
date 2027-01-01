import Foundation
import Testing
import WebTests
import WebTestsTesting

@Suite("Artifact overlay", .serialized)
struct ArtifactOverlayTests {
  @Test(arguments: [1440, 440])
  func animatedOverlayFitsTEIAndMovesScan(width: Int) async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try ["layout-view.css", "tei-view.css", "artifact-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let html = "<html><head><style>" + css + #"""
      body{margin:0}.artifact-view{width:100%;height:440px}.artifact-viewer-container{height:400px;flex:none}.frame-view,.frame-viewport{width:100%;height:100%;position:relative;overflow:hidden}.frame-tile-surface{position:absolute;inset:0;width:100%;height:100%}.tei-line{font-family:serif!important}</style><link rel="icon" href="data:,"></head><body><div class="artifact-view" data-canvas-shown="true" data-manifest-url="/manifest"><div class="artifact-viewer-container"><div class="artifact-markup-viewport"><div class="artifact-markup"><div class="tei-view"><div class="tei-page" data-service-id="/scan"><div class="tei-page-text" data-layer="rendering"><span class="tei-line">Overlay text</span></div></div></div></div></div><div class="artifact-object"><div class="frame-view" data-service-id="/scan"><div class="frame-viewport"><div class="frame-spinner"></div></div></div></div></div><footer><div class="artifact-overlay-toggle"><button>Overlay</button></div><div class="artifact-detach-toggle"><button class="button-view"><span class="button-icon">Detach</span></button></div></footer></div><script src="/loader.js"></script></body></html>
      """#
    let server = try await FixtureServer(files: [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/scan","w":1200,"h":2000,"imgs":["/scan.svg"]}]}"#.utf8)),
      "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="2000"/>"#.utf8)),
    ])
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await expect(page.locator(".tei-page")).toHaveAttribute("data-active", "true")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate(#"""
        (async()=>{
            let r=document.querySelector('.artifact-view'),f=r.querySelector('.artifact-markup-viewport'),o=r.querySelector('.artifact-object'),l=r.querySelector('[data-layer=rendering]'),v=r.querySelector('.frame-viewport'),d=r.querySelector('.artifact-detach-toggle');
            const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms));const size=()=>[f.getBoundingClientRect().width,f.getBoundingClientRect().height,o.getBoundingClientRect().width,o.getBoundingClientRect().height];const toggle=on=>r.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
            let before=size();
            const pane=r.querySelector('.artifact-markup');let pb=pane.getBoundingClientRect();
            for(let i=0;i<8;i++){pane.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:pb.x+pb.width/2,clientY:pb.y+pb.height/2,bubbles:true,cancelable:true}));await wait(30)}
            const zoomStart=Number(l.dataset.zoom);toggle(true);await wait(120);let mid=size();const opacityOnMid=Number(getComputedStyle(o).opacity),textOnMid=getComputedStyle(l).opacity;const zoomMid=Number(l.dataset.zoom);await wait(500);let after=size();
            const fitted=Number(l.dataset.zoom);const fittedBox=l.getBoundingClientRect(),paneBox=pane.getBoundingClientRect();
            const whole=fittedBox.width<=paneBox.width+1&&fittedBox.height<=paneBox.height+1&&pane.scrollLeft===0&&pane.scrollTop===0&&getComputedStyle(pane).overflow==='hidden';
            const zoomAnimated=zoomStart>zoomMid&&zoomMid>fitted;
            const values=()=>r.querySelector('.frame-tile-compositor').getAttribute('transform');
            // Held still: no wheel, drag, touch, pinch or key moves the scan or the text.
            let fixed=()=>{let b=l.getBoundingClientRect();return JSON.stringify([Number(l.dataset.zoom),b.x,b.y,b.width,b.height,values()])};const still=fixed();
            const vb=v.getBoundingClientRect(),cx=vb.x+vb.width/2,cy=vb.y+vb.height/2;
            for(let i=0;i<3;i++){v.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:cx,clientY:cy,bubbles:true,cancelable:true}));pane.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:cx,clientY:cy,bubbles:true,cancelable:true}));await wait(30)}
            for(const target of [v,pane]){target.dispatchEvent(new MouseEvent('mousedown',{clientX:cx,clientY:cy,button:0,detail:1,bubbles:true,cancelable:true}));window.dispatchEvent(new MouseEvent('mousemove',{clientX:cx+60,clientY:cy+40,bubbles:true}));window.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));await wait(30)}
            const touch=(target,name,points)=>{const ts=points.map(([x,y],i)=>new Touch({identifier:i+1,target,clientX:x,clientY:y}));target.dispatchEvent(new TouchEvent(name,{touches:name==='touchend'?[]:ts,changedTouches:ts,bubbles:true,cancelable:true}))};
            for(const target of [v,pane]){touch(target,'touchstart',[[cx,cy]]);touch(target,'touchmove',[[cx+45,cy+30]]);touch(target,'touchend',[[cx+45,cy+30]]);
              touch(target,'touchstart',[[cx-10,cy],[cx+10,cy]]);touch(target,'touchmove',[[cx-80,cy],[cx+80,cy]]);touch(target,'touchend',[[cx-80,cy],[cx+80,cy]]);await wait(30)}
            for(const target of [v,pane]){target.focus();for(const key of ['+','-','0','ArrowLeft','ArrowDown'])target.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true}));await wait(30)}
            const locked=fixed()===still;
            const button=d.querySelector('button'),detachOn=!d.hidden&&getComputedStyle(d).display!=='none'&&button.disabled&&button.getAttribute('aria-disabled')==='true'&&d.getAttribute('data-pressed')==='false';
            const rules={imageOpacity:getComputedStyle(o).opacity,textOpacity:getComputedStyle(l).opacity,bg:getComputedStyle(r.querySelector('.artifact-markup')).backgroundColor};
            toggle(false);await wait(120);const zoomOffMid=Number(l.dataset.zoom);const opacityOffMid=Number(getComputedStyle(o).opacity);await wait(480);const zoomBack=Number(l.dataset.zoom);const zoomReturned=fitted<zoomOffMid&&zoomOffMid<zoomBack&&Math.abs(zoomBack-zoomStart)<0.01;const dim=window.innerWidth>480?0:1;
            const detachOff=!button.disabled&&!button.hasAttribute('aria-disabled')&&d.getAttribute('data-pressed')==='false';
            const panesBack=Math.abs(size()[dim]-before[dim])<1;
            // Detached before the overlay: off and disabled while it is on (the panes synced as overlaid),
            // detached again after.
            const detachTo=on=>d.dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
            detachTo(true);await wait(30);const detachedBefore=d.getAttribute('data-pressed')==='true'&&!button.disabled;
            toggle(true);await wait(600);const detachedOn=button.disabled&&button.getAttribute('aria-disabled')==='true'&&d.getAttribute('data-pressed')==='false';
            toggle(false);await wait(600);const detachedAfter=!button.disabled&&!button.hasAttribute('aria-disabled')&&d.getAttribute('data-pressed')==='true';
            detachTo(false);await wait(30);
            return [zoomReturned,before[dim]<mid[dim]&&mid[dim]<after[dim],whole&&zoomAnimated,locked,detachOn,rules.imageOpacity==='0.25'&&rules.textOpacity==='1',rules.bg==='rgba(0, 0, 0, 0)'&&!r.querySelector('.artifact-structure'),detachOff,panesBack,detachedBefore&&detachedOn&&detachedAfter,opacityOnMid>0&&opacityOnMid<1&&opacityOffMid>0&&opacityOffMid<1&&textOnMid==='1'];
           })()
        """#, as: [Bool].self)
      let named = [
        "zoom back animated", "the panes move", "the whole page fits, zoom animated", "no gesture moves the scan or the text",
        "Detach present, disabled and off while on", "at rest the scan faded to a quarter, the text opaque",
        "the text on no ground of its own; no structure without a measured text block",
        "Detach enabled and off after", "panes back", "detached before: off and disabled while on, detached again after",
        "the scan fades on the overlay's clock, both ways, the text never",
      ]
      for (check, name) in zip(checks, named) { #expect(check, "\(name)") }
      try await page.expectNoErrors()
    }
  }

  /// The JS the tests share: `inkBox(layer)`, the rendered main text
  /// block's ink box (layout_preview's `_TEXT_BLOCK`, rule for rule) in the
  /// layer's window pixels; `homography(source, destination)`, the
  /// transform taking four points to four (each [x, y]), and `apply`.
  static let shared = #"""
    const inkBox=layer => inkOf(layer, layer.querySelector('.tei-text-block') || layer, true);
    // One element's text's ink (a line's), no rule or box.
    const inkIn=element => inkOf(element, element, false);
    const inkOf=(layer, textBlock, ruled) => {
      const box = layer.getBoundingClientRect();
      const context = document.createElement('canvas').getContext('2d');
      let left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity;
      const take = (l, t, r, b) => { if (!(r > l && b > t)) return; left = Math.min(left, l); top = Math.min(top, t); right = Math.max(right, r); bottom = Math.max(bottom, b); };
      const blank = code => code === 32 || code === 9 || code === 10 || code === 13;
      const walker = document.createTreeWalker(textBlock, NodeFilter.SHOW_TEXT);
      const range = document.createRange();
      const rectOf = (node, start, end) => { range.setStart(node, start); range.setEnd(node, end); return range.getBoundingClientRect(); };
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        const text = node.data;
        if (!/[^ \t\n\r]/.test(text)) continue;
        const style = getComputedStyle(node.parentElement);
        context.font = style.fontStyle + ' ' + style.fontWeight + ' ' + style.fontSize + ' ' + style.fontFamily;
        context.fontVariantCaps = style.fontVariantCaps; context.fontKerning = style.fontKerning;
        const glyphs = [];
        for (let at = 0; at < text.length;) { const end = at + (text.codePointAt(at) > 0xffff ? 2 : 1); if (!blank(text.charCodeAt(at))) glyphs.push([at, end]); at = end; }
        range.setStart(node, 0); range.setEnd(node, text.length);
        const drawn = [...range.getClientRects()].filter(rect => rect.height > 0);
        const oneLine = drawn.every(rect => rect.top < drawn[0].bottom && drawn[0].top < rect.bottom);
        const lines = [];
        for (const [index, [start, end]] of glyphs.entries()) {
          if (oneLine && index > 0 && index < glyphs.length - 1) continue;
          const rect = rectOf(node, start, end);
          if (!(rect.height > 0)) continue;
          const last = lines[lines.length - 1];
          if (last && rect.top < last.bottom && last.top < rect.bottom) { last.end = end; last.glyphs[1] = [start, end, rect]; }
          else lines.push({start, end, top: rect.top, bottom: rect.bottom, glyphs: [[start, end, rect], [start, end, rect]]});
        }
        for (const line of lines) {
          const drawn = rectOf(node, line.start, line.end), metrics = context.measureText(text.slice(line.start, line.end));
          const font = metrics.fontBoundingBoxAscent + metrics.fontBoundingBoxDescent;
          if (!(font > 0) || !(drawn.height > 0)) continue;
          const scale = drawn.height / font;
          const inkTop = drawn.top + (metrics.fontBoundingBoxAscent - metrics.actualBoundingBoxAscent) * scale;
          const inkBottom = drawn.bottom - (metrics.fontBoundingBoxDescent - metrics.actualBoundingBoxDescent) * scale;
          let inkLeft = Infinity, inkRight = -Infinity;
          for (const [start, end, rect] of line.glyphs) { const glyph = context.measureText(text.slice(start, end)); inkLeft = Math.min(inkLeft, rect.left - glyph.actualBoundingBoxLeft * scale); inkRight = Math.max(inkRight, rect.left + glyph.actualBoundingBoxRight * scale); }
          take(inkLeft, inkTop, inkRight, inkBottom);
        }
      }
      if (ruled) for (const drawn of textBlock.querySelectorAll('.tei-rule, .tei-figure-image, .tei-box')) {
        const style = getComputedStyle(drawn);
        const ruled = ['top', 'right', 'bottom', 'left'].some(side => style.getPropertyValue('border-' + side + '-style') !== 'none' && parseFloat(style.getPropertyValue('border-' + side + '-width')) > 0);
        if (drawn.matches('.tei-box') && !ruled) continue;
        const rect = drawn.getBoundingClientRect(); take(rect.left, rect.top, rect.right, rect.bottom);
      }
      if (textBlock !== layer) { const edges = textBlock.getBoundingClientRect(); left = Math.max(left, edges.left); right = Math.min(right, edges.right); }
      return right > left && bottom > top ? [left, top, right, bottom] : null;
    };
    const homography=(source,destination)=>{const rows=[];source.forEach(([x,y],i)=>{const [u,v]=destination[i];rows.push([x,y,1,0,0,0,-u*x,-u*y,u]);rows.push([0,0,0,x,y,1,-v*x,-v*y,v])});
      for(let c=0;c<8;c++){let p=c;for(let r=c+1;r<8;r++)if(Math.abs(rows[r][c])>Math.abs(rows[p][c]))p=r;[rows[c],rows[p]]=[rows[p],rows[c]];for(let r=0;r<8;r++){if(r===c)continue;const f=rows[r][c]/rows[c][c];for(let e=c;e<9;e++)rows[r][e]-=f*rows[c][e]}}
      return [...rows.map((row,i)=>row[8]/row[i]),1]};
    const apply=(h,[x,y])=>{const w=h[6]*x+h[7]*y+h[8];return [(h[0]*x+h[1]*y+h[2])/w,(h[3]*x+h[4]*y+h[5])/w]};
    // Where registration lays the zone (layout_measure.laid_on): onto the ink box's height, centered, the
    // scan's proportions kept.
    const laidOn=(zone,[L,T,R,B])=>{const across=Math.hypot(zone[1][0]-zone[0][0],zone[1][1]-zone[0][1]),down=Math.hypot(zone[3][0]-zone[0][0],zone[3][1]-zone[0][1]),half=across*(B-T)/down/2,mid=(L+R)/2;return [mid-half,T,mid+half,B]};
    """#

  /// The synthetic page the structure tests read: thirty lines in a work's
  /// type area, its text block measured on a blank scan four times the text's
  /// actual size; `blankPage`, a second page after it laid in blank, with
  /// no markup of its own (`data-has-markup`), on a canvas of its own;
  /// `blankCanvas`, a second page with markup whose canvas the manifest
  /// shows with no image (`"blank":true`: changed at its source, no copy of
  /// what was sent kept).
  static func structureServer(
    blankPage: Bool = false, blankCanvas: Bool = false, imageSwitch: Bool = false, words: Bool = false,
    reflowSwitch: Bool = false
  ) async throws -> FixtureServer {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try ["layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    // With `words`, the page as the tools write it before the reader reads it (`data-scan-layout`,
    // `data-word-zones`, each word's span): "OF" letter-spaced on line 1 (a zone a letter), "bro-ken"
    // broken over lines 1 and 2, and "gypsy" with descenders.
    let wordLines = [
      #"<span class="tei-line"><span class="tei-word" data-line="1" data-word="1">OF</span> <span class="tei-word" data-line="1" data-word="2">bro-</span> <span class="tei-word" data-line="1" data-word="4">gypsy</span></span>"#,
      #"<span class="tei-line"><span class="tei-word" data-line="1" data-word="2">ken</span></span>"#,
    ]
    let lines = (1...30).map { words && $0 <= 2 ? wordLines[$0 - 1] : #"<span class="tei-line">Line \#($0) of the page.</span>"# }.joined()
    func zone(_ type: String, _ id: String, _ box: [Int]) -> String {
      let (l, t, r, b) = (box[0], box[1], box[2], box[3])
      return [type, type == "block" ? "main" : "-", id, "\(l)", "\(t)", "\(r)", "\(t)", "\(r)", "\(b)", "\(l)", "\(b)"].joined(separator: " ")
    }
    func wordGeo(_ id: String, _ block: Int, _ line: Int, _ box: [Int]) -> String {
      let (l, t, r, b) = (box[0], box[1], box[2], box[3])
      return [id, "\(block)", "\(line)", "\(l)", "\(t)", "\(r)", "\(t)", "\(r)", "\(b)", "\(l)", "\(b)"].joined(separator: " ")
    }
    let wordData =
      words
      ? #" data-scan-layout=""# + [
        zone("block", "-", [300, 300, 400, 350]), zone("line", "-", [300, 300, 400, 320]), zone("word", "a1", [300, 300, 310, 320]),
        zone("word", "a2", [330, 300, 340, 320]), zone("word", "a3", [360, 300, 370, 320]), zone("word", "b1", [380, 300, 400, 320]),
        zone("line", "-", [300, 330, 400, 350]), zone("word", "b2", [300, 330, 330, 350]), zone("word", "d1", [340, 330, 370, 350]),
      ].joined(separator: ";") + #"" data-word-geometry=""# + [
        wordGeo("a1", 0, 0, [300, 300, 310, 320]), wordGeo("a2", 0, 0, [330, 300, 340, 320]),
        wordGeo("a3", 0, 0, [360, 300, 370, 320]), wordGeo("b1", 0, 0, [380, 300, 400, 320]),
        wordGeo("b2", 0, 1, [300, 330, 330, 350]), wordGeo("d1", 0, 1, [340, 330, 370, 350]),
      ].joined(separator: ";") + #"" data-word-zones="1:1 a1 a2 a3;1:2 b1 b2;1:4 d1""#
      : ""
    let blank: String =
      if blankPage {
        #"<div class="tei-page" data-service-id="/blank" data-active="false" data-has-markup="false"><div class="tei-page-text" data-layer="rendering" data-type-area="false"></div></div>"#
      } else if blankCanvas {
        #"<div class="tei-page" data-service-id="/blank" data-active="false" data-has-markup="true"><div class="tei-page-text" data-layer="rendering" data-type-area="false"><div class="tei-text-block">"#
          + lines + "</div></div></div>"
      } else {
        ""
      }
    let manifest: String =
      if blankPage {
        #"{"canvases":[{"id":"/scan","w":4800,"h":6400,"imgs":["/scan.svg"]},{"id":"/blank","w":4800,"h":6400,"imgs":["/scan.svg"]}]}"#
      } else if blankCanvas {
        #"{"canvases":[{"id":"/scan","w":4800,"h":6400,"imgs":["/scan.svg"]},{"blank":true,"id":"/blank","w":4800,"h":6400}]}"#
      } else {
        #"{"canvases":[{"id":"/scan","w":4800,"h":6400,"imgs":["/scan.svg"]}]}"#
      }
    let html = "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>" + css + #"""
      body{margin:0}.artifact-view{width:100%;height:600px}.artifact-viewer-container{height:560px;flex:none}.tei-line{display:block;font-family:serif!important;white-space:nowrap;letter-spacing:0.3em}</style><link rel="icon" href="data:,"></head><body><div class="artifact-view" data-canvas-shown="true" data-manifest-url="/manifest">
      """# + (imageSwitch ? #"<header><div class="artifact-canvas-toggle"><button>Frame</button></div></header>"# : "") + #"""
      <div class="artifact-viewer-container"><div class="artifact-markup-viewport"><div class="artifact-markup"><div class="tei-view"><div class="tei-page" data-service-id="/scan" data-active="true" data-has-markup="true" data-text-block="300,240 700,248 694,700 294,692"\#(wordData)><div class="tei-page-text" data-layer="rendering" data-type-area="true" style="--tei-type-area-measure: 30; --tei-type-area-height: 40; --tei-type-area-margin: 5; --tei-page-width: 0; --tei-page-height: 0"><div class="tei-text-block">
      """# + lines + "</div></div></div>" + blank + #"""
      </div></div></div><div class="artifact-object"><div class="frame-view" data-service-id="/scan"><div class="frame-viewport"><div class="frame-spinner"></div></div></div></div></div><footer>
      """# + (reflowSwitch ? #"<div class="artifact-reflow-toggle"><button>Reflow</button></div>"# : "") + #"""
      <div class="artifact-overlay-toggle"><button>Overlay</button></div><div class="artifact-detach-toggle"><button class="button-view"><span class="button-icon">Detach</span></button></div></footer></div><script src="/loader.js"></script></body></html>
      """#
    var files: [String: FixtureServer.File] = [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(
        contentType: "application/json",
        body: Data(manifest.utf8)),
      "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="4800" height="6400"/>"#.utf8)),
    ]
    for font in ["noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-latin-ext.woff2", "noto-sans-other.woff2", "noto-sans-italic.woff2", "noto-serif.woff2", "noto-serif-italic.woff2"] {
      files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: assets.appendingPathComponent("fonts/" + font)))
    }
    // The built stylesheets the client asks for as it draws (`loader.js`:
    // the list, then each sheet a view registers), so a page loads clean.
    let sheets = assets.appendingPathComponent("style-sheets")
    for name in try FileManager.default.contentsOfDirectory(atPath: sheets.path)
    where name.hasSuffix(".css") || name.hasSuffix(".json") {
      files["/style-sheets/\(name)"] = .init(
        contentType: name.hasSuffix(".css") ? "text/css" : "application/json",
        body: try Data(contentsOf: sheets.appendingPathComponent(name)))
    }
    return try await FixtureServer(files: files)
  }

  /// With the page's main text block measured on its scan
  /// (`data-text-block`, a skewed quadrilateral in the 0–1000 space) and
  /// its measured lines (`data-scan-layout`, the tools' zones), overlay on
  /// draws the structure overlay (user, 2026-10-14): the edition's lines
  /// solid and the scan's dashed, laid by the homography that takes the
  /// text block's corners onto the rendered main text's ink box (by its
  /// height, centered, the scan's proportions kept), the scan fading out
  /// and the lines fading in on the overlay's one clock, the text never
  /// fading, no scan pixels at rest; a pair within a quarter of the body's leading quiet, one past it
  /// orange, an edition line the scan lacks green, a scan line the edition
  /// lacks red. The view fits the edition's page and the scan's structure,
  /// centered; at rest the reader zooms and pans both as one, never below
  /// the fit, the registration kept at every zoom; Detach is disabled and
  /// off. Overlay off slides the panes apart at the overlay's zoom, the
  /// text's middle and the scan's on one point of the scan, Detach as it
  /// was.
  @Test(arguments: [1440, 440])
  func overlayDrawsTheScansStructureOverTheEditions(width: Int) async throws {
    let server = try await Self.structureServer()
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate("(async()=>{" + Self.shared + #"""
          const wait=ms=>new Promise(resolve=>setTimeout(resolve,ms)),r=document.querySelector('.artifact-view');
          const toggle=on=>r.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
          const surface=()=>r.querySelector('.frame-tile-surface'),viewport=r.querySelector('.frame-viewport'),object=r.querySelector('.artifact-object');
          const pane=r.querySelector('.artifact-markup'),layer=()=>r.querySelector('[data-layer=rendering]'),pageEl=r.querySelector('.tei-page');
          // A scan four times the text's actual size: room to zoom the overlay past twice its fit.
          const W=4800,H=6400,zone=pageEl.dataset.textBlock.split(' ').map(p=>p.split(',').map(Number)).map(([x,y])=>[x/1000*W,y/1000*H]);
          // The scan's measured lines, planted as the tools would write them: each edition line's ink taken
          // back through the registration into the 0–1000 space, but line 10 (the edition's alone), the last
          // half a leading low (a pair off) and one more line two leadings under it (the scan's alone).
          const zoom0=Number(layer().dataset.zoom),lb0=layer().getBoundingClientRect();
          const toLayer=([x,y])=>[(x-lb0.x)/zoom0,(y-lb0.y)/zoom0];
          const [L,T,R,B]=laidOn(zone,[...toLayer(inkBox(layer()).slice(0,2)),...toLayer(inkBox(layer()).slice(2))]);
          const back=homography([[L,T],[R,T],[R,B],[L,B]],zone);
          const rows=[...layer().querySelectorAll('.tei-line')].map(line=>{const [l,t,r2,b]=inkIn(line);return [...toLayer([l,t]),...toLayer([r2,b])]});
          const pitch=rows[1][1]-rows[0][1],rem=parseFloat(getComputedStyle(layer().querySelector('.tei-text-block')).fontSize);
          pageEl.dataset.bodyLeading=String(pitch/rem);
          const quad=([l,t,r2,b])=>[[l,t],[r2,t],[r2,b],[l,b]].map(p=>apply(back,p)).map(([x,y])=>(x/W*1000).toFixed(2)+','+(y/H*1000).toFixed(2)).join(' ');
          const planted=rows.map((row,i)=>i===29?[row[0],row[1]+pitch/2,row[2],row[3]+pitch/2]:row).filter((row,i)=>i!==9);
          const last=rows[rows.length-1];planted.push([last[0],last[1]+2*pitch,last[2],last[3]+2*pitch]);
          pageEl.dataset.scanLayout=['block main - '+zone.map(([x,y])=>(x/W*1000)+' '+(y/H*1000)).join(' ').replace(/,/g,' ')]
            .concat(planted.map(row=>'line - - '+quad(row).replace(/[ ,]/g,' '))).join(';');
          // Its scan block's corners in the window, as drawn, and where the registration lays them.
          // Through the drawing's own transform to the screen: the edition and its structure turned onto the image.
          const scanBlock=()=>{const p=r.querySelector('.artifact-structure [data-side=scan][data-kind=block]');if(!p)return null;const m=p.getScreenCTM();
            return p.getAttribute('points').split(' ').map(q=>q.split(',').map(Number)).map(([x,y])=>{const q=new DOMPoint(x,y).matrixTransform(m);return [q.x,q.y]})};
          // The image's place on screen (its pan and zoom), and its text block's corners there: where the
          // scan's structure, laid on the edition laid on the image, must land (user, 2026-10-28).
          const imageBox=()=>{const c=r.querySelector('.frame-tile-compositor'),b=c.getBoundingClientRect();return [b.x,b.y,b.width,b.height,b.width/W]};
          // The edition turned as the scan is photographed: the scan's structure on the image's text block's own
          // four corners (user, 2026-10-28).
          const target=()=>{const [x,y,w,h]=imageBox();return zone.map(([zx,zy])=>[x+zx/W*w,y+zy/H*h])};
          const off=()=>{const s=scanBlock(),t=target();return s?Math.max(...s.map((q,i)=>Math.hypot(q[0]-t[i][0],q[1]-t[i][1]))):Infinity};
          const place=()=>{const b=layer().getBoundingClientRect();return [Number(layer().dataset.zoom),b.x,b.y]};
          const states=side=>[...new Map([...r.querySelectorAll('.artifact-structure [data-side='+side+'][data-kind=line]')].map(e=>[e.dataset.row,e.dataset.state])).values()];
          const wheel=async(dy,fx,fy,n)=>{const b=pane.getBoundingClientRect();for(let i=0;i<n;i++){pane.dispatchEvent(new WheelEvent('wheel',{deltaY:dy,clientX:b.x+b.width*fx,clientY:b.y+b.height*fy,bubbles:true,cancelable:true}));await wait(20)}};
          await wheel(-40,0.3,0.3,6);await wait(300);const editionBefore=place(),imageBefore=imageBox(),viewBefore=viewport.getBoundingClientRect();
          // Coming on, midway: the scan fading out, the structure's lines fading in, the text itself.
          const fades=()=>{const s=r.querySelector('.artifact-structure');return [Number(getComputedStyle(object).opacity),s?Number(getComputedStyle(s).opacity):-1,getComputedStyle(layer()).opacity]};
          toggle(true);await wait(150);const onMid=fades();
          await wait(650);
          const registered=off();const atRest=fades();
          // At rest: the image as its pane shows it, unwarped, at a quarter; the structure whole; the planted divergences
          // marked, every other line quiet.
          const unwarped=getComputedStyle(surface()).transform==='none'&&Math.abs(atRest[0]-0.25)<1e-6&&atRest[1]===1&&atRest[2]==='1';
          const between=f=>f[0]>0&&f[0]<1&&f[1]>0&&f[1]<1&&f[2]==='1';
          const edition=states('edition'),scan=states('scan');
          const count=(list,state)=>list.filter(s=>s===state).length;
          const marked=edition.length===30&&scan.length===30&&count(edition,'extra')===1&&count(edition,'off')===1&&count(scan,'off')===1
            &&count(scan,'missing')===1&&count(edition,'within')===28&&count(scan,'within')===28;
          const strokes=(()=>{const q=r.querySelector('.artifact-structure [data-side=edition][data-state=within]'),o=r.querySelector('.artifact-structure [data-state=off]'),s=r.querySelector('.artifact-structure [data-side=scan]');
            return getComputedStyle(q).strokeWidth==='1px'&&getComputedStyle(o).strokeWidth==='2px'&&getComputedStyle(q).strokeDasharray==='none'&&getComputedStyle(s).strokeDasharray!=='none'})();
          // The image as its pane showed it before the overlay (its zoom following the edition's, the panes linked),
          // never moved by the overlay: its pane made the overlay's whole, the same point at its middle (centered along
          // a side it no longer fills) and the same zoom over its fit (`ImageView`'s resize).
          const vb=viewport.getBoundingClientRect(),ib=imageBox();
          const seen=([x,y,w,h,z],v)=>[(v.x+v.width/2-x)/w,(v.y+v.height/2-y)/h,z/Math.min(v.width/W,v.height/H)];
          const fits=(()=>{const a=seen(imageBefore,viewBefore),b=seen(ib,vb);
            // Along a side it no longer fills, centered in its pane, as its pane centers any image narrower than it.
            const along=(k,extent,size)=>extent<=size+1?Math.abs(b[k]-0.5)<1e-3:Math.abs(a[k]-b[k])<1e-3;
            return along(0,ib[2],vb.width)&&along(1,ib[3],vb.height)&&Math.abs(a[2]-b[2])<1e-3})();
          const pb=pane.getBoundingClientRect();
          const detach=r.querySelector('.artifact-detach-toggle'),detachButton=detach.querySelector('button');
          const detachOn=!detach.hidden&&getComputedStyle(detach).display!=='none'&&detachButton.disabled&&detachButton.getAttribute('aria-disabled')==='true'&&detach.getAttribute('data-pressed')==='false';
          // The overlay's zoom and pan the image's, the edition on it: never below its fit; at twice the fit,
          // dragged and keyed, still registered.
          const fit=Math.min(vb.width/W,vb.height/H);
          await wheel(40,0.5,0.5,20);const floor=Math.abs(imageBox()[4]-fit)<1e-9;
          for(let i=0;i<60&&imageBox()[4]<2*fit;i++)await wheel(-40,0.5,0.5,1);
          const zoomed=imageBox()[4]>=2*fit*0.98,zoomedOff=off();
          // A drag from the blank right of the lines (a press on text selects it).
          const before=place(),cx=pb.right-8,cy=pb.y+pb.height/2;
          pane.dispatchEvent(new MouseEvent('mousedown',{clientX:cx,clientY:cy,button:0,detail:1,bubbles:true,cancelable:true}));window.dispatchEvent(new MouseEvent('mousemove',{clientX:cx-30,clientY:cy+40,bubbles:true}));window.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));await wait(60);
          const dragged=place(),pannedOff=off();
          // The key away from the edge the drag moved toward.
          pane.focus();pane.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowDown',bubbles:true,cancelable:true}));await wait(60);
          const keyed=place(),keyedOff=off();
          const panned=(dragged[1]!==before[1]||dragged[2]!==before[2])&&(keyed[2]!==dragged[2]);
          // Overlay off from three times the image's fit: the image keeps its view, the edition slides back to
          // where it was before the overlay (user, 2026-10-28).
          pane.dispatchEvent(new KeyboardEvent('keydown',{key:'0',bubbles:true,cancelable:true}));await wait(60);
          for(let i=0;i<90&&imageBox()[4]<3*fit;i++)await wheel(-40,0.5,0.5,1);
          await wait(100);
          const imageZoom=seen(imageBox(),viewport.getBoundingClientRect())[2],editionFrom=place();
          toggle(false);await wait(150);const offMid=fades(),editionMid=place();await wait(850);
          const editionTo=place();
          // Midway out, the edition between where it lay on the image and where it goes back to, never jumping.
          const strictly=(a,m,b)=>Math.min(a,b)<m&&m<Math.max(a,b);
          const exitMoving=[0,1,2].some(k=>strictly(editionFrom[k],editionMid[k],editionTo[k]));
          const gone=!r.querySelector('.artifact-structure')&&getComputedStyle(object).opacity==='1';
          const kept=Math.abs(seen(imageBox(),viewport.getBoundingClientRect())[2]-imageZoom)/imageZoom<0.01;
          const sameSpot=Math.max(Math.abs(editionTo[0]-editionBefore[0])*1000,Math.abs(editionTo[1]-editionBefore[1]),Math.abs(editionTo[2]-editionBefore[2]));
          const p2=pane.getBoundingClientRect(),v2=viewport.getBoundingClientRect();
          const apart=window.innerWidth<=480||p2.right<=v2.left+1;
          const detachOff=!detachButton.disabled&&!detachButton.hasAttribute('aria-disabled')&&detach.getAttribute('data-pressed')==='false';
          const detachTo=on=>detach.dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
          detachTo(true);await wait(30);toggle(true);await wait(900);const detachedOn=detachButton.disabled&&detach.getAttribute('data-pressed')==='false';
          toggle(false);await wait(900);const detachedAfter=!detachButton.disabled&&detach.getAttribute('data-pressed')==='true';detachTo(false);await wait(30);
          // Reduced motion: the end state at once, each way.
          const media=window.matchMedia;window.matchMedia=q=>q.includes('reduced-motion')?{matches:true}:media.call(window,q);
          const still=document.createElement('style');still.textContent='*{transition:none!important}';document.head.appendChild(still);
          toggle(true);await wait(80);const instantOn=off()<2&&Math.abs(fades()[0]-0.25)<1e-6&&fades()[1]===1;
          toggle(false);await wait(80);const instantOff=!r.querySelector('.artifact-structure')&&getComputedStyle(object).opacity==='1';
          window.matchMedia=media;still.remove();
          return [registered<2,unwarped,marked,strokes,fits,detachOn,floor,zoomed&&zoomedOff<2,panned&&pannedOff<2&&keyedOff<2,gone&&kept,sameSpot<2,apart,detachOff,
            detachedOn&&detachedAfter,instantOn&&instantOff,Math.round(registered*100)/100,Math.round(sameSpot*100)/100,edition.length,scan.length,count(edition,'extra'),count(edition,'off'),count(scan,'off'),count(scan,'missing'),zoomedOff,pannedOff,keyedOff,between(onMid)&&between(offMid),exitMoving].map(Number);
        })()
        """#, as: [Double].self)
      let named = [
        "the scan's structure lands on the image's text block within 2px (off by \(checks[15]))",
        "at rest the image as its pane shows it, unwarped, at a quarter, the structure whole, the text opaque",
        "the planted divergences marked (one extra, one pair off, one missing), every other line quiet (rows \(checks[17]), \(checks[18]); extra \(checks[19]), off \(checks[20]), \(checks[21]), missing \(checks[22]))",
        "quiet strokes 1px, marked 2px, the edition's solid, the scan's dashed",
        "the image as its pane showed it before the overlay: the same point at its middle, the same zoom over its fit",
        "Detach present, disabled and off while the overlay is on", "the zoom never goes below the fit",
        "the image zoomed to twice its fit, the registration holds within 2px (off by \(checks[23]))", "dragged and keyed, the image pans and the edition and its structure stay on it (off by \(checks[24]), \(checks[25])))",
        "overlay off: the structure gone, the image keeps its zoom over its fit",
        "overlay off: the edition back where it was before the overlay within 2px (off by \(checks[16]))",
        "overlay off: the panes side by side", "Detach enabled and off after",
        "detached before: off and disabled while on, detached again after", "with reduced motion the end state applies at once, on and off",
      ]
      for (check, name) in zip(checks, named) { #expect(check == 1, "\(name)") }
      #expect(checks[26] == 1, "midway, each way, the scan and the structure's lines strictly between, the text opaque")
      #expect(checks[27] == 1, "midway out, the edition between where it lay on the image and where it goes back to")
      try await page.expectNoErrors()
    }
  }

  /// Overlay on and off four times (user, 2026-10-14), the text zoomed in
  /// first (the synced image with it, past its fit): every exit as the
  /// first—midway, the image's pane strictly between the overlay's and
  /// side by side on each axis it moves along, the image moving (and, its
  /// scan not laid by a text block, scaling with its pane), its
  /// proportions kept; every end the same box as the first. With and
  /// without a measured text block.
  @Test(arguments: [1440, 440], [true, false])
  func everyOverlayExitIsTheFirsts(width: Int, registered: Bool) async throws {
    let server = try await Self.structureServer()
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let cycles = try await page.evaluate(#"""
        (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view'),W=4800,H=6400;
          const toggle=on=>r.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
          const viewport=r.querySelector('.frame-viewport'),object=r.querySelector('.artifact-object');
          const image=()=>{const v=viewport.getBoundingClientRect(),g=r.querySelector('.frame-tile-compositor').getAttribute('transform').match(/-?[\d.]+(e-?\d+)?/g).map(Number);return [v.x+g[0],v.y+g[1],W*g[2],H*g[2]]};
          const pane=()=>{const b=object.getBoundingClientRect();return [b.x,b.y,b.width,b.height]};
          if(!REGISTERED)r.querySelector('.tei-page').removeAttribute('data-text-block');
          const m=r.querySelector('.artifact-markup'),mb=m.getBoundingClientRect();
          for(let i=0;i<6;i++){m.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:mb.x+mb.width/2,clientY:mb.y+mb.height/2,bubbles:true,cancelable:true}));await wait(30)}
          await wait(400);
          const out=[];
          for(let cycle=0;cycle<4;cycle++){toggle(true);await wait(900);const from=[image(),pane()];toggle(false);await wait(150);const mid=[image(),pane()];await wait(850);out.push({from,mid,to:[image(),pane()]})}
          return JSON.stringify(out)})()
        """#.replacingOccurrences(of: "REGISTERED", with: registered ? "true" : "false"), as: String.self)
      struct Sample: Decodable { let from: [[Double]]; let mid: [[Double]]; let to: [[Double]] }
      let samples = try JSONDecoder().decode([Sample].self, from: Data(cycles.utf8))
      func strictly(_ a: Double, _ m: Double, _ b: Double) -> Bool { min(a, b) < m && m < max(a, b) }
      for (index, sample) in samples.enumerated() {
        let pane = (sample.from[1], sample.mid[1], sample.to[1])
        // The pane parts on both of the axes it moves along.
        let moving = (0..<4).filter { abs(pane.0[$0] - pane.2[$0]) > 1 }
        #expect(!moving.isEmpty && moving.allSatisfy { strictly(pane.0[$0], pane.1[$0], pane.2[$0]) },
          "cycle \(index + 1) at \(width): the image's pane midway out \(pane.1), from \(pane.0) to \(pane.2)")
        let image = (sample.from[0], sample.mid[0], sample.to[0])
        #expect([0, 1].contains { strictly(image.0[$0], image.1[$0], image.2[$0]) },
          "cycle \(index + 1) at \(width): the image midway out \(image.1), from \(image.0) to \(image.2)")
        // Its size changing as its pane's fit does (stacked, its height),
        // midway between.
        if !registered, abs(image.0[2] - image.2[2]) > 1 {
          #expect(strictly(image.0[2], image.1[2], image.2[2]), "cycle \(index + 1) at \(width): the image scales with its pane")
        }
        #expect(abs(image.1[2] / image.1[3] - image.0[2] / image.0[3]) < 1e-6, "cycle \(index + 1): the image's proportions")
        let first = samples[0].to
        #expect(zip(sample.to[0] + sample.to[1], first[0] + first[1]).allSatisfy { abs($0 - $1) < 1 },
          "cycle \(index + 1) at \(width) ends at \(sample.to), the first at \(first)")
      }
      try await page.expectNoErrors()
    }
  }

  /// The text at its fit, overlay on and off without zooming in it
  /// leaves the text at its own pane's fit (user, 2026-10-17), side by side
  /// and stacked on a phone, where the overlay's fit is about twice the
  /// pane's: no scrollport on either axis, ringed (a page's diff state) or
  /// not, at every device scale, and the fit kept as the fit, which
  /// follows the pane. The overlay framed the page in the pane's whole
  /// client box, a few pixels taller than its room, and off kept that
  /// zoom: the pane scrolled by them (on a phone, by half the page).
  @Test(arguments: [
    (1440, 600, 1.0, false, false), (1440, 600, 1.0, true, false), (1309, 600, 1.1, true, false),
    (1152, 600, 1.25, true, false), (1234, 600, 1.75, true, false), (1440, 600, 2.0, true, false),
    (375, 812, 3.0, true, true),
  ])
  func overlayOffAtTheFitLeavesNoScrollport(width: Int, height: Int, scale: Double, ringed: Bool, touch: Bool) async throws {
    let server = try await Self.structureServer()
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: height, deviceScaleFactor: scale, touch: touch)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let states = try await page.evaluate((Self.atTheFit + #"""
          const out=[state()];
          for(let cycle=0;cycle<2;cycle++){toggle(true);await wait(900);toggle(false);await wait(900);out.push(state())}
          return JSON.stringify(out)})()
        """#).replacingOccurrences(of: "RINGED", with: ringed ? "true" : "false"), as: String.self)
      let samples = try JSONDecoder().decode([[Double]].self, from: Data(states.utf8))
      let named = ["before", "after one overlay", "after two"]
      for (sample, name) in zip(samples, named) {
        #expect(sample[1] <= sample[2] && sample[3] <= sample[4],
          "\(name) at \(width)×\(scale)\(ringed ? ", ringed" : ""): no scrollport (scroll \(sample[3])×\(sample[1]), client \(sample[4])×\(sample[2]))")
        #expect(sample[5] == 1, "\(name) at \(width)×\(scale): the text kept at its fit")
        #expect(abs(sample[0] - samples[0][0]) < 1e-6, "\(name) at \(width)×\(scale): its zoom \(sample[0]), the fit's \(samples[0][0])")
      }
      try await page.expectNoErrors()
    }
  }

  /// A zoom the reader chose in the overlay is the image's (user,
  /// 2026-10-28: the image stays as its pane shows it, the edition laid on
  /// it), side by side and stacked on a phone: zoomed in the overlay, the
  /// image past its fit and the edition on it; overlay off, the image
  /// keeps that zoom and the edition is back where it was before, at its
  /// pane's fit.
  @Test(arguments: [(1440, 600, 1.0, false), (375, 812, 3.0, true)])
  func overlayOffKeepsAZoomChosenInTheOverlay(width: Int, height: Int, scale: Double, touch: Bool) async throws {
    let server = try await Self.structureServer()
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: height, deviceScaleFactor: scale, touch: touch)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let states = try await page.evaluate((Self.atTheFit + #"""
          // The image's zoom over its fit: its drawn width over its viewport's fit width.
          const imageOver=()=>{const vp=[...document.querySelectorAll('.frame-viewport')].find(e=>e.getBoundingClientRect().width>0),c=vp.querySelector('.frame-tile-compositor')||vp.firstElementChild,r=c.getBoundingClientRect(),b=vp.getBoundingClientRect();return Math.max(r.width/b.width,r.height/b.height)};
          const fit=state(),imageBefore=imageOver();toggle(true);await wait(900);const imageOn=imageOver();
          const o=pane.getBoundingClientRect();
          for(let i=0;i<6;i++){pane.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:o.x+o.width/2,clientY:o.y+o.height/2,bubbles:true,cancelable:true}));await wait(30)}
          await wait(100);const chosen=state(),imageChosen=imageOver();toggle(false);await wait(900);
          return JSON.stringify([fit,chosen,state(),[imageBefore,imageChosen,imageOver(),imageOn]])})()
        """#).replacingOccurrences(of: "RINGED", with: "false"), as: String.self)
      let samples = try JSONDecoder().decode([[Double]].self, from: Data(states.utf8))
      let (fit, chosen, after, image) = (samples[0], samples[1], samples[2], samples[3])
      #expect(chosen[0] > fit[0] * 1.2, "at \(width): the edition zoomed with the image, \(chosen[0]) over the pane's fit \(fit[0])")
      #expect(abs(image[3] - image[0]) < 0.02, "at \(width): overlay on, the image as its pane showed it, \(image[0]), now \(image[3])")
      #expect(image[1] > image[0] * 1.2, "at \(width): the image zoomed in the overlay, \(image[1]) over \(image[0])")
      #expect(abs(image[2] - image[1]) / image[1] < 0.02, "at \(width): off, the image keeps its zoom \(image[1]), now \(image[2])")
      #expect(abs(after[0] - fit[0]) < 1e-6 && after[5] == 1, "at \(width): off, the edition back at its fit \(fit[0]), now \(after[0])")
      try await page.expectNoErrors()
    }
  }

  /// A page with no markup of its own (`TEIView`'s `data-has-markup`,
  /// `TEIRenderer.hasMarkup`: a page laid in blank) has nothing for the
  /// overlay to lay, and a page shown with no image (`blankCanvas`, the
  /// manifest's `"blank":true`) nothing to compare its text against (user,
  /// 2026-10-17)—one rule (`ArtifactView`'s `overlayApplies`): turned to
  /// with the overlay on, the overlay goes off; its switch is disabled there
  /// (`disabled`, `aria-disabled`), its label kept; back on a page with
  /// markup and an image, with a measured text block or without one, it is
  /// enabled again, the overlay still off. The page with no image shows its
  /// text alone, as with the images off (`data-canvas-shown`, the image pane
  /// put away); the page with one, its image again.
  @Test(arguments: [true, false], [false, true])
  func overlayIsOffAndDisabledOnAPageWithNoMarkupOrNoImage(registered: Bool, blankCanvas: Bool) async throws {
    let server = try await Self.structureServer(blankPage: !blankCanvas, blankCanvas: blankCanvas)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: 1440, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate(#"""
        (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
          const wrap=r.querySelector('.artifact-overlay-toggle'),button=wrap.querySelector('button');
          if(!REGISTERED)r.querySelector('.tei-page').removeAttribute('data-text-block');
          const turn=async index=>{r.dispatchEvent(new CustomEvent('artifact-show-canvas',{detail:String(index)}));await wait(900)};
          const shown=()=>r.querySelector('.artifact-markup .tei-page[data-active=true]').dataset.serviceId;
          const enabled=()=>!button.disabled&&!button.hasAttribute('aria-disabled')&&button.textContent.trim()==='Overlay';
          const disabled=()=>button.disabled&&button.getAttribute('aria-disabled')==='true'&&button.textContent.trim()==='Overlay';
          const off=()=>r.dataset.overlayActive==='false'&&wrap.getAttribute('data-pressed')==='false'&&button.getAttribute('aria-pressed')==='false'
            &&r.dataset.overlayRegistered!=='true'&&!r.querySelector('.artifact-structure');
          const pane=()=>getComputedStyle(r.querySelector('.artifact-object')).display;
          const imaged=()=>r.dataset.canvasShown==='true'&&pane()!=='none';
          const alone=()=>r.dataset.canvasShown==='false'&&pane()==='none';
          const second=()=>BLANKCANVAS?alone():imaged();
          const enabledFirst=shown()==='/scan'&&enabled();
          // On, as its switch turns it on: pressed, then its event.
          wrap.setAttribute('data-pressed','true');button.setAttribute('aria-pressed','true');
          wrap.dispatchEvent(new CustomEvent('toggle-button-update',{detail:'true'}));await wait(900);
          const on=r.dataset.overlayActive==='true';
          await turn(1);const offOnBlank=shown()==='/blank'&&off()&&disabled()&&second();
          await turn(0);const enabledBack=shown()==='/scan'&&enabled()&&off()&&imaged();
          await turn(1);const disabledAgain=shown()==='/blank'&&disabled()&&off()&&second();
          return [enabledFirst,on,offOnBlank,enabledBack,disabledAgain].map(Number)})()
        """#.replacingOccurrences(of: "REGISTERED", with: registered ? "true" : "false")
          .replacingOccurrences(of: "BLANKCANVAS", with: blankCanvas ? "true" : "false"), as: [Int].self)
      let lacking = blankCanvas ? "no image" : "no markup"
      let named = [
        "a page with markup and an image: the switch enabled", "the overlay on",
        "turned to a page with \(lacking): the overlay off, its switch disabled"
          + (blankCanvas ? ", the text alone" : ", the image shown"),
        "back on a page with markup and an image: enabled, the overlay still off, the image shown",
        "on the page with \(lacking) again: disabled, off" + (blankCanvas ? ", the text alone" : ""),
      ]
      for (check, name) in zip(checks, named) { #expect(check == 1, "\(name) (registered: \(registered))") }
      try await page.expectNoErrors()
    }
  }

  /// The images put away (the header's Image switch) with the overlay
  /// on take the overlay with them (user, 2026-10-18): the pane leaves
  /// overlay mode as the overlay's own switch would leave it (not active,
  /// not registered, not fading, the pane scrolling again), the overlay's
  /// switch off and disabled. The images back on bring the overlay back as
  /// it was: on, registered, its switch pressed and enabled.
  @Test(arguments: [true, false])
  func imagesOffTakeTheOverlayWithThem(registered: Bool) async throws {
    let server = try await Self.structureServer(imageSwitch: true)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: 1440, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate(#"""
        (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
          if(!REGISTERED)r.querySelector('.tei-page').removeAttribute('data-text-block');
          const press=(wrap,on)=>{wrap.setAttribute('data-pressed',on?'true':'false');wrap.querySelector('button').setAttribute('aria-pressed',on?'true':'false');
            wrap.dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}))};
          const images=r.querySelector('.artifact-canvas-toggle'),overlay=r.querySelector('.artifact-overlay-toggle'),button=overlay.querySelector('button');
          const pane=r.querySelector('.artifact-markup');
          press(images,true);await wait(900);
          const imagesOn=r.dataset.canvasShown==='true';
          press(overlay,true);await wait(900);
          const on=()=>r.dataset.overlayActive==='true'&&overlay.getAttribute('data-pressed')==='true'&&button.getAttribute('aria-pressed')==='true'
            &&!button.disabled&&(r.dataset.overlayRegistered==='true')===REGISTERED;
          const overlayOn=on();
          press(images,false);await wait(900);
          const off=r.dataset.canvasShown==='false'&&r.dataset.overlayActive==='false'&&r.dataset.overlayRegistered!=='true'
            &&r.dataset.overlayFading!=='true'&&overlay.getAttribute('data-pressed')==='false'&&button.getAttribute('aria-pressed')==='false'
            &&button.disabled&&button.getAttribute('aria-disabled')==='true'&&getComputedStyle(pane).overflowY==='auto'
            &&!r.querySelector('.artifact-structure');
          press(images,true);await wait(900);
          const back=r.dataset.canvasShown==='true'&&on();
          return [imagesOn,overlayOn,off,back].map(Number)})()
        """#.replacingOccurrences(of: "REGISTERED", with: registered ? "true" : "false"), as: [Int].self)
      let named = [
        "the images on", "the overlay on",
        "the images off: the overlay off in the pane and its switch, disabled, the pane scrolling",
        "the images back on: the overlay back on, its switch pressed",
      ]
      for (check, name) in zip(checks, named) { #expect(check == 1, "\(name) (registered: \(registered))") }
      try await page.expectNoErrors()
    }
  }

  /// Reflow puts the overlay away (user, 2026-10-26: no page to lay on the
  /// scan), its structure with it, at once (user, 2026-11-05: overlay, then
  /// Reflow, left the scene's boxes at the unreflowed page's place, off the
  /// reflowed text, fully drawn once the overlay's fade was done): no
  /// structure in the pane, the overlay not active, its switch off and
  /// disabled. Reflow off brings the overlay back as it was, its structure
  /// drawn again. A structure is drawn only from the scan's measured lines
  /// and the body's leading (`measuredStructure`): the page carries the
  /// tools' zones (`words`) and its leading is planted.
  @Test(arguments: [1440, 440])
  func reflowPutsTheOverlayAndItsStructureAway(width: Int) async throws {
    let server = try await Self.structureServer(words: true, reflowSwitch: true)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate(#"""
        (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
          const press=(wrap,on)=>{wrap.setAttribute('data-pressed',on?'true':'false');wrap.querySelector('button').setAttribute('aria-pressed',on?'true':'false');
            wrap.dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}))};
          const reflow=r.querySelector('.artifact-reflow-toggle'),overlay=r.querySelector('.artifact-overlay-toggle'),button=overlay.querySelector('button');
          const drawn=()=>!!r.querySelector('.artifact-markup .artifact-structure');
          r.querySelector('.tei-page').dataset.bodyLeading='1.25';
          press(overlay,true);await wait(900);
          const overlayOn=r.dataset.overlayActive==='true'&&drawn();
          press(reflow,true);await wait(80);
          const goneAtOnce=r.dataset.reflow==='true'&&!drawn();
          await wait(900);
          const away=!drawn()&&r.dataset.overlayActive==='false'&&r.dataset.overlayRegistered!=='true'
            &&overlay.getAttribute('data-pressed')==='false'&&button.disabled&&button.getAttribute('aria-disabled')==='true';
          press(reflow,false);await wait(900);
          const back=r.dataset.reflow==='false'&&r.dataset.overlayActive==='true'&&overlay.getAttribute('data-pressed')==='true'&&drawn();
          return [overlayOn,goneAtOnce,away,back].map(Number)})()
        """#, as: [Int].self)
      let named = [
        "the overlay on, its structure drawn", "Reflow on: the structure gone at once",
        "Reflow on: the overlay off and its switch disabled, no structure", "Reflow off: the overlay back, its structure drawn",
      ]
      for (check, name) in zip(checks, named) { #expect(check == 1, "\(name) at \(width)") }
      try await page.expectNoErrors()
    }
  }

  /// A word whose `@facs` names several zones of one scan line—a title's
  /// letter-spaced "OF", a zone a letter, as on prod madrigal dd5cc0b2's
  /// page 3—is banded on the scan as one box, the union of its zones,
  /// never its letters apart; the scan's point between two of its letters
  /// marks it (user, 2026-10-18). A word broken over two lines is a band a
  /// line. The model's grouping is the authority: words are planted as the
  /// tools write them (`data-scan-layout`, `data-word-zones`).
  @Test(arguments: [1440, 440])
  func aLetterSpacedWordIsBandedAsOneBox(width: Int) async throws {
    let server = try await Self.structureServer(words: true)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let checks = try await page.evaluate(#"""
        (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
          const page=r.querySelector('.tei-page');
          // Planted before the reader read the page (`structureServer(words:)`).
          const bands=()=>[...document.querySelectorAll('.frame-word')].filter(b=>!b.hidden).map(b=>b.getBoundingClientRect());
          const words=[...page.querySelectorAll('.tei-word')],object=r.querySelector('.artifact-object');
          words[0].dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(100);
          const of=bands();
          // One band, the union's shape: 70 by 20 of the 0–1000 space on a 4800 by 6400 scan.
          const ratio=of.length===1?(of[0].width/of[0].height)/((70*4800)/(20*6400)):0;
          const one=of.length===1&&Math.abs(ratio-1)<0.05;
          // The word marked as the scan's, its point on the scan (`at`: the band's fraction across).
          const leave=async()=>{object.dispatchEvent(new MouseEvent('mouseleave'));r.querySelector('.artifact-markup').dispatchEvent(new MouseEvent('mouseleave'));await wait(50)};
          const viaScan=async(w,across)=>{w.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(100);const b=bands()[0];await leave();
            object.dispatchEvent(new MouseEvent('mousemove',{clientX:b.x+across*b.width,clientY:b.y+b.height/2,bubbles:true}));await wait(100)};
          // The scan between O and F (x 320 of 300–370) marks the word with blue ink (no background band).
          const probe=document.createElement('div');document.body.appendChild(probe);
          probe.style.backgroundColor='var(--color-blue)';const solid=getComputedStyle(probe).backgroundColor;probe.remove();
          await leave();
          let gap=false,inkBlue=false;
          if(of.length===1){const b=of[0];object.dispatchEvent(new MouseEvent('mousemove',{clientX:b.x+(320-300)/70*b.width,clientY:b.y+b.height/2,bubbles:true}));await wait(100);
            gap=words[0].dataset.corresponding==='true'&&bands().length===1;
            const ws=getComputedStyle(words[0]);
            inkBlue=ws.color===solid&&ws.backgroundImage==='none'&&ws.backgroundColor==='rgba(0, 0, 0, 0)'}
          await leave();
          words[1].dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(100);
          const broken=bands().length===2&&words[3].dataset.corresponding==='true';
          // The pair: the scan wears the translucent blue band while the Parse side wears blue ink.
          const scanBand=[...document.querySelectorAll('.frame-word')].find(b=>!b.hidden),scanStyle=getComputedStyle(scanBand);
          const lowOpacity=getComputedStyle(document.documentElement).getPropertyValue('--opacity-low').trim();
          const marked=page.querySelector('.tei-word[data-corresponding="true"]');
          const blue=!!scanBand&&scanStyle.backgroundColor===solid&&Math.abs(parseFloat(scanStyle.opacity)-parseFloat(lowOpacity))<0.001
            &&!!marked&&getComputedStyle(marked).color===solid&&getComputedStyle(marked).backgroundImage==='none';
          return [one,gap,inkBlue,broken,blue].map(Number)})()
        """#, as: [Int].self)
      let named = [
        "the letter-spaced word: one band, the union of its zones",
        "the scan between its letters marks the word",
        "the marked Parse word wears blue ink with no background band",
        "the word broken over lines: a band a line, its other part marked",
        "the scan wears the translucent blue band and the marked Parse word wears blue ink",
      ]
      for (check, name) in zip(checks, named) { #expect(check == 1, "\(name) (width \(width))") }
      try await page.expectNoErrors()
    }
  }

  /// The fixture's reader at the text's fit, side by side or stacked:
  /// `RINGED` rings the pane (gnorium-web TestamentView's diff state: its
  /// border round); `toggle(on)`, `state()` (zoom, scroll and client
  /// height, width, the fit stored), `wait`, `pane` defined; the caller
  /// closes the function.
  static let atTheFit = #"""
    (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
      const toggle=on=>r.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
      const pane=r.querySelector('.artifact-markup'),layer=()=>r.querySelector('[data-layer=rendering]');
      if(RINGED){const ring=document.createElement('style');ring.textContent='.artifact-markup{border:1px solid #888!important}';document.head.appendChild(ring);await wait(300)}
      // To its fit: zoomed out past it, never below it.
      const b=pane.getBoundingClientRect();
      for(let i=0;i<40;i++){pane.dispatchEvent(new WheelEvent('wheel',{deltaY:40,clientX:b.x+b.width/2,clientY:b.y+b.height/2,bubbles:true,cancelable:true}));await wait(10)}
      await wait(400);
      const state=()=>[Number(layer().dataset.zoom),pane.scrollHeight,pane.clientHeight,pane.scrollWidth,pane.clientWidth,sessionStorage.getItem('gnorium:artifact-zoom:rendering')==='fit'?1:0];
    """#

  /// What the reader's structure overlay draws (`.artifact-structure`):
  /// each side's line rows by state (a row drawn once, whatever its lines),
  /// and the scan's main blocks' corners as drawn, in the layer's own pixels.
  static let drawnScript = #"""
    const drawnStates=side=>[...new Map([...document.querySelectorAll('.artifact-structure [data-side='+side+'][data-kind=line]')].map(e=>[e.dataset.row,e.dataset.state])).values()];
    const tally=list=>list.reduce((t,s)=>(t[s]=(t[s]||0)+1,t),{});
    const blocks=[...document.querySelectorAll('.artifact-structure polygon[data-kind=block]')].map(e=>e.getAttribute('points').split(/[ ,]/).map(Number));
    return {drawn:{edition:tally(drawnStates('edition')),scan:tally(drawnStates('scan'))},blocks};
    """#

  /// What the scene counts: each state's rows, each side, and the scan's
  /// blocks as drawn.
  struct Scene: Decodable {
    let drawn: [String: [String: Int]]
    let blocks: [[Double]]
  }

  /// Skeat's first ten canvases with a text block zone and the tools'
  /// measured layout (canvas 2's zone derived: the work's type area placed on a
  /// scan with no main text) (design-notes/skeat: each one's TEI with its
  /// zones and the witness's renditions, `header.xml`; its scan), rendered
  /// by the run's server's TEI preview (its words marked, as a reader's) and
  /// read by the client (user, 2026-10-14). Side by side, every word of
  /// the edition bands its zones on the scan, as the tools linked them
  /// (each `<w>`'s `@facs`, user, 2026-10-15), and a band's zone on the scan
  /// marks the edition's word; a word broken over lines is one: either part
  /// bands both its zones and marks the other part. Overlay on draws the structure: every
  /// line's state as the reader's own rule gives it, held to the model's
  /// structure image (gnorium-python `test_structure_skeat`, both against
  /// `structure.json`), never to a copy of the rule here; zoomed to twice
  /// the fit, the registration holds: the same states and the scan's blocks
  /// where they were in the layer. Each canvas's marked lines are reported.
  @Test(arguments: [2, 3, 4, 5, 6, 7, 9, 10], [1440, 440])
  func structureOverlayAndWordsOfSkeat(canvas: Int, width: Int) async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let skeat = root.appendingPathComponent("design-notes/skeat")
    var tei = try String(contentsOf: skeat.appendingPathComponent("canvas-\(canvas).xml"), encoding: .utf8)
    let renditions = try String(contentsOf: skeat.appendingPathComponent("header.xml"), encoding: .utf8)
    let scan = try Data(contentsOf: skeat.appendingPathComponent("scans/canvas-\(canvas).jpg"))
    guard let facsimile = tei.range(of: #"<facsimile\b[\s\S]*?</facsimile>"#, options: .regularExpression) else {
      Issue.record("canvas \(canvas) has no facsimile")
      return
    }
    let surface = String(tei[facsimile])
    #expect(surface.contains(#"type="line""#), "canvas \(canvas) keeps no measured lines")
    tei.removeSubrange(facsimile)
    let document = #"<TEI xmlns="http://www.tei-c.org/ns/1.0"><teiHeader><encodingDesc><tagsDecl>"# + renditions + "</tagsDecl></encodingDesc></teiHeader>" + surface + "<text><body>" + tei + "</body></text></TEI>"
    var request = URLRequest(url: gnorium.baseURL.appendingPathComponent("testaments/tei-preview"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["tei": document, "words": true])
    let preview = String(decoding: try await URLSession.shared.data(for: request).0, as: UTF8.self)
    guard let open = preview.range(of: "<body>"), let close = preview.range(of: "</body>", options: .backwards) else {
      Issue.record("the TEI preview has no body")
      return
    }
    let styles = preview[..<open.lowerBound].matches(of: #/<style[^>]*>[\s\S]*?<\/style>/#).map { String($0.output) }.joined()
    let view = String(preview[open.upperBound..<close.lowerBound]).replacing(#/data-service-id="[^"]*"/#, with: #"data-service-id="/scan""#)
    let css = try [
      "layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css", "tooltip-view.css", "sheet-view.css",
      "dialog-sheet-view.css", "gloss-sheet-view.css",
    ].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    // The scan's size, from its JPEG's frame header (SOF0–SOF2).
    let bytes = [UInt8](scan)
    var at = 2
    var size: (width: Int, height: Int)?
    while at + 9 < bytes.count, size == nil {
      let marker = bytes[at + 1]
      let length = Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])
      if (0xC0...0xC2).contains(marker) {
        size = (Int(bytes[at + 7]) << 8 | Int(bytes[at + 8]), Int(bytes[at + 5]) << 8 | Int(bytes[at + 6]))
      }
      at += 2 + length
    }
    guard let size else {
      Issue.record("the scan's size is unread")
      return
    }
    let html = "<!doctype html><html><head><meta charset=\"utf-8\"><style>" + css + "</style>" + styles + #"""
      <style>body{margin:0}.artifact-view{width:100%;height:100vh}.artifact-viewer-container{height:calc(100vh - 40px);flex:none}</style><link rel="icon" href="data:,"></head><body><script type="application/json" id="manifest-size">[\#(size.width),\#(size.height)]</script><div class="artifact-view" data-canvas-shown="true" data-manifest-url="/manifest"><div class="artifact-viewer-container"><div class="artifact-markup-viewport"><div class="artifact-markup">
      """# + view + #"""
      </div></div><div class="artifact-object"><div class="frame-view" data-service-id="/scan"><div class="frame-viewport"><div class="frame-spinner"></div></div></div></div></div><footer><div class="artifact-overlay-toggle"><button>Overlay</button></div><div class="artifact-detach-toggle"><button class="button-view"><span class="button-icon">Detach</span></button></div></footer></div><script src="/loader.js"></script></body></html>
      """#
    var files: [String: FixtureServer.File] = [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/scan","w":\#(size.width),"h":\#(size.height),"imgs":["/scan.jpg"]}]}"#.utf8)),
      "/scan.jpg": .init(contentType: "image/jpeg", body: scan),
      "/gloss": .init(contentType: "text/html", body: Data(#"<div class="gloss-view"><p>A gloss.</p></div>"#.utf8)),
    ]
    for font in ["noto-serif.woff2", "noto-serif-italic.woff2", "noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-latin-ext.woff2", "noto-sans-other.woff2", "noto-sans-italic.woff2"] {
      files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: assets.appendingPathComponent("fonts/" + font)))
    }
    let server = try await FixtureServer(files: files)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: width, height: 900)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("document.fonts.ready.then(()=>new Promise(resolve=>setTimeout(resolve,700)))")
      // Side by side: every word of the edition, hovered, bands its zones;
      // a band's middle on the scan marks its word again (each of its
      // parts), and a broken word's either part bands both its zones and
      // marks the other part.
      if canvas != 2 {
        let words = try await page.evaluate(#"""
          (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),page=document.querySelector('.tei-page[data-active=true]');
            const place=w=>w.dataset.line+':'+w.dataset.word,o=document.querySelector('.artifact-object');
            const linked=new Set((page.dataset.wordZones||'').split(';').filter(Boolean).map(e=>e.split(' ')[0]));
            const words=[...page.querySelectorAll('.tei-word')].filter(w=>linked.has(place(w)));let paired=0,round=0,broken=0;
            const bands=()=>[...document.querySelectorAll('.frame-word')].filter(b=>!b.hidden);
            for(const word of words){word.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(5);const shown=bands();
              if(!shown.length)continue;paired++;
              const parts=words.filter(w=>place(w)===place(word));
              if(parts.length>1&&broken===0)broken=shown.length>=parts.length&&parts.filter(w=>w!==word).every(w=>w.dataset.corresponding==='true')?1:-1;
              if(round)continue;const b=shown[0].getBoundingClientRect();
              o.dispatchEvent(new MouseEvent('mousemove',{clientX:b.x+b.width/2,clientY:b.y+b.height/2,bubbles:true}));await wait(5);
              const marked=[...document.querySelectorAll('.tei-word[data-corresponding=true]')];
              round=marked.length>0&&marked.some(w=>w===word)?1:-1;
              o.dispatchEvent(new MouseEvent('mouseleave',{bubbles:true}));await wait(5)}
            return [linked.size,words.length,paired,round,broken]})()
          """#, as: [Int].self)
        print("canvas \(canvas) at \(width): \(words[2]) of \(words[1]) linked words (\(words[0]) places) band their zones")
        #expect(words[0] > 0 && words[1] >= words[0] && words[2] == words[1], "canvas \(canvas): \(words[1] - words[2]) of \(words[1]) linked words band no zone")
        #expect(words[3] == 1, "canvas \(canvas): the scan's word under the band does not mark the edition's")
        #expect(words[4] >= 0, "canvas \(canvas): a broken word's part does not band and mark the whole word")
        if let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] {
          // A word in the page's middle hovered: its band on the scan.
          _ = try await page.evaluate(#"""
            (async()=>{const words=[...document.querySelectorAll('.tei-page[data-active=true] .tei-word')];
              for(const word of words.slice(Math.floor(words.length/2)).concat(words)){word.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await new Promise(r=>setTimeout(r,5));
                const band=document.querySelector('.frame-word');if(band&&!band.hidden){word.dataset.corresponding='true';break}}return 1})()
            """#)
          try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("skeat-canvas-\(canvas)-words-\(width).png"))
        }
      }
      // A word's gloss covers the text pane exactly, never the image's
      // (user, 2026-10-14), stacked (440); side by side (1440), a wide
      // screen, it is a popover beside the word instead (user, 2026-11-01),
      // above or below it, on the screen, at least 320 wide and growing to
      // fit what it holds up to 320 tall (SheetView, user, 2026-11-01).
      if canvas == 5 {
        let gloss = try await page.evaluate(#"""
          (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),R=e=>e.getBoundingClientRect(),p=document.querySelector('.artifact-markup'),o=document.querySelector('.artifact-object');
            document.querySelector('.tei-view').dataset.gloss='/gloss';const before=R(o);
            const w=[...p.querySelectorAll('.tei-word')].find(w=>{const b=R(w),r=R(p);return b.top>r.top&&b.bottom<r.bottom&&b.left>r.left&&b.right<r.right});
            w.click();await wait(500);const s=R(document.querySelector('.gloss-sheet .sheet-panel')),q=R(p),a=R(o);
            const pop=document.querySelector('.gloss-sheet').dataset.placement==='popover';
            const wb=R(w),beside=s.top>=wb.bottom-1||s.bottom<=wb.top+1;
            const covers=pop?(innerWidth>=769&&beside&&s.width>=320&&s.height>0&&s.height<=320.5&&s.left>=0&&s.right<=innerWidth&&s.top>=0&&s.bottom<=innerHeight):(innerWidth<769&&Math.abs(s.left-q.left)<=1&&Math.abs(s.top-q.top)<=1&&Math.abs(s.width-q.width)<=1&&Math.abs(s.height-q.height)<=1);
            const apart=pop||s.right<=a.left+1||s.bottom<=a.top+1,still=Math.abs(a.left-before.left)<1&&Math.abs(a.top-before.top)<1&&Math.abs(a.width-before.width)<1&&Math.abs(a.height-before.height)<1;
            (document.activeElement||document.body).dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}));await wait(500);return JSON.stringify([covers,apart,still,[s.left,s.top,s.width,s.height],[q.left,q.top,q.width,q.height],[a.left,a.top,a.width,a.height]])})()
          """#, as: String.self)
        #expect(gloss.hasPrefix("[true,true,true"), "the gloss at \(width): a popover beside the word on a wide screen, else covers the text pane clear of the image; the image unmoved: \(gloss)")
        // A click on a word's band on the scan does what a click on the word
        // does (user, 2026-10-18): its gloss opens over the text pane, the
        // pane brought to the word first; a press that moved (a pan) opens
        // nothing.
        let band = try await page.evaluate(#"""
          (async()=>{const wait=ms=>new Promise(r=>setTimeout(r,ms)),R=e=>e.getBoundingClientRect(),o=document.querySelector('.artifact-object'),p=document.querySelector('.artifact-markup');
            document.querySelector('.tei-view').dataset.gloss='/gloss';
            const words=[...p.querySelectorAll('.tei-page[data-active=true] .tei-word')],word=words[Math.floor(words.length/2)];
            word.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(100);
            const band=[...document.querySelectorAll('.frame-word')].find(b=>!b.hidden);if(!band)return 'noband';
            const b=R(band),x=b.x+b.width/2,y=b.y+b.height/2;
            o.dispatchEvent(new MouseEvent('mouseleave',{bubbles:true}));
            // The pointer off the word before its hover's preview opens (a wide screen's gloss, GlossSheetView.hoverDelay):
            // what opens after the pan is the pan's alone.
            o.dispatchEvent(new MouseEvent('mouseover',{bubbles:true}));await wait(50);p.scrollTop=0;p.scrollLeft=0;await wait(50);
            const press=(down,up)=>{o.dispatchEvent(new MouseEvent('mousedown',{clientX:down[0],clientY:down[1],bubbles:true}));o.dispatchEvent(new MouseEvent('mouseup',{clientX:up[0],clientY:up[1],bubbles:true}));o.dispatchEvent(new MouseEvent('click',{clientX:up[0],clientY:up[1],bubbles:true}))};
            press([x,y],[x+20,y]);await wait(500);const open=()=>[...document.querySelectorAll('.gloss-sheet .sheet-panel')].some(e=>R(e).width>0),panned=!open();
            o.dispatchEvent(new MouseEvent('mouseleave',{bubbles:true}));press([x,y],[x,y]);await wait(600);
            const w=R(word),q=R(p);
            const opened=open(),shown=w.bottom>q.top&&w.top<q.bottom&&w.right>q.left&&w.left<q.right;
            (document.activeElement||document.body).dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}));await wait(500);
            return JSON.stringify([panned,opened,shown])})()
          """#, as: String.self)
        #expect(band == "[true,true,true]", "a click on a word's band at \(width): a pan opens nothing, a click opens its gloss, the pane at the word: \(band)")
      }
      try await page.evaluate("document.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:'true'}))")
      // At rest: the motion and the panes' move done.
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,1200))")
      let read = "(()=>{" + Self.drawnScript + "})()"
      let scene = try await page.evaluate(read, as: Scene.self)
      if let directory = ProcessInfo.processInfo.environment["GNORIUM_SCREENSHOT_DIR"] {
        try await page.screenshot(to: URL(fileURLWithPath: directory).appendingPathComponent("skeat-canvas-\(canvas)-structure-\(width).png"))
      }
      print("canvas \(canvas) at \(width): \(scene.drawn)")
      // The model's structure image judges the canvas alike (gnorium-python
      // `test_structure_skeat`): both held to the same counts.
      let shared = try JSONDecoder().decode(
        [String: [String: [String: Int]]].self, from: Data(contentsOf: skeat.appendingPathComponent("structure.json")))
      #expect(scene.drawn == shared[String(canvas)], "canvas \(canvas): drawn \(scene.drawn), the image's \(shared[String(canvas)] ?? [:])")
      // A page whose only lines are the copy's (a provenance stamp) draws
      // the scan's alone: copy evidence never joins the edition (user,
      // 2026-10-26).
      #expect(!scene.drawn.values.allSatisfy { $0.isEmpty }, "canvas \(canvas): no structure drawn")
      // Zoomed to twice the fit about the page's middle: the registration
      // holds, the scene as it was.
      _ = try await page.evaluate(#"""
        (async()=>{const p=document.querySelector('.artifact-markup'),l=document.querySelector('.tei-page[data-active=true] [data-layer=rendering]'),b=p.getBoundingClientRect(),fit=Number(l.dataset.zoom);
          for(let i=0;i<80&&Number(l.dataset.zoom)<2*fit;i++){p.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:b.x+b.width/2,clientY:b.y+b.height/2,bubbles:true,cancelable:true}));await new Promise(r=>setTimeout(r,16))}
          await new Promise(r=>setTimeout(r,300));return Number(l.dataset.zoom)/fit})()
        """#, as: Double.self)
      let twice = try await page.evaluate(read, as: Scene.self)
      #expect(twice.drawn == scene.drawn)
      let held = twice.blocks.count == scene.blocks.count
        && zip(twice.blocks, scene.blocks).allSatisfy { a, b in a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= Self.landing } }
      #expect(held, "canvas \(canvas) at twice the fit: the scan's blocks \(twice.blocks), at the fit \(scene.blocks)")
      try await page.expectNoErrors()
    }
  }

  /// Turning pages while Overlay is on (e.g. zoomed on page 1 -> Overlay ON ->
  /// page 2 -> Overlay OFF), or toggling Overlay back ON mid-exit and then OFF,
  /// must leave the active page cleanly fitted and centered in the left pane
  /// with no leftover overlay `transform`, `data-overlay-registered="true"`, or
  /// inherited scroll/zoom from the previous page.
  @Test
  func overlayOffAfterPageTurnAndMidExitReentryRestoresCleanLayout() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try ["layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css"].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")
    let lines = (1...30).map { #"<span class="tei-line">Line \#($0) of the witness page.</span>"# }.joined()
    let page1 = #"<div class="tei-page" data-service-id="/p1" data-active="true" data-has-markup="true" data-text-block="300,240 700,248 694,700 294,692"><div class="tei-page-text" data-layer="rendering" data-type-area="true" style="--tei-type-area-measure: 30; --tei-type-area-height: 40; --tei-type-area-margin: 5; --tei-page-width: 0; --tei-page-height: 0"><div class="tei-text-block">"# + lines + "</div></div></div>"
    let page2 = #"<div class="tei-page" data-service-id="/p2" data-active="false" data-has-markup="true" data-text-block="339,173 664,180 653,782 327,775"><div class="tei-page-text" data-layer="rendering" data-type-area="true" style="--tei-type-area-measure: 26.45; --tei-type-area-height: 47.83; --tei-type-area-head: 7.28; --tei-type-area-foot: 11.09; --tei-type-area-left: 12.73; --tei-type-area-right: 9.08; --tei-page-width: 0; --tei-page-height: 0"><div class="tei-text-block">"# + lines + "</div></div></div>"
    let html = "<!doctype html><html><head><meta charset=\"utf-8\"><style>" + css + #"""
      body{margin:0}.artifact-view{width:100%;height:600px}.artifact-viewer-container{height:560px;flex:none}.tei-line{display:block;font-family:serif!important;white-space:nowrap}</style><link rel="icon" href="data:,"></head><body><div class="artifact-view" data-canvas-shown="true" data-manifest-url="/manifest"><div class="artifact-viewer-container"><div class="artifact-markup-viewport"><div class="artifact-markup"><div class="tei-view">
      """# + page1 + page2 + #"""
      </div></div></div><div class="artifact-object"><div class="frame-view" data-service-id="/p1"><div class="frame-viewport"><div class="frame-spinner"></div></div></div></div></div><footer><div class="artifact-overlay-toggle"><button>Overlay</button></div><div class="artifact-detach-toggle"><button class="button-view"><span class="button-icon">Detach</span></button></div></footer></div><script src="/loader.js"></script></body></html>
      """#
    let manifest = #"{"canvases":[{"id":"/p1","w":4800,"h":6400,"imgs":["/scan.svg"]},{"id":"/p2","w":6922,"h":6632,"imgs":["/scan2.svg"]}]}"#
    var files: [String: FixtureServer.File] = [
      "/": .init(contentType: "text/html", body: Data(html.utf8)),
      "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
      "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
      "/manifest": .init(contentType: "application/json", body: Data(manifest.utf8)),
      "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="4800" height="6400"/>"#.utf8)),
      "/scan2.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="6922" height="6632"/>"#.utf8)),
    ]
    for font in ["noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-latin-ext.woff2", "noto-sans-other.woff2", "noto-sans-italic.woff2", "noto-serif.woff2", "noto-serif-italic.woff2"] {
      files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: assets.appendingPathComponent("fonts/" + font)))
    }
    let sheets = assets.appendingPathComponent("style-sheets")
    for name in try FileManager.default.contentsOfDirectory(atPath: sheets.path)
    where name.hasSuffix(".css") || name.hasSuffix(".json") {
      files["/style-sheets/\(name)"] = .init(
        contentType: name.hasSuffix(".css") ? "text/css" : "application/json",
        body: try Data(contentsOf: sheets.appendingPathComponent(name)))
    }
    let server = try await FixtureServer(files: files)
    defer { server.stop() }
    let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
    try await withPage(.chrome, config, viewport: .init(width: 1440, height: 600)) { page in
      try await page.goto("/")
      try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
      try await page.evaluate("new Promise(resolve=>setTimeout(resolve,700))")
      let result = try await page.evaluate(#"""
        (async()=>{
          const wait=ms=>new Promise(r=>setTimeout(r,ms)),r=document.querySelector('.artifact-view');
          const pane=r.querySelector('.artifact-markup');
          const toggle=on=>r.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:on?'true':'false'}));
          const pb=pane.getBoundingClientRect();
          // 1. Zoom IN on page 1, turn Overlay ON, navigate to page 2 while Overlay is ON, then turn Overlay OFF.
          for(let i=0;i<8;i++){pane.dispatchEvent(new WheelEvent('wheel',{deltaY:-40,clientX:pb.x+pb.width/2,clientY:pb.y+pb.height/2,bubbles:true,cancelable:true}));await wait(25)}
          await wait(150);
          toggle(true);await wait(700);
          r.dispatchEvent(new CustomEvent('artifact-show-canvas',{detail:'1'}));await wait(300);
          toggle(false);await wait(900);
          const p2=r.querySelector('.tei-page[data-active=true]');
          const sb2=p2.querySelector('[data-page-scale=true]');
          const l2=p2.querySelector('[data-layer=rendering]');
          const p2Box=pane.getBoundingClientRect(),l2Box=l2.getBoundingClientRect();
          const pageTurnClean=p2.dataset.serviceId==='/p2'
            &&r.dataset.overlayActive==='false'
            &&r.dataset.overlayRegistered==='false'
            &&!sb2.style.transform
            &&pane.scrollLeft===0&&pane.scrollTop===0
            &&l2Box.left>=p2Box.left-1&&l2Box.right<=p2Box.right+1
            &&l2Box.width<=p2Box.width+1&&l2Box.height<=p2Box.height+1;
          // 2. Rapid OFF -> ON mid-exit -> OFF on page 2 keeps page 2 cleanly centered with no leftover transform.
          const fitBox=l2.getBoundingClientRect();
          toggle(true);await wait(700);
          toggle(false);await wait(100);
          toggle(true);await wait(700);
          toggle(false);await wait(900);
          const afterBox=l2.getBoundingClientRect();
          const reentryClean=r.dataset.overlayActive==='false'
            &&r.dataset.overlayRegistered==='false'
            &&!sb2.style.transform
            &&Math.abs(afterBox.left-fitBox.left)<=2&&Math.abs(afterBox.width-fitBox.width)<=2;
          return [pageTurnClean,reentryClean];
        })()
        """#, as: [Bool].self)
      #expect(result[0], "Overlay OFF after turning to page 2 while Overlay was ON must land cleanly at page 2's fit")
      #expect(result[1], "Rapid Overlay OFF -> ON mid-exit -> OFF must preserve pre-overlay layout with no stuck transform")
      try await page.expectNoErrors()
    }
  }

  /// A `<gap/>`-only line (`<lb facs="#z-L1"/><fw type="header"><gap reason="cut"/></fw>`,
  /// e.g. Hamlet Q1 p. 4, 18, 56) carries its scan zone on `.tei-line-gap[data-zone]` so Overlay
  /// suppresses its scan row instead of flagging it red/missing; and an unwrapped main-flow
  /// `<note type="binding">` filed under `subtype="marginalia"` (Hamlet Q1 p. 81 Spine) promotes
  /// its measured block into `scanMain` so Overlay pairs it cleanly (`within: 1, extra: 0, missing: 0`).
  @Test
  func gapOnlyHeaderSuppressedAndBindingNotePaired() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let assets = root.appendingPathComponent("gnorium-web/Public")
    let css = try [
      "layout-view.css", "tei-view.css", "artifact-view.css", "frame-view.css", "tooltip-view.css",
    ].map {
      try String(contentsOf: assets.appendingPathComponent("style-sheets/" + $0), encoding: .utf8)
    }.joined(separator: "\n")

    let gapHeaderTEI = #"""
      <TEI xmlns="http://www.tei-c.org/ns/1.0">
        <teiHeader><encodingDesc><tagsDecl>
          <rendition xml:id="text-block" scheme="css" selector="text">font-size:20px;inline-size:28em;block-size:20em;margin:4em;max-inline-size:32em</rendition>
          <rendition xml:id="size-1" scheme="css">font-size:1rem</rendition>
          <rendition xml:id="leading-1" scheme="css">line-height:1.3rem</rendition>
        </tagsDecl></encodingDesc></teiHeader>
        <facsimile><surface n="p. 4" ulx="0" uly="0" lrx="1000" lry="1000">
          <graphic url="https://example.org/iiif/2/scan/full/max/0/default.jpg" width="1000px" height="1000px"/>
          <zone xml:id="z-L1" ulx="420" uly="174" lrx="580" lry="194"/>
          <zone xml:id="z-L2" ulx="200" uly="200" lrx="760" lry="226"/>
          <zone xml:id="z-L3" ulx="200" uly="226" lrx="740" lry="252"/>
          <zone xml:id="textblock" type="textblock" points="200,200 800,200 800,600 200,600" style="font-size:20px"/>
          <zone type="block" subtype="main" points="200,174 800,174 800,600 200,600"/>
          <zone type="line" points="420,174 580,174 580,194 420,194"/>
          <zone type="line" points="200,200 760,200 760,226 200,226"/>
          <zone type="line" points="200,226 740,226 740,252 200,252"/>
          <zone type="leaf" points="0,0 1000,0 1000,1000 0,1000"/>
        </surface></facsimile>
        <text><body>
          <pb n="p. 4" facs="https://example.org/iiif/2/scan/full/max/0/default.jpg"/>
          <lb facs="#z-L1"/>
          <fw type="header" rend="align(center)"><gap extent="1" reason="cut" unit="lines"/></fw>
          <ab rendition="#size-1 #leading-1"><lb facs="#z-L2"/>Therefore I haue intreated him a long with vs<lb facs="#z-L3"/>To watch the minutes of this night</ab>
        </body></text>
      </TEI>
      """#

    let spineBindingTEI = #"""
      <TEI xmlns="http://www.tei-c.org/ns/1.0">
        <teiHeader><encodingDesc><tagsDecl>
          <rendition xml:id="text-block" scheme="css" selector="text">font-size:20px;inline-size:28em;block-size:10em;margin:4em;max-inline-size:32em</rendition>
          <rendition xml:id="size-1" scheme="css">font-size:1rem</rendition>
          <rendition xml:id="leading-1" scheme="css">line-height:1.3rem</rendition>
        </tagsDecl></encodingDesc></teiHeader>
        <facsimile><surface n="Spine" ulx="0" uly="0" lrx="1000" lry="1000">
          <graphic url="https://example.org/iiif/2/scan/full/max/0/default.jpg" width="1000px" height="1000px"/>
          <zone xml:id="z-L1" ulx="220" uly="220" lrx="760" lry="260"/>
          <zone xml:id="textblock" type="textblock" points="200,200 800,200 800,360 200,360" style="font-size:20px"/>
          <zone type="block" subtype="marginalia" points="200,200 800,200 800,360 200,360"/>
          <zone type="line" points="220,220 760,220 760,260 220,260"/>
          <zone type="leaf" points="0,0 1000,0 1000,1000 0,1000"/>
        </surface></facsimile>
        <text><body>
          <pb n="Spine" facs="https://example.org/iiif/2/scan/full/max/0/default.jpg"/>
          <lb facs="#z-L1"/>
          <note type="binding" subtype="copy">HAMLET — SHAKESPEARE — 1603</note>
        </body></text>
      </TEI>
      """#

    func checkPreview(
      _ document: String,
      verify: @escaping @Sendable (Bool, Scene) -> Void
    ) async throws {
      var request = URLRequest(url: gnorium.baseURL.appendingPathComponent("testaments/tei-preview"))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: ["tei": document, "words": false])
      let preview = String(decoding: try await URLSession.shared.data(for: request).0, as: UTF8.self)
      guard let open = preview.range(of: "<body>"), let close = preview.range(of: "</body>", options: .backwards) else {
        Issue.record("the TEI preview has no body")
        return
      }
      let styles = preview[..<open.lowerBound].matches(of: #/<style[^>]*>[\s\S]*?<\/style>/#).map { String($0.output) }.joined()
      let view = String(preview[open.upperBound..<close.lowerBound]).replacing(#/data-service-id="[^"]*"/#, with: #"data-service-id="/scan""#)
      let html = "<!doctype html><html><head><meta charset=\"utf-8\"><style>" + css + "</style>" + styles + #"""
        <style>body{margin:0}.artifact-view{width:100%;height:700px}.artifact-viewer-container{height:660px;flex:none}</style><link rel="icon" href="data:,"></head><body><script type="application/json" id="manifest-size">[1000,1000]</script><div class="artifact-view" data-canvas-shown="true" data-manifest-url="/manifest"><div class="artifact-viewer-container"><div class="artifact-markup-viewport"><div class="artifact-markup">
        """# + view + #"""
        </div></div><div class="artifact-object"><div class="frame-view" data-service-id="/scan"><div class="frame-viewport"><div class="frame-spinner"></div></div></div></div></div><footer><div class="artifact-overlay-toggle"><button>Overlay</button></div><div class="artifact-detach-toggle"><button class="button-view"><span class="button-icon">Detach</span></button></div></footer></div><script src="/loader.js"></script></body></html>
        """#
      var files: [String: FixtureServer.File] = [
        "/": .init(contentType: "text/html", body: Data(html.utf8)),
        "/loader.js": .init(contentType: "text/javascript", body: try Data(contentsOf: assets.appendingPathComponent("loader.js"))),
        "/client.wasm": .init(contentType: "application/wasm", body: try Data(contentsOf: assets.appendingPathComponent("client.wasm"))),
        "/manifest": .init(contentType: "application/json", body: Data(#"{"canvases":[{"id":"/scan","w":1000,"h":1000,"imgs":["/scan.svg"]}]}"#.utf8)),
        "/scan.svg": .init(contentType: "image/svg+xml", body: Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1000"/>"#.utf8)),
      ]
      for font in ["noto-serif.woff2", "noto-serif-italic.woff2", "noto-sans.woff2", "noto-sans-latin.woff2", "noto-sans-latin-ext.woff2", "noto-sans-other.woff2", "noto-sans-italic.woff2"] {
        files["/fonts/" + font] = .init(contentType: "font/woff2", body: try Data(contentsOf: assets.appendingPathComponent("fonts/" + font)))
      }
      let server = try await FixtureServer(files: files)
      defer { server.stop() }
      let config = BrowserTestConfiguration(baseURL: URL(string: server.baseURL)!, engines: [.chrome], defaultTimeout: .seconds(30))
      try await withPage(.chrome, config, viewport: .init(width: 1280, height: 700)) { page in
        try await page.goto("/")
        try await expect(page.locator("html")).toHaveAttribute("data-wasm-status", "started")
        try await page.evaluate("document.fonts.ready.then(()=>new Promise(resolve=>setTimeout(resolve,400)))")
        let hasGapZone = try await page.evaluate("!!document.querySelector('.tei-line-gap[data-zone]')", as: Bool.self)
        try await page.evaluate("document.querySelector('.artifact-overlay-toggle').dispatchEvent(new CustomEvent('toggle-button-update',{detail:'true'}))")
        try await page.evaluate("new Promise(resolve=>setTimeout(resolve,900))")
        let scene = try await page.evaluate("(()=>{" + Self.drawnScript + "})()", as: Scene.self)
        try await page.expectNoErrors()
        verify(hasGapZone, scene)
      }
    }

    try await checkPreview(gapHeaderTEI) { hasGapZone, scene in
      #expect(hasGapZone, "gap-only header must emit .tei-line-gap[data-zone]")
      #expect((scene.drawn["scan"]?["missing"] ?? 0) == 0, "gap-only header scan row must not be flagged missing: \(scene.drawn)")
      #expect((scene.drawn["edition"]?["within"] ?? 0) + (scene.drawn["edition"]?["off"] ?? 0) == 2, "both body lines must pair cleanly: \(scene.drawn)")
    }

    try await checkPreview(spineBindingTEI) { _, scene in
      #expect((scene.drawn["edition"]?["extra"] ?? 0) == 0, "Spine binding note must not be flagged extra: \(scene.drawn)")
      #expect((scene.drawn["scan"]?["missing"] ?? 0) == 0, "Spine binding note scan row must not be flagged missing: \(scene.drawn)")
      #expect((scene.drawn["edition"]?["within"] ?? 0) + (scene.drawn["edition"]?["off"] ?? 0) == 1, "Spine binding note must pair its single row: \(scene.drawn)")
    }
  }

  /// How far the scan's laid structure may land from the edition's ink: the
  /// measurement's precision, two pixels (gnorium-python
  /// `type_scale.PIXELS`).
  static let landing = 2.0
}
