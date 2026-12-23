import Foundation

/// JavaScript the Developer panel runs in the page's own world (`"page"`), the world the engine
/// reserves for developer tools on your own sites. Each script returns a JSON-serialisable value.
@MainActor
enum DeveloperScripts {
    // MARK: - SEO

    /// Everything about the page's `<head>`, grouped into core, publishing, social,
    /// browser, discovery, verification, and HTTP-equivalent metadata.
    static let seoMetadata = """
    const meta = (selector, attr) => {
      const el = document.head.querySelector(selector);
      return el ? (el.getAttribute(attr) || el.content || '') : null;
    };
    const allMetas = [...document.head.querySelectorAll('meta')].map(m => ({
      key: m.hasAttribute('charset') ? 'charset'
        : (m.getAttribute('name') || m.getAttribute('property') || m.httpEquiv || 'unknown'),
      value: m.content || m.getAttribute('charset') || '',
      httpEquiv: m.httpEquiv || null
    }));
    const og = allMetas.filter(m => m.key.toLowerCase().startsWith('og:'));
    const twitter = allMetas.filter(m => m.key.toLowerCase().startsWith('twitter:'));
    const article = allMetas.filter(m => m.key.toLowerCase().startsWith('article:'));
    const browserKeys = new Set([
      'theme-color', 'color-scheme', 'referrer', 'format-detection',
      'mobile-web-app-capable', 'apple-mobile-web-app-capable',
      'apple-mobile-web-app-title', 'apple-mobile-web-app-status-bar-style'
    ]);
    const browser = allMetas.filter(m => {
      const key = m.key.toLowerCase();
      return browserKeys.has(key) || key.startsWith('apple-') || key.startsWith('mobile-web-app');
    });
    const verification = allMetas.filter(m => {
      const key = m.key.toLowerCase();
      return key.includes('verification') || key.includes('domain_verify') ||
        key.includes('domain-verification') || key === 'msvalidate.01';
    });
    const httpEquiv = allMetas.filter(m => m.httpEquiv);
    const grouped = new Set([...og, ...twitter, ...article, ...browser, ...verification, ...httpEquiv]);
    const known = new Set([
      'description', 'robots', 'viewport', 'charset', 'content-type',
      'author', 'keywords', 'generator'
    ]);
    const other = allMetas.filter(m =>
      !grouped.has(m) && !known.has(m.key.toLowerCase())
    ).sort((a, b) => a.key.localeCompare(b.key));
    const discoveryRels = new Set([
      'manifest', 'sitemap', 'alternate', 'author', 'license', 'prev', 'next', 'search'
    ]);
    const discovery = [...document.head.querySelectorAll('link[rel]')].flatMap(l => {
      const rel = l.rel.toLowerCase();
      if (!discoveryRels.has(rel)) return [];
      if (rel === 'alternate' && l.hreflang) return []; // Covered by the Hreflang section.
      return [{ key: rel + (l.type ? ' (' + l.type + ')' : ''), value: l.href }];
    });
    const title = document.title || '';
    const desc = meta('meta[name="description"]', 'content');
    const canonicalEl = document.head.querySelector('link[rel="canonical"]');
    const baseEl = document.head.querySelector('base[href]');
    return {
      title,
      titleLength: title.length,
      description: desc,
      descriptionLength: desc ? desc.length : 0,
      canonical: canonicalEl ? canonicalEl.href : null,
      robots: meta('meta[name="robots"]', 'content'),
      viewport: meta('meta[name="viewport"]', 'content'),
      charset: meta('meta[charset]', 'charset') || meta('meta[http-equiv="content-type"]', 'content') || null,
      language: document.documentElement.lang || null,
      pageURL: location.href,
      baseHref: baseEl ? baseEl.href : null,
      author: meta('meta[name="author"]', 'content'),
      keywords: meta('meta[name="keywords"]', 'content'),
      generator: meta('meta[name="generator"]', 'content'),
      openGraph: og,
      twitter,
      article,
      browser,
      discovery,
      verification,
      httpEquiv,
      other
    };
    """

    /// The page's heading structure, h1 through h6, in document order.
    static let seoHeadings = """
    return [...document.querySelectorAll('h1, h2, h3, h4, h5, h6')].map(h => ({
      level: parseInt(h.tagName.substring(1), 10),
      text: h.textContent.trim().substring(0, 200),
      id: h.id || null
    })).filter(h => h.text.length > 0);
    """

