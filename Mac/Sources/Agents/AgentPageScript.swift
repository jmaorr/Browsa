import Foundation

/// What Browsa runs in a page for an agent. It lives in its own content world, so the page can't see it,
/// and it changes nothing in the page: the numbers agents use are kept here, not stamped on elements.
///
/// `__browsa.outline` writes the page the way an agent reads it cheapest: its text in reading order, with
/// everything you can use marked in place (`[12 button:Add to basket]`). `find` looks an element up again,
/// `act` uses it, and `changes` says what the page did in answer, so an agent rarely needs a second read.
enum AgentPageScript {
    /// The world the script and every agent tool runs in.
    static let world = "browsa-agent"

    /// The library, then `body`. Loading it again in a page that has it costs nothing.
    /// `start` is the first free number: they carry on from one page to the next in a tab, so a number from a
    /// page the tab has left can never mean something else on the new one.
    /// `only`: the site the page has to be on, checked in the page itself, as the tab's address can already be
    /// that of a page still on its way. On any other the script does nothing and answers `{ __browsaElsewhere }`.
    static func call(_ body: String, start: Int, only site: String? = nil) -> String {
        guarded(site) + library + "\nconst B = window.__browsa; B.start(\(start));\n" + body
    }

    static func guarded(_ site: String?) -> String {
        guard let site else { return "" }
        return """
            { const here = location.hostname.toLowerCase().replace(/^\\[|\\]$/g, '').replace(/^www\\./, '');
              if (here !== \(BrowserAgentTools.jsString(site))) return { __browsaElsewhere: here }; }

            """
    }

    /// Looks at the page without loading anything into it: whether it's a new one, and how quiet it is.
    static let probe = """
        return window.__browsa ? window.__browsa.quiet()
          : { fresh: true, state: document.readyState, blank: location.href === 'about:blank' };
        """

