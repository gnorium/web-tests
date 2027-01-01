// The page-side half of locators: resolving a locator's steps to elements,
// the actionability checks an action waits on, and the reads assertions
// retry. One script for every engine, since both protocols can evaluate an
// expression; it is sent whole with each call rather than installed, so a
// navigation can never leave a stale copy behind.

enum InjectedScript {
  /// An expression that runs `operation` with `arguments` (JSON) and
  /// evaluates to its result.
  static func call(_ operation: String, _ arguments: JSONValue...) -> String {
    let list = arguments.map(\.jsonText).joined(separator: ", ")
    return "(async () => { const WT = (\(source))(); return await WT.\(operation)(\(list)); })()"
  }

  static let source = #"""
    () => {
      const norm = (s) => String(s == null ? '' : s).replace(/[\s​]+/g, ' ').trim();
      const matchText = (actual, expected, exact) => {
        const a = norm(actual);
        const e = norm(expected);
        return exact ? a === e : a.toLowerCase().includes(e.toLowerCase());
      };

      // Visible: laid out with a non-empty box, not visibility: hidden.
      const isVisible = (el) => {
        if (!el || !el.isConnected) return false;
        const style = getComputedStyle(el);
        if (style.display === 'contents') {
          for (const child of el.children) if (isVisible(child)) return true;
          return false;
        }
        if (typeof el.checkVisibility === 'function' && !el.checkVisibility()) return false;
        if (style.visibility !== 'visible') return false;
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
      };
      const hiddenReason = (el) => {
        const style = getComputedStyle(el);
        if (style.display === 'none') return 'display: none';
        for (let a = el.parentElement; a; a = a.parentElement) {
          if (getComputedStyle(a).display === 'none') return 'inside ' + describe(a) + ' which is display: none';
        }
        if (style.visibility !== 'visible') return 'visibility: ' + style.visibility;
        const rect = el.getBoundingClientRect();
        if (rect.width === 0 || rect.height === 0) return 'its box is ' + Math.round(rect.width) + '×' + Math.round(rect.height);
        return 'not rendered';
      };
      const parentOrHost = (node) => {
        if (!node) return null;
        if (node.parentElement) return node.parentElement;
        const root = node.getRootNode && node.getRootNode();
        return root && root.host ? root.host : null;
      };
      const deepHit = (x, y) => {
        let hit = document.elementFromPoint(x, y);
        while (hit && hit.shadowRoot) {
          const inner = hit.shadowRoot.elementFromPoint(x, y);
          if (!inner || inner === hit) break;
          hit = inner;
        }
        return hit;
      };
      const getActiveModals = () => {
        const modals = [];
        try {
          for (const d of document.querySelectorAll('dialog:modal')) modals.push(d);
        } catch (e) {}
        return modals;
      };
      const getActiveModal = (modals) => {
        const list = modals != null ? modals : getActiveModals();
        if (list.length <= 1) return list[0] || null;
        const closestModal = (node) => {
          for (let cur = node; cur; cur = parentOrHost(cur)) {
            if (list.includes(cur)) return cur;
          }
          return null;
        };
        const hitModals = [];
        for (const m of list) {
          const r = m.getBoundingClientRect();
          if (r.width <= 0 || r.height <= 0) continue;
          const x = Math.min(Math.max(r.left + r.width / 2, 0), Math.max(0, innerWidth - 1));
          const y = Math.min(Math.max(r.top + r.height / 2, 0), Math.max(0, innerHeight - 1));
          const hit = deepHit(x, y);
          const hitModal = hit ? closestModal(hit) : null;
          if (hitModal && !hitModals.includes(hitModal)) hitModals.push(hitModal);
        }
        if (hitModals.length === 1) return hitModals[0];
        const pool = hitModals.length > 0 ? hitModals : list;
        const leafModals = pool.filter((m) => !pool.some((other) => other !== m && m.contains(other)));
        return leafModals[leafModals.length - 1] || pool[pool.length - 1];
      };
      const isInert = (el, activeModal) => {
        for (let cur = el; cur; cur = parentOrHost(cur)) {
          if (cur.nodeType === 1 && (cur.inert === true || cur.hasAttribute('inert'))) return true;
        }
        const topModal = activeModal === undefined ? getActiveModal() : activeModal;
        if (topModal) {
          for (let cur = el; cur; cur = parentOrHost(cur)) {
            if (cur === topModal) return false;
          }
          return true;
        }
        return false;
      };
      const isHiddenFromAccessibilityTree = (el) => {
        for (let a = el; a; a = parentOrHost(a)) {
          if (a.nodeType === 1 && a.getAttribute('aria-hidden') === 'true') return true;
        }
        const style = getComputedStyle(el);
        if (style.display === 'contents') {
          if (style.visibility !== 'visible') return true;
          for (let a = parentOrHost(el); a; a = parentOrHost(a)) {
            if (a.nodeType === 1 && getComputedStyle(a).display === 'none') return true;
          }
          return false;
        }
        if (typeof el.checkVisibility === 'function') return !el.checkVisibility({ visibilityProperty: true });
        return style.display === 'none' || style.visibility !== 'visible';
      };
      // Hidden from assistive technology or inert: what accessibility-oriented
      // queries (getByRole, getByLabel) exclude.
      const isAriaHidden = (el, activeModal) => {
        if (isHiddenFromAccessibilityTree(el)) return true;
        return isInert(el, activeModal);
      };

      const describe = (el) => {
        if (!el || el.nodeType !== 1) return String(el);
        let s = '<' + el.localName;
        if (el.id) s += ' id="' + el.id + '"';
        const cls = el.getAttribute('class');
        if (cls) s += ' class="' + (cls.length > 60 ? cls.slice(0, 60) + '…' : cls) + '"';
        for (const name of ['role', 'name', 'type', 'href', 'aria-label']) {
          const v = el.getAttribute(name);
          if (v) s += ' ' + name + '="' + (v.length > 40 ? v.slice(0, 40) + '…' : v) + '"';
        }
        s += '>';
        const text = norm(el.textContent);
        if (text) s += text.length > 40 ? text.slice(0, 40) + '…' : text;
        return s;
      };

      // MARK: Roles and names

      const hasName = (el) => el.hasAttribute('aria-label') || el.hasAttribute('aria-labelledby') || el.hasAttribute('title');
      const roleOf = (el) => {
        const explicit = (el.getAttribute('role') || '').trim().split(/\s+/)[0];
        if (explicit) return explicit;
        const tag = el.localName;
        switch (tag) {
          case 'a': case 'area': return el.hasAttribute('href') ? 'link' : null;
          case 'button': return 'button';
          case 'summary': return 'button';
          case 'input': {
            const type = (el.type || 'text').toLowerCase();
            if (['button', 'submit', 'reset', 'image'].includes(type)) return 'button';
            if (type === 'checkbox') return 'checkbox';
            if (type === 'radio') return 'radio';
            if (type === 'range') return 'slider';
            if (type === 'number') return 'spinbutton';
            if (type === 'search') return el.list ? 'combobox' : 'searchbox';
            if (['text', 'tel', 'url', 'email'].includes(type)) return el.list ? 'combobox' : 'textbox';
            // password, file, color, date, datetime-local, month, time, week,
            // hidden: HTML-ARIA defines no corresponding ARIA role.
            return null;
          }
          case 'textarea': return 'textbox';
          case 'select': return el.multiple || el.size > 1 ? 'listbox' : 'combobox';
          case 'option': return 'option';
          case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return 'heading';
          case 'img': return el.getAttribute('alt') === '' ? 'presentation' : 'img';
          case 'nav': return 'navigation';
          case 'main': return 'main';
          case 'aside': return 'complementary';
          case 'header': return el.closest('article, aside, main, nav, section') ? null : 'banner';
          case 'footer': return el.closest('article, aside, main, nav, section') ? null : 'contentinfo';
          case 'section': return hasName(el) ? 'region' : null;
          case 'form': return hasName(el) ? 'form' : null;
          case 'ul': case 'ol': case 'menu': return 'list';
          case 'li': return 'listitem';
          case 'table': return 'table';
          case 'tr': return 'row';
          case 'td': return 'cell';
          case 'th': return el.getAttribute('scope') === 'row' ? 'rowheader' : 'columnheader';
          case 'dialog': return 'dialog';
          case 'hr': return 'separator';
          case 'article': return 'article';
          case 'fieldset': case 'details': return 'group';
          case 'progress': return 'progressbar';
          case 'output': return 'status';
        }
        return null;
      };
      const nameFromContent = new Set(['button', 'link', 'heading', 'cell', 'columnheader', 'rowheader', 'option', 'tab',
        'menuitem', 'menuitemcheckbox', 'menuitemradio', 'treeitem', 'checkbox', 'radio', 'switch', 'tooltip', 'row', 'gridcell']);
      const textOf = (el, includeHidden, skip) => {
        let out = '';
        for (const node of el.childNodes) {
          if (node.nodeType === 3) { out += node.textContent; continue; }
          if (node.nodeType !== 1 || node === skip) continue;
          const tag = node.localName;
          if (['script', 'style', 'template', 'noscript'].includes(tag)) continue;
          if (!includeHidden && isHiddenFromAccessibilityTree(node)) continue;
          if (node.hasAttribute('aria-label')) { out += ' ' + node.getAttribute('aria-label') + ' '; continue; }
          if (tag === 'img') { out += ' ' + (node.getAttribute('alt') || '') + ' '; continue; }
          const inline = getComputedStyle(node).display.startsWith('inline');
          const inner = textOf(node, includeHidden, skip);
          out += inline ? inner : ' ' + inner + ' ';
        }
        return out;
      };
      const labelledBy = (el) => {
        const ids = el.getAttribute('aria-labelledby');
        if (!ids) return '';
        return norm(ids.split(/\s+/).map((id) => document.getElementById(id)).filter(Boolean).map((e) => textOf(e, true)).join(' '));
      };
      const captionText = (el) => {
        if (isHiddenFromAccessibilityTree(el)) return '';
        const byIds = labelledBy(el);
        if (byIds) return byIds;
        const aria = norm(el.getAttribute('aria-label'));
        if (aria) return aria;
        return norm(textOf(el, false));
      };
      const nameOf = (el) => {
        const byIds = labelledBy(el);
        if (byIds) return byIds;
        const aria = norm(el.getAttribute('aria-label'));
        if (aria) return aria;
        const tag = el.localName;
        if (tag === 'input' || tag === 'textarea' || tag === 'select') {
          const type = (el.getAttribute('type') || '').toLowerCase();
          if (['button', 'submit', 'reset'].includes(type)) return norm(el.value || (type === 'submit' ? 'Submit' : type === 'reset' ? 'Reset' : ''));
          if (type === 'image') return norm(el.getAttribute('alt') || el.value || 'Submit');
          if (el.labels && el.labels.length) return norm([...el.labels].map((l) => textOf(l, true, el)).join(' '));
          return norm(el.getAttribute('title') || el.getAttribute('placeholder') || '');
        }
        if (tag === 'img') return norm(el.getAttribute('alt') || el.getAttribute('title') || '');
        if (tag === 'fieldset') {
          for (const child of el.children) {
            if (child.localName === 'legend') {
              const text = captionText(child);
              if (text) return text;
              break;
            }
          }
        }
        if (tag === 'table') {
          for (const child of el.children) {
            if (child.localName === 'caption') {
              const text = captionText(child);
              if (text) return text;
              break;
            }
          }
        }
        if (nameFromContent.has(roleOf(el))) {
          const text = norm(textOf(el, false));
          if (text) return text;
        }
        return norm(el.getAttribute('title') || '');
      };
      const labelOf = (el) => {
        const byIds = labelledBy(el);
        if (byIds) return byIds;
        const aria = norm(el.getAttribute('aria-label'));
        if (aria) return aria;
        if (el.labels && el.labels.length) return norm([...el.labels].map((l) => textOf(l, true, el)).join(' '));
        return '';
      };

      // MARK: Resolving

      const skipTags = new Set(['script', 'style', 'template', 'head', 'noscript', 'title']);
      const byText = (root, text, exact) => {
        const out = [];
        const walk = (el) => {
          if (!el || !el.children) return false;
          let found = false;
          for (const child of el.children) {
            if (skipTags.has(child.localName)) continue;
            if (walk(child)) found = true;
          }
          if (!found && el !== root && el.nodeType === 1 && matchText(el.textContent, text, exact)) {
            out.push(el);
            return true;
          }
          return found;
        };
        walk(root === document ? document.documentElement : root);
        return out;
      };
      const all = (root) => root.querySelectorAll('*');
      const inOrder = (elements) => {
        const unique = [...new Set(elements)];
        return unique.sort((a, b) => a === b ? 0 : (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
      };
      const resolve = (steps) => {
        let current = [document];
        for (const step of steps) {
          let next = [];
          switch (step.kind) {
            case 'css':
              for (const root of current) next.push(...root.querySelectorAll(step.selector));
              break;
            case 'role': {
              const activeModal = getActiveModal();
              for (const root of current) {
                for (const el of all(root)) {
                  if (roleOf(el) !== step.role || isAriaHidden(el, activeModal)) continue;
                  if (step.name != null && !matchText(nameOf(el), step.name, step.exact)) continue;
                  next.push(el);
                }
              }
              break;
            }
            case 'text':
              for (const root of current) next.push(...byText(root, step.text, step.exact));
              break;
            case 'label': {
              const activeModal = getActiveModal();
              for (const root of current) {
                for (const el of all(root)) {
                  if (isAriaHidden(el, activeModal)) continue;
                  const label = labelOf(el);
                  if (label && matchText(label, step.text, step.exact)) next.push(el);
                }
              }
              break;
            }
            case 'hasText':
              next = current.filter((el) => el !== document && matchText(el.textContent, step.text, step.exact));
              break;
            case 'visible':
              next = current.filter((el) => el !== document && isVisible(el) === step.visible);
              break;
            case 'nth': {
              const elements = current.filter((el) => el !== document);
              const index = step.index < 0 ? elements.length + step.index : step.index;
              next = index >= 0 && index < elements.length ? [elements[index]] : [];
              break;
            }
          }
          current = current.length > 1 ? inOrder(next) : [...new Set(next)];
        }
        return current.filter((el) => el !== document);
      };

      // MARK: Actionability

      const frame = () => new Promise((resolve) => {
        let done = false;
        requestAnimationFrame(() => { done = true; resolve(); });
        // A page with no frames coming (hidden, throttled) still settles.
        setTimeout(() => { if (!done) resolve(); }, 100);
      });
      const box = (el) => {
        const rects = el.getClientRects();
        let r = null;
        for (const rect of rects) {
          if (rect.width > 0 && rect.height > 0) {
            r = rect;
            break;
          }
        }
        if (!r) r = el.getBoundingClientRect();
        return { x: r.left, y: r.top, width: r.width, height: r.height };
      };
      const sameBox = (a, b) => a.x === b.x && a.y === b.y && a.width === b.width && a.height === b.height;
      const isDisabled = (el) => {
        if (typeof el.matches === 'function') {
          try { if (el.matches(':disabled')) return true; } catch (e) {}
        }
        for (let a = el; a; a = parentOrHost(a)) {
          if (a.nodeType === 1 && a.getAttribute('aria-disabled') === 'true') return true;
        }
        return false;
      };
      const nonFillableDetail = (el) => {
        if (el.localName === 'select') {
          return describe(el) + ' is a <select> element, which cannot be filled; use selectOption instead';
        }
        if (el.localName === 'input' && ['checkbox', 'radio', 'file', 'submit', 'button', 'reset', 'image', 'range', 'color'].includes(el.type)) {
          return describe(el) + ' is an input of type ' + el.type + ', which cannot be filled';
        }
        return null;
      };
      const isEditable = (el) => {
        if (isDisabled(el) || isInert(el)) return false;
        if (['input', 'textarea'].includes(el.localName)) return !el.readOnly;
        return el.isContentEditable;
      };
      const deepActiveElement = () => {
        let active = document.activeElement;
        while (active && active.shadowRoot && active.shadowRoot.activeElement) {
          active = active.shadowRoot.activeElement;
        }
        return active;
      };
      const isFocused = (el) => {
        if (!el || !el.isConnected) return false;
        return document.activeElement === el || deepActiveElement() === el;
      };
      const isPotentiallyFocusable = (el) => {
        if (typeof el.focus !== 'function') return false;
        if (el.isContentEditable) return true;
        if (el.hasAttribute('tabindex')) {
          const raw = el.getAttribute('tabindex').trim();
          if (/^[+-]?\d+$/.test(raw)) return true;
        }
        return el.tabIndex >= 0;
      };
      const single = (steps) => {
        const elements = resolve(steps);
        if (elements.length === 0) return { error: { status: 'notAttached', detail: 'no element matches' } };
        if (elements.length > 1) {
          return { error: { status: 'notUnique', detail: 'it matches ' + elements.length + ' elements: ' +
            elements.slice(0, 5).map(describe).join(', ') + (elements.length > 5 ? ', …' : '') } };
        }
        return { element: elements[0] };
      };

      const actionPoint = async (steps, options) => {
        const { element: el, error } = single(steps);
        if (error) return error;
        if (!isVisible(el)) return { status: 'notVisible', detail: describe(el) + ' is not visible (' + hiddenReason(el) + ')' };
        let first = box(el);
        // As Playwright's scrollIntoViewIfNeeded: scrolled when outside the
        // viewport, and when a scrolling ancestor (an open dropdown's option
        // list) clips its center, every scroller on the way scrolled with it.
        const clipped = () => {
          const cx = first.x + first.width / 2, cy = first.y + first.height / 2;
          for (let p = el.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
            const style = getComputedStyle(p);
            if (!/(auto|scroll)/.test(style.overflowX + ' ' + style.overflowY)) continue;
            const r = p.getBoundingClientRect();
            const left = r.left + p.clientLeft, top = r.top + p.clientTop;
            if (cx < left || cx >= left + p.clientWidth || cy < top || cy >= top + p.clientHeight) return true;
          }
          return false;
        };
        if (first.y < 0 || first.x < 0 || first.y + first.height > innerHeight || first.x + first.width > innerWidth || clipped()) {
          el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
          first = box(el);
        }
        await frame();
        const second = box(el);
        await frame();
        const third = box(el);
        if (!sameBox(second, third) || !sameBox(first, second)) {
          return { status: 'notStable', detail: describe(el) + ' is still moving (from ' + JSON.stringify(first) + ' to ' + JSON.stringify(third) + ')' };
        }
        // Text set in a web font still loading moves once it arrives, the
        // fallback's metrics swapped for its own: a small target (a word in
        // a reader scaled to fit a phone) is missed by a click aimed before.
        if (document.fonts && document.fonts.status === 'loading') {
          return { status: 'notStable', detail: describe(el) + ' may still move: fonts are loading' };
        }
        if (options.enabled && isDisabled(el)) return { status: 'notEnabled', detail: describe(el) + ' is disabled' };
        if (options.enabled && isInert(el)) return { status: 'notEnabled', detail: describe(el) + ' is inert' };
        if (options.editable) {
          const nonFillable = nonFillableDetail(el);
          if (nonFillable) return { status: 'notFillable', detail: nonFillable };
          if (!isEditable(el)) return { status: 'notEditable', detail: describe(el) + ' is not editable (disabled or read-only)' };
        }
        const x = third.x + third.width / 2;
        const y = third.y + third.height / 2;
        if (x < 0 || y < 0 || x >= innerWidth || y >= innerHeight) {
          return { status: 'outsideViewport', detail: describe(el) + ' is outside the viewport at (' + Math.round(x) + ', ' + Math.round(y) + ')' };
        }
        if (options.hitTest) {
          const hit = deepHit(x, y);
          const receives = hit && (hit === el || el.contains(hit) || (el.labels && [...el.labels].some((l) => l === hit || l.contains(hit))));
          if (!receives) {
            return { status: 'obscured', detail: (hit ? describe(hit) : 'nothing') + ' would receive the pointer event at (' +
              Math.round(x) + ', ' + Math.round(y) + ') instead of ' + describe(el) };
          }
        }
        // The pointer lands in the visual viewport, which a phone's browser
        // moves over the page (a focused field scrolled into view): the
        // point as the page lays it out, moved by that offset.
        const view = window.visualViewport;
        if (view) {
          return { status: 'ok', x: (x - view.offsetLeft) * view.scale, y: (y - view.offsetTop) * view.scale };
        }
        return { status: 'ok', x, y };
      };

      const focus = async (steps) => {
        const { element: el, error } = single(steps);
        if (error) return { ...error, ok: false, reason: 'not-focusable' };
        if (isDisabled(el)) {
          return { status: 'notEnabled', ok: false, reason: 'disabled', detail: describe(el) + ' is disabled' };
        }
        if (isInert(el)) {
          return { status: 'notFocusable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is inert' };
        }
        if (typeof el.focus !== 'function') {
          return { status: 'notFocusable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is not focusable' };
        }
        el.focus();
        if (isFocused(el)) return { status: 'ok', ok: true };
        if (!isVisible(el)) {
          return {
            status: 'notVisible', ok: false, reason: 'not-focusable',
            detail: describe(el) + ' is not visible (' + hiddenReason(el) + ')',
          };
        }
        if (!isPotentiallyFocusable(el)) {
          return { status: 'notFocusable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is not focusable' };
        }
        const active = deepActiveElement();
        return {
          status: 'focusRejected', ok: false, reason: 'focus-rejected',
          detail: describe(el) + ' did not receive focus (active element is ' + (active ? describe(active) : 'none') + ')',
        };
      };

      const verifyFocus = async (steps, requireEditable) => {
        const { element: el, error } = single(steps);
        if (error) return { ...error, ok: false, reason: 'not-focusable' };
        if (isDisabled(el)) {
          return { status: 'notEnabled', ok: false, reason: 'disabled', detail: describe(el) + ' is disabled' };
        }
        if (isInert(el)) {
          return { status: 'notFocusable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is inert' };
        }
        if (requireEditable && !isEditable(el)) {
          return { status: 'notEditable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is not editable (disabled or read-only)' };
        }
        if (!isFocused(el)) {
          const active = deepActiveElement();
          return {
            status: 'focusRejected', ok: false, reason: 'focus-rejected',
            detail: describe(el) + ' is no longer focused (active element is ' + (active ? describe(active) : 'none') + ')',
          };
        }
        return { status: 'ok', ok: true };
      };

      // Focus the field and select what it holds, so typed text replaces it.
      const selectContents = async (steps) => {
        const { element: el, error } = single(steps);
        if (error) return { ...error, ok: false, reason: 'not-focusable' };
        if (!isVisible(el)) {
          return {
            status: 'notVisible', ok: false, reason: 'not-focusable',
            detail: describe(el) + ' is not visible (' + hiddenReason(el) + ')',
          };
        }
        if (isDisabled(el)) {
          return { status: 'notEnabled', ok: false, reason: 'disabled', detail: describe(el) + ' is disabled' };
        }
        if (isInert(el)) {
          return { status: 'notFocusable', ok: false, reason: 'not-focusable', detail: describe(el) + ' is inert' };
        }
        const nonFillable = nonFillableDetail(el);
        if (nonFillable) {
          return {
            status: 'notFillable', ok: false, reason: 'not-focusable',
            detail: nonFillable,
          };
        }
        if (!isEditable(el)) {
          return {
            status: 'notEditable', ok: false, reason: 'not-focusable',
            detail: describe(el) + ' is not editable (disabled or read-only)',
          };
        }
        el.focus();
        if (!isFocused(el)) {
          const active = deepActiveElement();
          return {
            status: 'focusRejected', ok: false,
            reason: isPotentiallyFocusable(el) ? 'focus-rejected' : 'not-focusable',
            detail: describe(el) + ' did not receive focus (active element is ' + (active ? describe(active) : 'none') + ')',
          };
        }
        if (typeof el.select === 'function') {
          try { el.select(); } catch (e) {}
        } else if (el.isContentEditable) {
          const range = document.createRange();
          range.selectNodeContents(el);
          const selection = getSelection();
          selection.removeAllRanges();
          selection.addRange(range);
        }
        if (!isFocused(el)) {
          const active = deepActiveElement();
          return {
            status: 'focusRejected', ok: false, reason: 'focus-rejected',
            detail: describe(el) + ' lost focus during selection (active element is ' + (active ? describe(active) : 'none') + ')',
          };
        }
        const value = el.value != null ? el.value : el.textContent;
        return { status: 'ok', ok: true, empty: value === '' };
      };

      // MARK: Reading

      const checkedRoles = new Set([
        'checkbox', 'menuitemcheckbox', 'menuitemradio', 'option', 'radio', 'switch', 'treeitem',
      ]);
      const checkedState = (el) => {
        if (el.localName === 'input' && (el.type === 'checkbox' || el.type === 'radio')) {
          return { kind: 'ok', value: el.checked === true };
        }
        const role = roleOf(el);
        if (role && checkedRoles.has(role)) {
          return { kind: 'ok', value: el.getAttribute('aria-checked') === 'true' };
        }
        return { kind: 'unsupported', reason: describe(el) + ' does not support checked state' };
      };
      const valueState = (el) => {
        if (['input', 'textarea', 'select'].includes(el.localName)) {
          return { kind: 'ok', value: String(el.value) };
        }
        return { kind: 'unsupported', reason: describe(el) + ' does not support input value' };
      };
      const clipBoxViewportRatio = (el) => {
        const r = el.getBoundingClientRect();
        const area = r.width * r.height;
        if (!(area > 0)) return 0;
        let left = Math.max(r.left, 0);
        let top = Math.max(r.top, 0);
        let right = Math.min(r.right, innerWidth);
        let bottom = Math.min(r.bottom, innerHeight);
        for (let p = el.parentElement; p && p !== document.documentElement; p = p.parentElement) {
          const style = getComputedStyle(p);
          const clipX = ['hidden', 'clip', 'scroll', 'auto'].includes(style.overflowX);
          const clipY = ['hidden', 'clip', 'scroll', 'auto'].includes(style.overflowY);
          if (!clipX && !clipY) continue;
          const pr = p.getBoundingClientRect();
          if (clipX) {
            left = Math.max(left, pr.left + p.clientLeft);
            right = Math.min(right, pr.left + p.clientLeft + p.clientWidth);
          }
          if (clipY) {
            top = Math.max(top, pr.top + p.clientTop);
            bottom = Math.min(bottom, pr.top + p.clientTop + p.clientHeight);
          }
          if (right <= left || bottom <= top) return 0;
        }
        const w = Math.max(0, right - left);
        const h = Math.max(0, bottom - top);
        return (w * h) / area;
      };
      const viewportRatioOf = async (el) => {
        if (typeof IntersectionObserver !== 'function') return clipBoxViewportRatio(el);
        return await new Promise((resolve) => {
          let settled = false;
          const finish = (value) => {
            if (settled) return;
            settled = true;
            clearTimeout(timer);
            observer.disconnect();
            resolve(value);
          };
          const observer = new IntersectionObserver((entries) => {
            const entry = entries[entries.length - 1];
            if (!entry) { finish(0); return; }
            finish(entry.isIntersecting ? entry.intersectionRatio : 0);
          });
          const timer = setTimeout(() => finish(clipBoxViewportRatio(el)), 150);
          observer.observe(el);
        });
      };

      const inspect = async (steps, options) => {
        const elements = resolve(steps);
        const result = { count: elements.length };
        if (options.all) {
          result.texts = elements.map((el) => norm(options.innerText ? el.innerText : el.textContent));
        }
        if (elements.length !== 1) {
          result.visibleCount = elements.filter(isVisible).length;
          if (elements.length > 1) result.detail = elements.slice(0, 5).map(describe).join(', ');
          return result;
        }
        const el = elements[0];
        result.description = describe(el);
        result.visible = isVisible(el);
        if (!result.visible) result.hiddenReason = hiddenReason(el);
        result.text = norm(el.textContent);
        result.innerText = norm(el.innerText);
        result.enabled = !isDisabled(el);
        result.editable = isEditable(el);
        result.checked = checkedState(el);
        result.focused = isFocused(el);
        result.value = valueState(el);
        if (options.attribute) result.attribute = el.getAttribute(options.attribute);
        if (options.css) result.css = getComputedStyle(el).getPropertyValue(options.css);
        if (options.name) result.name = nameOf(el);
        if (options.role) result.role = roleOf(el);
        const r = el.getBoundingClientRect();
        result.box = { x: r.left, y: r.top, width: r.width, height: r.height };
        if (options.viewport) {
          result.viewportRatio = await viewportRatioOf(el);
        }
        return result;
      };

      // Whether the page is wider than `width`, and the deepest elements
      // that stick out past it.
      const overflow = async (width) => {
        const limit = width || innerWidth;
        const scrollWidth = document.documentElement.scrollWidth;
        if (scrollWidth <= limit) return null;
        const sticking = [...document.body.querySelectorAll('*')].filter((el) => {
          const r = el.getBoundingClientRect();
          return r.width > 0 && r.right + scrollX > limit + 1;
        });
        const deepest = sticking.filter((el) => !sticking.some((other) => other !== el && el.contains(other)));
        return {
          scrollWidth, width: limit,
          offenders: deepest.slice(0, 8).map((el) => describe(el) + ' reaches x=' + Math.round(el.getBoundingClientRect().right + scrollX)),
        };
      };

      return { resolve, actionPoint, focus, verifyFocus, selectContents, inspect, overflow, describe };
    }
    """#
}