    /// Every link on the page, classified as internal or external, with its anchor text.
    static let seoLinks = """
    const pageHost = location.hostname;
    const links = [...document.querySelectorAll('a[href]')].map(a => {
      let resolved;
      try { resolved = new URL(a.href, location.href); } catch { return null; }
      if (resolved.protocol !== 'http:' && resolved.protocol !== 'https:') return null;
      const isInternal = resolved.hostname === pageHost || resolved.hostname.endsWith('.' + pageHost);
      return {
        href: resolved.href,
        text: (a.textContent || '').trim().substring(0, 120),
        isInternal,
        rel: a.rel || null,
        isImage: !!a.querySelector('img')
      };
    }).filter(Boolean);
    const summary = {
      total: links.length,
      internal: links.filter(l => l.isInternal).length,
      external: links.filter(l => !l.isInternal).length,
      nofollow: links.filter(l => (l.rel || '').includes('nofollow')).length,
      imageLinks: links.filter(l => l.isImage).length,
      emptyAnchors: links.filter(l => !l.text && !l.isImage).length
    };
    return { summary, links };
    """

    /// Every image on the page with its alt text, dimensions, and loading strategy.
    static let seoImages = """
    return [...document.querySelectorAll('img')].map(img => ({
      src: img.currentSrc || img.src,
      alt: img.getAttribute('alt'),
      width: img.getAttribute('width') ? parseInt(img.getAttribute('width'), 10) : null,
      height: img.getAttribute('height') ? parseInt(img.getAttribute('height'), 10) : null,
      naturalWidth: img.naturalWidth || 0,
      naturalHeight: img.naturalHeight || 0,
      hasDimensionAttributes: !!(img.getAttribute('width') && img.getAttribute('height')),
      loading: img.getAttribute('loading') || null
    })).filter(img => img.src && !img.src.startsWith('data:'));
    """

    // MARK: - Design

    /// Every distinct colour used in the page's computed styles, with usage counts and the
    /// properties they appear on. Walks a sample of elements to keep it fast on large pages.
    static let designColors = """
    const colorProps = ['color', 'backgroundColor', 'borderTopColor', 'borderRightColor',
      'borderBottomColor', 'borderLeftColor', 'outlineColor', 'textDecorationColor',
      'caretColor', 'columnRuleColor', 'fill', 'stroke'];
    const gradientProps = ['backgroundImage', 'borderImageSource'];
    const found = new Map();
    const add = (value, prop, selector) => {
      if (!value) return;
      const matches = value.match(/rgba?\\([^)]+\\)|#[0-9a-fA-F]{3,8}\\b/g);
      if (!matches) return;
      for (const m of matches) {
        const key = m.toLowerCase();
        if (!found.has(key)) found.set(key, { hex: key, rgb: m, count: 0, sources: new Set() });
        const entry = found.get(key);
        entry.count++;
        entry.sources.add(prop);
      }
    };
    const all = document.querySelectorAll('*');
    const sample = all.length > 5000
      ? [...all].filter((_, i) => i % Math.ceil(all.length / 5000) === 0)
      : [...all];
    for (const el of sample) {
      const cs = getComputedStyle(el);
      const tag = el.tagName.toLowerCase();
      const cls = el.className && typeof el.className === 'string'
        ? '.' + el.className.trim().split(/\\s+/).join('.') : '';
      const selector = tag + cls;
      for (const prop of colorProps) add(cs[prop], prop, selector);
      for (const prop of gradientProps) {
        const v = cs[prop];
        if (v && v.includes('gradient')) add(v, prop + ' (gradient)', selector);
      }
    }
    return [...found.values()].map(e => ({
      hex: e.hex,
      rgb: e.rgb,
      count: e.count,
      sources: [...e.sources].slice(0, 6)
    })).sort((a, b) => b.count - a.count).slice(0, 80);
    """