    private static let library = #"""
    if (!window.__browsa) window.__browsa = (() => {
      const USABLE = 'a[href]:not(:empty),a[href][aria-label],a[href][title],button,input:not([type=hidden]),textarea,select,summary,[contenteditable=""],[contenteditable=true],[onclick],'
        + ['button','link','checkbox','radio','switch','tab','menuitem','menuitemcheckbox','menuitemradio','option','combobox','textbox','searchbox','slider','spinbutton','treeitem']
          .map(r => '[role=' + r + ']').join(',');
      const SKIP = new Set(['SCRIPT','STYLE','NOSCRIPT','TEMPLATE','HEAD','META','LINK','CANVAS','VIDEO','AUDIO','OBJECT','EMBED']);
      const squash = s => (s || '').replace(/\s+/g, ' ').trim();
      const clip = (s, n) => s.length > n ? s.slice(0, n - 1).trimEnd() + '…' : s;
      // Never handed to an agent: what's typed in a password, card or one-time code field. A password being
      // shown is a plain text field, so its name counts too.
      const never = /passw|wachtwoord|kennwort|\bcvv|\bcvc|security code|(card|kaart|karten).{0,6}(number|nummer|num\b|no\b)|one.?time|\botp\b/i;
      const wasPassword = new WeakSet();
      const secret = el => {
        if (el.type === 'password') { wasPassword.add(el); return true; }
        return wasPassword.has(el) || el.tagName !== 'SELECT' && never.test([el.name, el.id, el.autocomplete, el.getAttribute('aria-label'), el.placeholder].join(' '))
          || /\bcc-(number|csc)\b/.test(el.autocomplete || '');
      };
      const isField = el => /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName);

      let next = 1;
      const refs = new Map(), numbers = new WeakMap();
      let lastControls = [];

      // Text with a space between its parts, as they'd be apart on screen.
      const words = el => { const w = document.createTreeWalker(el, 4), out = []; while (w.nextNode()) out.push(w.currentNode.nodeValue); return squash(out.join(' ')); };

      const label = el => {
        const by = (el.getAttribute('aria-labelledby') || '').split(/\s+/).filter(Boolean)
          .map(id => el.getRootNode().getElementById?.(id)?.textContent || '').join(' ');
        let own = squash(by) || squash(el.getAttribute('aria-label'));
        if (!own && isField(el)) {
          const l = el.labels && el.labels[0];
          if (l) { const c = l.cloneNode(true); c.querySelectorAll('input,select,textarea').forEach(x => x.remove()); own = words(c); }
          own = own || squash(el.placeholder);
          if (!own && /^(submit|button|reset)$/.test(el.type)) own = squash(el.value) || el.type;
        }
        own = own || (isField(el) ? '' : squash(el.innerText)) || squash(el.title)
          || squash(el.querySelector?.('img[alt]:not([alt=""])')?.alt) || squash(el.querySelector?.('svg title')?.textContent)
          || squash(el.name) || (/^[a-z]+([-_][a-z]+)*$/i.test(el.id) ? el.id.replace(/[-_]/g, ' ') : '');
        if (!own && el.href) { try { own = new URL(el.href).pathname; } catch (e) {} }
        return clip(own, 160);
      };

      const kind = el => {
        const role = el.getAttribute('role');
        if (role) return role;
        const t = el.tagName;
        if (t === 'A') return 'link';
        if (t === 'INPUT') return /^(submit|button|reset|image)$/.test(el.type) ? 'button' : /^(checkbox|radio|file|password|range|date|time)$/.test(el.type) ? el.type : 'field';
        if (t === 'TEXTAREA' || el.isContentEditable) return 'field';
        if (t === 'SELECT') return 'select';
        if (t === 'BUTTON' || t === 'SUMMARY') return 'button';
        return 'clickable';
      };

      // What else is worth knowing: what a field holds, whether a box is ticked, whether it can be used.
      const state = el => {
        let s = '';
        if (el.tagName === 'SELECT') {
          const all = [...el.options].map(o => squash(o.text));
          s += ' ="' + clip(squash(el.selectedOptions[0]?.text), 60) + '" of ' + all.slice(0, 12).map(o => clip(o, 40)).join('|') + (all.length > 12 ? '|… ' + all.length + ' in all' : '');
        } else if (el.type === 'checkbox' || el.type === 'radio') s += el.checked ? ' (on)' : ' (off)';
        else if (isField(el) && !/^(submit|button|reset|image|file)$/.test(el.type)) { if (el.value) s += ' ="' + (secret(el) ? '•••' : clip(squash(el.value), 80)) + '"'; }
        const a = n => el.getAttribute('aria-' + n);
        if (a('checked') && el.type !== 'checkbox') s += a('checked') === 'true' ? ' (on)' : ' (off)';
        if (a('selected') === 'true' || a('pressed') === 'true' || (a('current') && a('current') !== 'false')) s += ' (selected)';
        if (a('expanded')) s += a('expanded') === 'true' ? ' (open)' : ' (closed)';
        if (el.disabled || a('disabled') === 'true') s += ' (disabled)';
        return s;
      };

      const selectorOf = el => {
        const t = el.tagName.toLowerCase(), role = el.getAttribute('role');
        return t + (t === 'input' && el.type ? '[type="' + el.type + '"]' : '') + (role ? '[role="' + CSS.escape(role) + '"]' : '');
      };

      const number = el => {
        let n = numbers.get(el);
        if (!n) { n = next++; numbers.set(el, n); }
        return n;
      };

      // How to find each element again if the page redraws it (React replaces elements freely).
      const remember = list => {
        const seen = new Map();
        for (const it of list) {
          it.sel = selectorOf(it.el);
          const key = it.sel + '|' + it.label;
          it.nth = seen.get(key) || 0; seen.set(key, it.nth + 1); it.key = key;
        }
        for (const it of list) refs.set(it.n, { el: new WeakRef(it.el), id: it.el.id || '', sel: it.sel, label: it.label, nth: it.nth, of: seen.get(it.key) });
      };

      const frameDoc = f => { try { return f.contentDocument && f.contentDocument.body ? f.contentDocument : null; } catch (e) { return null; } };

      // The page as lines of { text, on, h }: `on` is whether any of it is on screen.
      const read = (root, opt) => {
        const lines = [], controls = [];
        let cur = '', curOn = false, prefix = '';
        const H = innerHeight, W = innerWidth;
        const flush = () => {
          const t = squash(cur).replace(/^\|\s*|\s*\|$/g, '').trim();
          if (t && t !== '|') lines.push({ text: prefix + t, on: curOn });
          cur = ''; curOn = false; prefix = '';
        };
        const put = (t, on) => { cur += t; if (on) curOn = true; };
        const walk = (node, onScreen, dy, quiet) => {
          if (node.nodeType === 3) {
            const t = node.nodeValue;
            if (!quiet && t && /\S/.test(t)) put(t.replace(/\s+/g, ' '), onScreen); else if (t && cur && !cur.endsWith(' ')) cur += ' ';
            return;
          }
          if (node.nodeType !== 1 || SKIP.has(node.tagName)) return;
          const el = node, view = el.ownerDocument.defaultView || window;
          const cs = view.getComputedStyle(el);
          if (cs.display === 'none') return;
          const hidden = cs.visibility !== 'visible' || cs.opacity === '0' && !el.matches(USABLE);
          const boxless = cs.display === 'contents';
          let on = onScreen, r = null;
          if (!boxless) {
            r = el.getBoundingClientRect();
            if (r.width || r.height) on = r.bottom + dy > 0 && r.top + dy < H && r.right > 0 && r.left < W;
            // Kept for screen readers only: a one-pixel box. The control beside it says the same.
            if (r.width <= 1 && r.height <= 1 && cs.overflow !== 'visible' && cs.position === 'absolute' && !el.matches('input')) return;
          }
          const tag = el.tagName;
          const block = !boxless && !cs.display.startsWith('inline');
          if (tag === 'BR') { flush(); return; }
          if (tag === 'IFRAME') {
            if (!r || r.width < 20 || r.height < 20 || hidden) return;
            const d = frameDoc(el); flush();
            if (d) { walk(d.body, on, dy + r.top, quiet); flush(); }
            else { let h = 'another site'; try { h = new URL(el.src).host || h; } catch (e) {}
              put('(frame from ' + h + (el.title ? ': ' + clip(squash(el.title), 60) : '') + '; its contents can’t be read here, use page_screenshot)', on); flush(); }
            return;
          }
          if (tag === 'IMG') { if (!quiet && !hidden && el.alt && r.width > 40) put(' (image: ' + clip(squash(el.alt), 80) + ') ', on); return; }
          if (tag === 'SVG' || tag === 'svg') return;
          const cell = tag === 'TD' || tag === 'TH', row = tag === 'TR' || cs.display === 'table-row';
          if (block && !cell) {
            flush();
            const h = /^H([1-6])$/.exec(tag);
            if (h) prefix = '#'.repeat(+h[1]) + ' '; else if (tag === 'LI') prefix = '- ';
            else if (tag === 'DIALOG' || cs.position === 'fixed' && el.getAttribute('role') === 'dialog' || el.getAttribute('aria-modal') === 'true') { prefix = ''; put('--- dialog' + (el.getAttribute('aria-label') ? ': ' + squash(el.getAttribute('aria-label')) : '') + ' ---', on); flush(); }
          }
          if (cell && cur.trim()) cur += ' | ';
          let use = el.matches(USABLE);
          // A plain box a page made clickable: the pointer turns into a hand on it, and not on what's around it.
          if (!use && cs.cursor === 'pointer' && !hidden && el.parentElement && view.getComputedStyle(el.parentElement).cursor !== 'pointer'
              && !el.closest('a,button,label') && !el.querySelector(USABLE) && tag !== 'LABEL') use = true;
          // A styled label standing in for a box that isn't drawn: the label is what you'd click.
          const stands = tag === 'LABEL' && el.control && /^(checkbox|radio|file)$/.test(el.control.type) && view.getComputedStyle(el.control).display === 'none';
          if (stands) use = true;
          let kidsQuiet = quiet;
          if (use && !hidden || (use && el.matches('input[type=checkbox],input[type=radio],input[type=file]') && cs.visibility === 'visible')) {
            const name = label(el), n = number(el), k = stands ? el.control.type : kind(el);
            controls.push({ n, el, label: name });
            const holds = !isField(el) && el.querySelector(USABLE);
            let href = '';
            if (opt.links && el.href) href = ' → ' + clip(el.href, 300);
            put(' [' + n + (k === 'link' ? '' : ' ' + k) + (name ? ':' + name : '') + state(stands ? el.control : el) + href + '] ', on);
            if (!holds && !(el.isContentEditable)) { if (block && !cell) flush(); return; }
            kidsQuiet = quiet || !!holds;
            if (el.isContentEditable) { const v = squash(el.innerText); if (v && v !== name) put(' ="' + clip(v, 200) + '" ', on); if (block) flush(); return; }
          }
          if (tag === 'LABEL' && el.control && !use) kidsQuiet = true;
          const inner = el.shadowRoot ? el.shadowRoot.childNodes
            : tag === 'SLOT' && el.assignedNodes({ flatten: true }).length ? el.assignedNodes({ flatten: true }) : el.childNodes;
          for (const c of inner) walk(c, on, dy, kidsQuiet || hidden);
          if (block && !cell || row) flush();
        };
        walk(root, true, 0, false); flush();
        remember(controls); lastControls = controls;
        return lines;
      };

      let last = performance.now(), seenAny = false;
      // Back to a page the browser kept: it's here again.
      addEventListener('pageshow', () => { window.__browsaLeft = false; });
      new MutationObserver(list => { last = performance.now(); seenAny = true; })
        .observe(document, { subtree: true, childList: true, characterData: true, attributes: true,
          attributeFilter: ['hidden', 'disabled', 'open', 'value', 'checked', 'aria-expanded', 'aria-checked', 'aria-selected', 'aria-hidden', 'aria-pressed', 'aria-current', 'src', 'href'] });

      const deepFind = (root, sel) => {
        const hit = root.querySelector(sel); if (hit) return hit;
        for (const e of root.querySelectorAll('*')) {
          const inner = e.shadowRoot || (e.tagName === 'IFRAME' && frameDoc(e));
          if (inner) { const h = deepFind(inner, sel); if (h) return h; }
        }
        return null;
      };

      /// { el } or { error }.
      const find = t => {
        if (t.ref != null) {
          const was = refs.get(t.ref);
          if (!was) return { error: t.ref < start ? 'Number ' + t.ref + ' is from a page this tab has left. Use the numbers of the page it is on now.' : 'There is no number ' + t.ref + ' on this page. Read it again.' };
          const el = was.el.deref();
          if (el && el.isConnected) return { el };
          // Redrawn: the same id, or the same kind and name in the same place among as many as before.
          let again = was.id ? document.getElementById(was.id) : null;
          if (!again) {
            const same = [...document.querySelectorAll(was.sel)].filter(e => label(e) === was.label);
            again = same.length === was.of ? same[was.nth] : same.length === 1 && was.of === 1 ? same[0] : null;
          }
          if (!again) return { error: 'Number ' + t.ref + ' (“' + was.label + '”) is gone from the page. Read it again.' };
          was.el = new WeakRef(again); numbers.set(again, t.ref);
          return { el: again };
        }
        if (t.selector) {
          try { const el = deepFind(document, t.selector); return el ? { el } : { error: 'Nothing on the page matches ' + t.selector + '.' }; }
          catch (e) { return { error: 'That CSS selector isn’t valid: ' + t.selector }; }
        }
        if (t.text) {
          const want = squash(t.text).toLowerCase();
          const all = [...document.querySelectorAll(USABLE)].filter(e => e.checkVisibility?.({ visibilityProperty: true }) ?? true).map(e => [e, label(e).toLowerCase()]);
          const hit = all.filter(x => x[1] === want), near = hit.length ? hit : all.filter(x => x[1].includes(want));
          if (near.length === 1 || hit.length === 1) return { el: near[0][0] };
          return { error: near.length ? near.length + ' things on the page are called “' + t.text + '”. Use a number from page_read.' : 'Nothing you can use is called “' + t.text + '”.' };
        }
        return { error: 'Say what to use: a ref from page_read, a CSS selector or its exact text.' };
      };

      // Where an element is in the tab's own view, through any frames it's in.
      const place = el => {
        const r = el.getBoundingClientRect(); let x = r.left, y = r.top, w = el.ownerDocument.defaultView;
        while (w && w !== window && w.frameElement) { const f = w.frameElement.getBoundingClientRect(); x += f.left; y += f.top; w = w.parent; }
        return [x, y, r.width, r.height];
      };

      /// Brings the element on screen and says where it is and what it's called.
      const aim = t => {
        const f = find(t); if (f.error) return f;
        const el = f.el; let p = place(el);
        if (p[1] < 60 || p[1] + p[3] > innerHeight - 40 || p[0] < 0 || p[0] + p[2] > innerWidth) { el.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' }); p = place(el); }
        return { rect: p, label: label(el) || kind(el), kind: kind(el), secret: isField(el) && secret(el) };
      };

      const topAt = (x, y) => { let e = document.elementFromPoint(x, y); while (e && e.shadowRoot) { const i = e.shadowRoot.elementFromPoint(x, y); if (!i || i === e) break; e = i; } return e; };

      const fire = (el, type, x, y, more) => {
        const w = el.ownerDocument.defaultView, P = type.startsWith('pointer') ? w.PointerEvent : w.MouseEvent;
        return el.dispatchEvent(new P(type, { bubbles: true, cancelable: true, composed: true, view: w, clientX: x, clientY: y, button: 0,
          buttons: /down/.test(type) ? 1 : 0, detail: 1, pointerId: 1, pointerType: 'mouse', isPrimary: true, ...more }));
      };
      const middle = el => { const r = el.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; };
      const over = el => { const [x, y] = middle(el); for (const t of ['pointerover', 'mouseover', 'pointermove', 'mousemove']) fire(el, t, x, y); return [x, y]; };

      const key = (el, name) => {
        const codes = { Enter: 13, Escape: 27, Tab: 9, ' ': 32, Backspace: 8, Delete: 46, ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40, Home: 36, End: 35, PageUp: 33, PageDown: 34 };
        const k = name === 'Space' ? ' ' : name === 'Return' ? 'Enter' : name === 'Esc' ? 'Escape' : name, c = codes[k] || (k.length === 1 ? k.toUpperCase().charCodeAt(0) : 0);
        const o = { key: k, code: k === ' ' ? 'Space' : k.length === 1 ? 'Key' + k.toUpperCase() : k, keyCode: c, which: c, bubbles: true, cancelable: true, composed: true };
        const w = el.ownerDocument.defaultView;
        const go = el.dispatchEvent(new w.KeyboardEvent('keydown', o));
        if (go && k === 'Enter') el.dispatchEvent(new w.KeyboardEvent('keypress', o));
        el.dispatchEvent(new w.KeyboardEvent('keyup', o));
        return go;
      };
      const submit = el => { if (key(el, 'Enter') && el.form && el.tagName !== 'TEXTAREA') { const b = el.form.querySelector('[type=submit],button:not([type])'); if (b) b.click(); else el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit(); } };
      const changed = el => { el.dispatchEvent(new Event('input', { bubbles: true, composed: true })); el.dispatchEvent(new Event('change', { bubbles: true })); };

      const type = (el, text) => {
        if (el.tagName === 'SELECT') {
          const want = squash(text).toLowerCase(), all = [...el.options];
          const o = all.find(o => squash(o.text).toLowerCase() === want || o.value.toLowerCase() === want) || all.find(o => squash(o.text).toLowerCase().includes(want));
          if (!o) return 'No option called “' + text + '”. There is: ' + all.slice(0, 30).map(o => squash(o.text)).join(', ');
          el.value = o.value; changed(el); return null;
        }
        if (el.type === 'checkbox' || el.type === 'radio') { const on = !/^(false|off|no|0|)$/i.test(text); if (el.checked !== on) el.click(); return null; }
        if (el.type === 'file') return 'Browsa doesn’t choose files for agents. Ask the user to pick it.';
        if (el.readOnly) return 'That field is read-only.';
        el.focus();
        if (el.isContentEditable) {
          // As typing would: rich editors keep their own copy of the text and only listen to real input.
          const d = el.ownerDocument, s = d.defaultView.getSelection(), r = d.createRange(); r.selectNodeContents(el); s.removeAllRanges(); s.addRange(r);
          if (!d.execCommand('insertText', false, text)) { el.textContent = text; changed(el); }
          return null;
        }
        if (!isField(el)) return 'That isn’t something you can type in.';
        const w = el.ownerDocument.defaultView, proto = el.tagName === 'TEXTAREA' ? w.HTMLTextAreaElement.prototype : w.HTMLInputElement.prototype;
        // Through the prototype's setter, so React and friends notice.
        Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, text); changed(el);
        return el.value === text || secret(el) ? null : 'The page changed what was typed: the field now holds “' + clip(el.value, 80) + '”.';
      };

      /// Does one thing. { ok } with an optional note, or { error }.
      const act = s => {
        if (s.do === 'scroll' && s.ref == null && !s.selector) {
          const by = (s.amount || 0.85) * innerHeight * (s.direction === 'up' ? -1 : 1), was = scrollY;
          if (s.direction === 'top') scrollTo({ top: 0, behavior: 'instant' }); else if (s.direction === 'bottom') scrollTo({ top: document.documentElement.scrollHeight, behavior: 'instant' }); else scrollBy({ top: by, behavior: 'instant' });
          if (scrollY !== was) return { ok: true };
          // The page itself doesn't scroll: the part of it under the middle does.
          let e = topAt(innerWidth / 2, innerHeight / 2);
          while (e && !(e.scrollHeight > e.clientHeight + 4 && /auto|scroll/.test(getComputedStyle(e).overflowY))) e = e.parentElement;
          if (!e) return { ok: true, note: 'It was already at the end.' };
          const before = e.scrollTop; e.scrollTop = s.direction === 'top' ? 0 : s.direction === 'bottom' ? e.scrollHeight : e.scrollTop + by;
          return { ok: true, note: e.scrollTop === before ? 'It was already at the end.' : undefined };
        }
        if (s.do === 'press' && s.ref == null && !s.selector && !s.text) { const el = document.activeElement || document.body; if (/^(Enter|Return)$/.test(s.key)) submit(el); else key(el, s.key); return { ok: true }; }
        const f = find(s); if (f.error) return f;
        // A styled label stands in for a box that isn't drawn: the box is what gets set.
        const el = s.do === 'type' && f.el.tagName === 'LABEL' && f.el.control ? f.el.control : f.el;
        if (s.do === 'scroll') { el.scrollIntoView({ block: 'center', behavior: 'instant' }); return { ok: true }; }
        if ((el.disabled || el.getAttribute('aria-disabled') === 'true') && s.do !== 'hover') return { error: '“' + label(el) + '” is disabled.' };
        if (s.do === 'hover') { over(el); return { ok: true }; }
        if (s.do === 'press') { el.focus?.(); if (/^(Enter|Return)$/.test(s.key)) submit(el); else key(el, s.key); return { ok: true }; }
        if (s.do === 'type') { const e = type(el, s.value ?? ''); if (e) return { error: e }; if (s.submit) submit(el); return { ok: true }; }
        // Click. Menus and drag handles listen for the press, links and buttons for the click.
        const [x, y] = over(el), p = place(el), top = topAt(p[0] + p[2] / 2, p[1] + p[3] / 2);
        const covered = top && p[2] && el.ownerDocument === document && !el.contains(top) && !top.contains(el) && !(top.closest('label')?.control === el);
        const go = fire(el, 'pointerdown', x, y); if (go) fire(el, 'mousedown', x, y);
        el.focus?.({ preventScroll: true });
        fire(el, 'pointerup', x, y); if (go) fire(el, 'mouseup', x, y);
        el.click ? el.click() : fire(el, 'click', x, y);
        if (!covered) return { ok: true };
        const c = top.closest('dialog,[role=dialog],[aria-modal]') || top;
        return { ok: true, note: 'Something is in front of it (“' + clip(label(c) || c.tagName.toLowerCase(), 60) + '”). If nothing happened, deal with that first.' };
      };

      let before = null, start = 1;
      const plain = l => l.replace(/\[\d+( |:|\])/g, '[$1');
      const snapshot = () => read(document.body, {}).map(l => l.text);

      return {
        start: n => { if (next < n) { next = n; start = n; } return true; },
        aim, act,
        begin: () => { last = performance.now(); seenAny = false; before = document.body ? snapshot() : []; return true; },
        leaving: () => { window.__browsaLeft = true; return true; },
        /// How long the page has been quiet (ms), and whether anything has changed since `begin`.
        quiet: () => ({ quiet: performance.now() - last, changed: seenAny, state: document.readyState, left: !!window.__browsaLeft, blank: location.href === 'about:blank' }),
        has: text => { const t = squash(text).toLowerCase(); return squash(document.body?.innerText).toLowerCase().includes(t); },
        next: () => next,
        /// The fields a person could fill in, for Chat's form filling. Never passwords, cards, one-time codes or
        /// files, nor a search box.
        fields: () => {
          if (!document.body) return [];
          read(document.body, {});
          const out = [];
          for (const c of lastControls) {
            const el = c.el.tagName === 'LABEL' && c.el.control ? c.el.control : c.el, t = el.type || '';
            if (!isField(el) && !el.isContentEditable) continue;
            if (/^(submit|button|reset|image|file|search|password|hidden|range|color)$/.test(t) || secret(el)) continue;
            if (el.disabled || el.readOnly || el.getAttribute('aria-disabled') === 'true' || el.getAttribute('role') === 'searchbox' || el.closest('[role=search]')) continue;
            if (never.test([c.label, el.name, el.id, el.autocomplete].join(' '))) continue;
            const set = el.closest('fieldset,[role=radiogroup],[role=group]');
            const group = set ? squash(set.querySelector(':scope > legend')?.textContent || set.getAttribute('aria-label')
              || document.getElementById(set.getAttribute('aria-labelledby') || '')?.textContent) : '';
            const box = t === 'checkbox' || t === 'radio';
            // Agreeing to something is for the person to do.
            if (t === 'checkbox' && /\b(agree|accept|consent|terms|privacy|conditions)|akkoord|voorwaarden|toestemming|einverstanden|zustimm|accepte|acepto|accetto/i.test(c.label)) continue;
            out.push({ n: c.n, label: c.label, kind: box ? t : el.tagName === 'TEXTAREA' || el.isContentEditable ? 'text area' : kind(el), group: clip(group, 80), required: !!el.required || el.getAttribute('aria-required') === 'true',
              value: box ? (el.checked ? 'yes' : '') : el.tagName === 'SELECT' ? (el.value ? squash(el.selectedOptions[0]?.text) : '') : squash(el.isContentEditable ? el.innerText : el.value),
              options: el.tagName === 'SELECT' ? [...el.options].filter(o => o.value && !o.disabled).slice(0, 80).map(o => clip(squash(o.text), 60)) : [] });
          }
          return out;
        },
        /// What the page did since `begin`, as + and - lines. New lines carry numbers, ready to use.
        changes: max => {
          if (!before) return { text: '', next };
          const now = snapshot(), count = new Map(); let gone = 0;
          for (const l of before) { const k = plain(l); count.set(k, (count.get(k) || 0) + 1); }
          const added = []; let was = [];
          for (const l of now) { const k = plain(l), c = count.get(k) || 0; if (c) count.set(k, c - 1); else added.push('+ ' + clip(l, 300)); }
          for (const [k, c] of count) for (let i = 0; i < c; i++) was.push('- ' + clip(k.replace(/\[ ?:?/g, '['), 90));
          let out = [], size = 0;
          for (const l of added) { if (size + l.length > max) { gone++; continue; } out.push(l); size += l.length + 1; }
          if (gone) out.push('+ … ' + gone + ' more new lines; page_read shows them');
          if (was.length > 6) was = [...was.slice(0, 5), '- … ' + (was.length - 5) + ' more lines gone'];
          return { text: [...was, ...out].join('\n'), next };
        },
        /// scope: auto (all of a short page, what's on screen of a long one), view or page.
        outline: opt => {
          let root = document.body;
          if (opt.selector) { try { root = deepFind(document, opt.selector); } catch (e) { root = null; } if (!root) return { error: 'Nothing on the page matches ' + opt.selector + '.' }; }
          if (!root) return { title: document.title, url: location.href, text: '', next };
          const all = read(root, opt), max = opt.max, size = all.reduce((n, l) => n + l.text.length + 1, 0);
          const done = (list, note) => ({ title: document.title, url: location.href, text: list.join('\n'), note, next });
          if (opt.find) {
            const words = squash(opt.find).toLowerCase(), hits = [];
            all.forEach((l, i) => { if (l.text.toLowerCase().includes(words)) hits.push(i); });
            if (!hits.length) return done([], 'Nothing on the page contains “' + opt.find + '”.');
            const keep = new Set(); let n = 0, shown = 0;
            for (const i of hits) { if (n > max) break; shown++; for (let j = Math.max(0, i - 1); j <= Math.min(all.length - 1, i + 1); j++) if (!keep.has(j)) { keep.add(j); n += all[j].text.length; } }
            const out = []; let prev = -1;
            [...keep].sort((a, b) => a - b).forEach(i => { if (prev >= 0 && i > prev + 1) out.push('…'); out.push(all[i].text); prev = i; });
            return done(out, hits.length + (hits.length === 1 ? ' line matches' : ' lines match') + (shown < hits.length ? ', the first ' + shown + ' shown' : '') + '.');
          }
          const whole = opt.scope === 'page' || opt.selector || opt.scope !== 'view' && size <= Math.min(max, 6000);
          let from = 0, to = all.length;
          if (!whole) {
            const on = all.map((l, i) => l.on ? i : -1).filter(i => i >= 0);
            const list = all.filter(l => l.on), chars = list.reduce((n, l) => n + l.text.length + 1, 0);
            const first = on[0] ?? 0, end = on[on.length - 1] ?? 0;
            const above = all.slice(0, first).reduce((n, l) => n + l.text.length + 1, 0), below = all.slice(end + 1).reduce((n, l) => n + l.text.length + 1, 0);
            const out = []; let n = 0; for (const l of list) { if (n + l.text.length > max) { out.push('…'); break; } out.push(l.text); n += l.text.length + 1; }
            return done(out, 'This is what’s on screen' + (above || below ? '; ' + [above && above + ' characters above', below && below + ' below'].filter(Boolean).join(', ') + '. Use find to look for something, or scope "page" for all of it.' : '.'));
          }
          const out = []; let n = 0, i = 0, skip = opt.offset || 0;
          for (; i < all.length; i++) { const t = all[i].text; if (skip > 0) { skip -= t.length + 1; continue; } if (n && n + t.length > max) break; out.push(t.slice(0, max)); n += t.length + 1; }
          const left = all.slice(i).reduce((n, l) => n + l.text.length + 1, 0);
          return done(out, left ? left + ' characters more: read on with offset ' + ((opt.offset || 0) + n) + '.' : undefined);
        },
      };
    })();
    """#
}
