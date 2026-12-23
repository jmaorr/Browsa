import Foundation

/// Additional JavaScript for the enhanced SEO and design modules. These run in the page's own
/// world, same as the scripts in `DeveloperScripts.swift`.
///
/// Uses Swift raw strings (#"..."#) so JavaScript regex backslashes (\s, \/, \.) pass through
/// unchanged — no double-escaping needed.
enum DeveloperExtendedScripts {

    // MARK: - Enhanced SEO

    /// hreflang alternate links and their completeness.
    static let seoHreflang = #"""
    const links = [...document.querySelectorAll('link[rel="alternate"][hreflang]')].map(l => ({
      hreflang: l.getAttribute('hreflang'),
      href: l.href
    }));
    const xDefault = links.find(l => l.hreflang === 'x-default');
    return {
      alternates: links,
      hasXDefault: !!xDefault,
      count: links.length
    };
    """#

    /// JSON-LD structured data blocks with a basic validity summary.
    static let seoStructuredData = #"""
    const blocks = [...document.querySelectorAll('script[type="application/ld+json"]')].map((s, i) => {
      let parsed = null;
      let error = null;
      try { parsed = JSON.parse(s.textContent); } catch (e) { error = e.message; }
      const types = [];
      if (parsed) {
        const items = Array.isArray(parsed) ? parsed : (parsed['@graph'] || [parsed]);
        for (const item of items) {
          if (item['@type']) {
            types.push(Array.isArray(item['@type']) ? item['@type'].join(', ') : item['@type']);
          }
        }
      }
      return {
        index: i,
        valid: !error,
        error,
        types,
        raw: s.textContent.substring(0, 500)
      };
    });
    const microdataCount = document.querySelectorAll('[itemscope]').length;
    return { jsonld: blocks, microdataCount };
    """#

    /// Heading analysis: duplicate H1s, skipped levels, missing H1.
    static let seoHeadingAnalysis = #"""
    const headings = [...document.querySelectorAll('h1, h2, h3, h4, h5, h6')]
      .filter(h => h.textContent.trim().length > 0);
    const h1s = headings.filter(h => h.tagName === 'H1');
    const levels = headings.map(h => parseInt(h.tagName.substring(1), 10));
    const skips = [];
    for (let i = 1; i < levels.length; i++) {
      if (levels[i] > levels[i - 1] + 1) {
        skips.push({ from: levels[i - 1], to: levels[i], at: i });
      }
    }
    return {
      h1Count: h1s.length,
      h1Texts: h1s.map(h => h.textContent.trim().substring(0, 120)),
      hasMissingH1: h1s.length === 0,
      hasDuplicateH1: h1s.length > 1,
      skippedLevels: skips,
      totalHeadings: headings.length
    };
    """#

    // MARK: - Design tokens / CSS custom properties

    /// Every CSS custom property (--*) defined or referenced on the page.
    static let designTokens = #"""
    const tokens = new Map();
    const walkRules = (rules, source) => {
      for (const rule of rules) {
        if (rule.cssRules) { walkRules(rule.cssRules, source); continue; }
        if (!rule.style) continue;
        for (const prop of rule.style) {
          if (prop.startsWith('--')) {
            const val = rule.style.getPropertyValue(prop).trim();
            if (!tokens.has(prop)) {
              tokens.set(prop, { name: prop, value: val, sources: new Set(), count: 0 });
            }
            tokens.get(prop).sources.add(source);
            tokens.get(prop).count++;
          }
        }
      }
    };
    for (const sheet of document.styleSheets) {
      try {
        walkRules(sheet.cssRules, sheet.href ? sheet.href.split('/').pop() : 'inline');
      } catch (e) { /* cross-origin sheet */ }
    }
    const rootStyle = getComputedStyle(document.documentElement);
    for (const prop of rootStyle) {
      if (prop.startsWith('--') && !tokens.has(prop)) {
        tokens.set(prop, {
          name: prop,
          value: rootStyle.getPropertyValue(prop).trim(),
          sources: new Set([':root']),
          count: 1
        });
      }
    }
    return [...tokens.values()].map(t => ({
      name: t.name,
      value: t.value.substring(0, 200),
      sources: [...t.sources].slice(0, 4),
      count: t.count
    })).sort((a, b) => a.name.localeCompare(b.name)).slice(0, 200);
    """#

    /// Webfont status: @font-face rules and whether each font actually loaded.
    static let designWebfonts = #"""
    const fonts = [];
    for (const sheet of document.styleSheets) {
      let rules;
      try { rules = sheet.cssRules; } catch (e) { continue; }
      for (const rule of rules) {
        if (rule.type === CSSRule.FONT_FACE_RULE) {
          const family = rule.style.getPropertyValue('font-family').replace(/["']/g, '');
          const weight = rule.style.getPropertyValue('font-weight') || 'normal';
          const style = rule.style.getPropertyValue('font-style') || 'normal';
          const src = rule.style.getPropertyValue('src');
          const loaded = document.fonts ? [...document.fonts].some(
            f => f.family.replace(/["']/g, '') === family && f.status === 'loaded'
          ) : null;
          fonts.push({ family, weight, style, src: src.substring(0, 200), loaded });
        }
      }
    }
    const documentFonts = document.fonts ? [...document.fonts].map(f => ({
      family: f.family.replace(/["']/g, ''),
      weight: f.weight,
      style: f.style,
      status: f.status
    })) : [];
    return { fontFaces: fonts, documentFonts };
    """#

    /// Spacing analysis: margin and padding values used across the page,
    /// with example selectors showing where each value is used.
    static let designSpacing = #"""
    const margins = new Map();
    const paddings = new Map();
    const gaps = new Map();
    const all = document.querySelectorAll('*');
    const sample = all.length > 3000
      ? [...all].filter((_, i) => i % Math.ceil(all.length / 3000) === 0)
      : [...all];

    // Generate a short, readable selector for an element.
    const selectorFor = (el) => {
      if (el.id) return '#' + CSS.escape(el.id);
      const tag = el.tagName.toLowerCase();
      const cls = el.className && typeof el.className === 'string'
        ? el.className.trim().split(/\s+/).filter(Boolean).slice(0, 2).map(CSS.escape).join('.')
        : '';
      return cls ? tag + '.' + cls : tag;
    };

    const add = (map, value, el) => {
      if (!value || value === '0px' || value === 'normal') return;
      if (!map.has(value)) map.set(value, { count: 0, examples: new Set() });
      const entry = map.get(value);
      entry.count++;
      if (entry.examples.size < 3) entry.examples.add(selectorFor(el));
    };

    for (const el of sample) {
      const cs = getComputedStyle(el);
      add(margins, cs.marginTop, el);
      if (cs.marginTop !== cs.marginBottom) add(margins, cs.marginBottom, el);
      if (cs.marginTop !== cs.marginLeft) add(margins, cs.marginLeft, el);
      add(paddings, cs.paddingTop, el);
      if (cs.paddingTop !== cs.paddingBottom) add(paddings, cs.paddingBottom, el);
      if (cs.paddingTop !== cs.paddingLeft) add(paddings, cs.paddingLeft, el);
      if (cs.display === 'flex' || cs.display === 'grid') add(gaps, cs.gap || cs.rowGap, el);
    }

    const sort = m => [...m.entries()].sort((a, b) => b[1].count - a[1].count).slice(0, 20)
      .map(([value, entry]) => ({
        value,
        count: entry.count,
        examples: [...entry.examples]
      }));
    return { margins: sort(margins), paddings: sort(paddings), gaps: sort(gaps) };
    """#

    // MARK: - Element highlighting

    /// Scrolls an element into view and draws a temporary outline around it.
    static func highlight(selector: String, index: Int = 0) -> String {
        let sel = selector.debugDescription
        return """
        const els = document.querySelectorAll(\(sel));
        const el = els[\(index)];
        if (!el) return false;
        el.scrollIntoView({ behavior: 'smooth', block: 'center' });
        const prev = el.style.outline;
        const prevOffset = el.style.outlineOffset;
        el.style.outline = '3px solid #FF3B30';
        el.style.outlineOffset = '2px';
        setTimeout(() => {
          el.style.outline = prev;
          el.style.outlineOffset = prevOffset;
        }, 2500);
        return true;
        """
    }

    /// Installs a hover inspector that highlights the element under the cursor and reports
    /// its selector path, box model, colors, typography, and attributes back via
    /// window.__browsaDevHover. Also supports click-to-pin via window.__browsaDevPinned.
    static let installHoverInspector = #"""
    if (window.__browsaDevHoverInstalled) return true;
    window.__browsaDevHoverInstalled = true;
    window.__browsaDevHover = null;
    window.__browsaDevPinned = null;

    const overlay = document.createElement('div');
    overlay.id = '__browsa_dev_overlay';
    overlay.style.cssText = `
      position: fixed; pointer-events: none; z-index: 2147483647;
      border: 2px solid #007AFF; background: rgba(0, 122, 255, 0.08);
      display: none; border-radius: 2px;
    `;
    document.documentElement.appendChild(overlay);

    const label = document.createElement('div');
    label.id = '__browsa_dev_label';
    label.style.cssText = `
      position: fixed; pointer-events: none; z-index: 2147483647;
      background: #007AFF; color: white; font: 11px -apple-system, sans-serif;
      padding: 2px 6px; border-radius: 4px; display: none; white-space: nowrap;
    `;
    document.documentElement.appendChild(label);

    // Pinned indicator — a persistent outline on the pinned element.
    const pinOverlay = document.createElement('div');
    pinOverlay.id = '__browsa_dev_pin_overlay';
    pinOverlay.style.cssText = `
      position: fixed; pointer-events: none; z-index: 2147483646;
      border: 2px solid #FF9500; background: rgba(255, 149, 0, 0.06);
      display: none; border-radius: 2px;
    `;
    document.documentElement.appendChild(pinOverlay);

    const selectorFor = (el) => {
      if (el.id) return '#' + CSS.escape(el.id);
      const parts = [];
      while (el && el.nodeType === 1 && el !== document.documentElement) {
        let part = el.tagName.toLowerCase();
        if (el.className && typeof el.className === 'string') {
          const cls = el.className.trim().split(/\s+/).filter(Boolean).slice(0, 2);
          if (cls.length) part += '.' + cls.map(CSS.escape).join('.');
        }
        const parent = el.parentElement;
        if (parent) {
          const siblings = [...parent.children].filter(c => c.tagName === el.tagName);
          if (siblings.length > 1) part += ':nth-of-type(' + (siblings.indexOf(el) + 1) + ')';
        }
        parts.unshift(part);
        el = parent;
        if (parts.length > 4) break;
      }
      return parts.join(' > ');
    };

    // Collect the element's own HTML attributes (excluding style, which is shown separately).
    const attributesFor = (el) => {
      const attrs = {};
      for (const attr of el.attributes) {
        if (attr.name === 'style') continue;
        attrs[attr.name] = attr.value.length > 200 ? attr.value.substring(0, 200) + '…' : attr.value;
      }
      return attrs;
    };

    // Extract distinct colors from the computed style.
    const colorsFor = (cs) => {
      const colors = {};
      const props = {
        text: cs.color,
        background: cs.backgroundColor,
        borderTop: cs.borderTopColor,
        borderRight: cs.borderRightColor,
        borderBottom: cs.borderBottomColor,
        borderLeft: cs.borderLeftColor,
        outline: cs.outlineColor,
        textDecoration: cs.textDecorationColor,
      };
      for (const [key, value] of Object.entries(props)) {
        if (value && value !== 'rgba(0, 0, 0, 0)' && value !== 'transparent') {
          colors[key] = value;
        }
      }
      return colors;
    };

    // Build the full element info object.
    const elementInfo = (el) => {
      const rect = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      const sel = selectorFor(el);
      return {
        selector: sel,
        tag: el.tagName.toLowerCase(),
        rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height },
        box: {
          margin: [cs.marginTop, cs.marginRight, cs.marginBottom, cs.marginLeft],
          border: [cs.borderTopWidth, cs.borderRightWidth, cs.borderBottomWidth, cs.borderLeftWidth],
          padding: [cs.paddingTop, cs.paddingRight, cs.paddingBottom, cs.paddingLeft],
          content: [Math.max(0, rect.width - ['paddingLeft','paddingRight','borderLeftWidth','borderRightWidth'].reduce((n, k) => n + (parseFloat(cs[k]) || 0), 0)),
                    Math.max(0, rect.height - ['paddingTop','paddingBottom','borderTopWidth','borderBottomWidth'].reduce((n, k) => n + (parseFloat(cs[k]) || 0), 0))]
        },
        display: cs.display,
        position: cs.position,
        zIndex: cs.zIndex,
        flexDirection: cs.flexDirection,
        gridTemplateColumns: cs.gridTemplateColumns,
        colors: colorsFor(cs),
        font: {
          family: cs.fontFamily.split(',')[0].replace(/["']/g, '').trim(),
          size: cs.fontSize,
          weight: cs.fontWeight,
          style: cs.fontStyle,
          lineHeight: cs.lineHeight,
          letterSpacing: cs.letterSpacing,
          textAlign: cs.textAlign,
          textTransform: cs.textTransform
        },
        attributes: attributesFor(el)
      };
    };

    document.addEventListener('mouseover', (e) => {
      if (e.target.id === '__browsa_dev_overlay' || e.target.id === '__browsa_dev_label' ||
          e.target.id === '__browsa_dev_pin_overlay') return;
      const el = e.target;
      const rect = el.getBoundingClientRect();
      overlay.style.display = 'block';
      overlay.style.left = rect.left + 'px';
      overlay.style.top = rect.top + 'px';
      overlay.style.width = rect.width + 'px';
      overlay.style.height = rect.height + 'px';
      const sel = selectorFor(el);
      label.style.display = 'block';
      label.textContent = sel + '  ' + Math.round(rect.width) + '×' + Math.round(rect.height);
      label.style.left = rect.left + 'px';
      label.style.top = (rect.top - 22) + 'px';
      window.__browsaDevHover = elementInfo(el);
    }, true);

    document.addEventListener('mouseout', () => {
      overlay.style.display = 'none';
      label.style.display = 'none';
    }, true);

    // Click-to-pin: clicking an element pins it so the inspector keeps showing it
    // even when the mouse moves away. Click the pinned element again to unpin.
    document.addEventListener('click', (e) => {
      if (e.target.id === '__browsa_dev_overlay' || e.target.id === '__browsa_dev_label' ||
          e.target.id === '__browsa_dev_pin_overlay') return;

      const el = e.target;
      const sel = selectorFor(el);

      // If clicking the already-pinned element, unpin.
      if (window.__browsaDevPinned && window.__browsaDevPinned.selector === sel) {
        window.__browsaDevPinned = null;
        pinOverlay.style.display = 'none';
        e.preventDefault();
        e.stopPropagation();
        return;
      }

      // Pin the new element.
      window.__browsaDevPinned = elementInfo(el);
      const rect = el.getBoundingClientRect();
      pinOverlay.style.display = 'block';
      pinOverlay.style.left = rect.left + 'px';
      pinOverlay.style.top = rect.top + 'px';
      pinOverlay.style.width = rect.width + 'px';
      pinOverlay.style.height = rect.height + 'px';

      // Don't prevent default — let the click through to the page.
    }, true);

    return true;
    """#

    /// Builds a DOM tree from the document root, limited in depth and breadth.
    /// Each node has: tag, id, classes, selector, childCount, and children.
    static let domTree = #"""
    const buildTree = (el, depth, maxDepth) => {
      if (!el || depth > maxDepth) return null;
      const cls = el.className && typeof el.className === 'string'
        ? el.className.trim().split(/\s+/).filter(Boolean).slice(0, 3) : [];
      let selector = el.tagName.toLowerCase();
      if (el.id) selector = '#' + CSS.escape(el.id);
      else if (cls.length) selector += '.' + cls.map(CSS.escape).join('.');
      const children = [];
      if (depth < maxDepth) {
        for (const child of el.children) {
          if (['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'LINK', 'META'].includes(child.tagName)) continue;
          const node = buildTree(child, depth + 1, maxDepth);
          if (node) children.push(node);
          if (children.length >= 30) break;
        }
      }
      return {
        tag: el.tagName.toLowerCase(),
        id: el.id || null,
        classes: cls,
        selector,
        childCount: el.children.length,
        children
      };
    };
    return buildTree(document.body || document.documentElement, 0, 6);
    """#

    /// Finds all CSS rules from stylesheets that match a given selector.
    /// Returns rule selector, properties, and source (stylesheet name or inline).
    static func matchedRules(selector: String) -> String {
        let sel = selector.debugDescription
        return """
    const targetSelector = \(sel);
    const results = [];
    let el = null;
    try { el = document.querySelector(targetSelector); } catch (e) { return []; }
    if (!el) return [];

    // Properties that are almost always default values — filter them out.
    const noise = new Set([
      'border-image-outset', 'border-image-repeat', 'border-image-slice',
      'border-image-source', 'border-image-width', 'border-block-start-color',
      'border-block-end-color', 'border-inline-start-color', 'border-inline-end-color'
    ]);

    const walkRules = (rules, source, mediaText) => {
      for (const rule of rules) {
        if (rule.cssRules) {
          const media = rule.conditionText || (rule.media ? rule.media.mediaText : '');
          walkRules(rule.cssRules, source, media);
          continue;
        }
        if (!rule.selectorText || !rule.style) continue;
        const selectors = rule.selectorText.split(',').map(s => s.trim());
        for (const s of selectors) {
          try {
            if (el.matches(s)) {
              const props = {};
              for (let i = 0; i < rule.style.length; i++) {
                const prop = rule.style[i];
                if (noise.has(prop)) continue;
                const val = rule.style.getPropertyValue(prop);
                if (val) props[prop] = val;
              }
              if (Object.keys(props).length > 0) {
                results.push({
                  selector: s,
                  fullSelector: rule.selectorText,
                  properties: props,
                  source,
                  media: mediaText || null
                });
              }
              break;
            }
          } catch (e) { /* invalid selector */ }
        }
      }
    };

    for (const sheet of document.styleSheets) {
      try {
        const source = sheet.href ? sheet.href.split('/').pop() : 'inline';
        walkRules(sheet.cssRules, source, null);
      } catch (e) { /* cross-origin */ }
    }
    return results.slice(0, 50);
    """
    }

    /// Removes the hover inspector overlay.
    static let removeHoverInspector = #"""
    document.getElementById('__browsa_dev_overlay')?.remove();
    document.getElementById('__browsa_dev_label')?.remove();
    document.getElementById('__browsa_dev_pin_overlay')?.remove();
    window.__browsaDevHoverInstalled = false;
    window.__browsaDevHover = null;
    window.__browsaDevPinned = null;
    return true;
    """#

    /// Reads the current hover state.
    static let readHoverState = #"""
    return window.__browsaDevHover || null;
    """#

    /// Reads the currently pinned element, if any.
    static let readPinnedState = #"""
    return window.__browsaDevPinned || null;
    """#

    /// Unpins the currently pinned element.
    static let unpinElement = #"""
    window.__browsaDevPinned = null;
    const pinOverlay = document.getElementById('__browsa_dev_pin_overlay');
    if (pinOverlay) pinOverlay.style.display = 'none';
    return true;
    """#

    /// Applies a live CSS override to an element selected by selector.
    static func applyOverride(selector: String, property: String, value: String?) -> String {
        let sel = selector.debugDescription
        let prop = property.debugDescription
        let val = (value ?? "").debugDescription
        return """
        const els = document.querySelectorAll(\(sel));
        if (!els.length) return false;
        const id = '__browsa_override_' + btoa(\(sel) + '_' + \(prop)).replace(/[^a-zA-Z0-9]/g, '');
        let rule = document.getElementById(id);
        const css = \(sel) + ' { ' + \(prop) + ': ' + \(val) + ' !important; }';
        if (!\(val)) {
          rule?.remove();
        } else if (rule) {
          rule.textContent = css;
        } else {
          rule = document.createElement('style');
          rule.id = id;
          rule.textContent = css;
          document.head.appendChild(rule);
        }
        return true;
        """
    }

    /// Removes all live overrides.
    static let clearOverrides = #"""
    document.getElementById('__browsa_dev_overrides')?.remove();
    document.querySelectorAll('[id^="__browsa_override_"]').forEach(el => el.remove());
    return true;
    """#
}