    /// Every font family used on the page, with sizes, weights, line-heights, and letter-spacing.
    static let designTypography = """
    const found = new Map();
    const all = document.querySelectorAll('*');
    const sample = all.length > 5000
      ? [...all].filter((_, i) => i % Math.ceil(all.length / 5000) === 0)
      : [...all];
    for (const el of sample) {
      if (!el.textContent || !el.textContent.trim()) continue;
      if (['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'svg', 'path'].includes(el.tagName)) continue;
      const cs = getComputedStyle(el);
      const family = cs.fontFamily.split(',')[0].replace(/["']/g, '').trim();
      if (!family) continue;
      const size = cs.fontSize;
      const weight = cs.fontWeight;
      const lineHeight = cs.lineHeight;
      const letterSpacing = cs.letterSpacing;
      if (!found.has(family)) {
        found.set(family, {
          family, count: 0,
          sizes: new Set(), weights: new Set(),
          lineHeights: new Set(), letterSpacings: new Set()
        });
      }
      const entry = found.get(family);
      entry.count++;
      entry.sizes.add(size);
      entry.weights.add(weight);
      if (lineHeight && lineHeight !== 'normal') entry.lineHeights.add(lineHeight);
      if (letterSpacing && letterSpacing !== 'normal' && letterSpacing !== '0px') entry.letterSpacings.add(letterSpacing);
    }
    // Render a font preview via canvas: large "Aa" plus the family name set in
    // the actual font, so you can see what the typeface looks like. Mid-gray,
    // visible on light and dark backgrounds.
    const previewFor = (family, weight) => {
      try {
        const scale = 2;
        const canvas = document.createElement('canvas');
        canvas.width = 340 * scale;
        canvas.height = 52 * scale;
        const ctx = canvas.getContext('2d');
        ctx.scale(scale, scale);
        ctx.fillStyle = '#888888';
        ctx.textBaseline = 'middle';
        // Large "Aa" for letterform detail.
        ctx.font = weight + ' 36px "' + family + '", sans-serif';
        ctx.fillText('Aa', 10, 26);
        // Family name set in its own font, smaller, after the Aa.
        const aaWidth = ctx.measureText('Aa').width;
        ctx.font = weight + ' 20px "' + family + '", sans-serif';
        ctx.fillText(family, 10 + aaWidth + 14, 28);
        return canvas.toDataURL('image/png');
      } catch (e) { return null; }
    };

    return [...found.values()].map(e => ({
      family: e.family,
      count: e.count,
      sizes: [...e.sizes].sort((a, b) => parseFloat(a) - parseFloat(b)),
      weights: [...e.weights].sort(),
      lineHeights: [...e.lineHeights].sort((a, b) => parseFloat(a) - parseFloat(b)),
      letterSpacings: [...e.letterSpacings].sort(),
      preview: previewFor(e.family, [...e.weights].sort()[0] || '400')
    })).sort((a, b) => b.count - a.count).slice(0, 40);
    """

    /// Every image, icon and font the page loads, with dimensions where known.
    static let designAssets = """
    const assets = [];
    const seen = new Set();
    const add = (url, kind, w, h) => {
      if (!url || seen.has(url) || url.startsWith('data:')) return;
      seen.add(url);
      assets.push({ url, kind, width: w || null, height: h || null, size: null });
    };
    for (const img of document.querySelectorAll('img')) {
      add(img.currentSrc || img.src, 'image', img.naturalWidth, img.naturalHeight);
    }
    for (const link of document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"], link[rel="mask-icon"]')) {
      add(link.href, 'icon', null, null);
    }
    for (const link of document.querySelectorAll('link[rel="preload"][as="font"], link[rel="preload"][as="image"]')) {
      add(link.href, link.as === 'font' ? 'font' : 'image', null, null);
    }
    for (const source of document.querySelectorAll('source')) {
      add(source.src || source.srcset?.split(' ')[0], source.closest('picture') ? 'image' : 'media', null, null);
    }
    for (const video of document.querySelectorAll('video')) {
      if (video.poster) add(video.poster, 'image', null, null);
      if (video.currentSrc) add(video.currentSrc, 'video', video.videoWidth, video.videoHeight);
    }
    try {
      for (const entry of performance.getEntriesByType('resource')) {
        const url = entry.name;
        if (/\\.(woff2?|ttf|otf|eot)(\\?|$)/i.test(url)) add(url, 'font', null, null);
        else if (/\\.(png|jpe?g|gif|webp|avif|svg|ico)(\\?|$)/i.test(url)) add(url, 'image', null, null);
      }
    } catch {}
    return assets.slice(0, 200);
    """

    /// The computed styles of the element at a point, for the CSS inspector.
    /// Returns the element's tag, classes, and every computed style property.
    static func elementAt(x: Double, y: Double) -> String {
        """
        const el = document.elementFromPoint(\(x), \(y));
        if (!el) return null;
        const cs = getComputedStyle(el);
        const styles = {};
        for (const prop of cs) {
          const v = cs.getPropertyValue(prop);
          if (v) styles[prop] = v;
        }
        const rect = el.getBoundingClientRect();
        return {
          tag: el.tagName.toLowerCase(),
          id: el.id || null,
          classes: el.className && typeof el.className === 'string' ? el.className : null,
          rect: { x: rect.x, y: rect.y, width: rect.width, height: rect.height },
          styles
        };
        """
    }
}
