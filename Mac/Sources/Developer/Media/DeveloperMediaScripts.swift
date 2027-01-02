import Foundation

/// JavaScript for the Media Gallery and Color Picker modules.
/// Uses Swift raw strings (#"..."#) so JavaScript regex backslashes pass through unchanged.
enum DeveloperMediaScripts {

    /// Every media item on the page with full metadata for the gallery.
    /// Covers: img, picture/source, CSS background-image, inline SVG, video posters, canvas.
    static let mediaGallery = #"""
    const items = [];
    const seen = new Set();

    // Extract a clean format string from a URL, handling CDN transformation
    // paths (Storyblok, Cloudinary, imgix) that embed the format mid-URL.
    const extractFormat = (url) => {
      // Storyblok: /filters:format(avif):quality(75) or /m/480x0/filters:format(webp)
      const storyblok = url.match(/filters:format\(([a-z]+)\)/i);
      if (storyblok) return storyblok[1].toLowerCase();
      // Cloudinary: /f_auto or /f_webp,q_80
      const cloudinary = url.match(/\/f_([a-z]+)/i);
      if (cloudinary) return cloudinary[1].toLowerCase();
      // imgix: ?fm=webp or &fm=avif
      const imgix = url.match(/[?&]fm=([a-z]+)/i);
      if (imgix) return imgix[1].toLowerCase();
      // Standard: extract extension from the path, stopping at / or ?
      const clean = url.split('?')[0].split('#')[0];
      const lastSegment = clean.split('/').pop() || '';
      const dotIndex = lastSegment.lastIndexOf('.');
      if (dotIndex > 0 && dotIndex < lastSegment.length - 1) {
        const ext = lastSegment.substring(dotIndex + 1).toLowerCase();
        // Only accept known image/video extensions (max 5 chars).
        if (/^[a-z0-9]{1,5}$/.test(ext)) return ext;
      }
      return null;
    };

    // Build a map of URL → file size (a cached picture has no transfer size) from performance entries.
    const sizeMap = new Map();
    try {
      for (const entry of performance.getEntriesByType('resource')) {
        if (entry.encodedBodySize > 0) {
          sizeMap.set(entry.name, entry.encodedBodySize);
        }
      }
    } catch (e) {}

    const add = (url, kind, w, h, nw, nh, selector, alt) => {
      if (!url || seen.has(url)) return;
      // Allow larger data URIs for SVGs (up to 500KB); skip huge raster data URIs.
      const isData = url.startsWith('data:');
      if (isData && url.length > (kind === 'svg' ? 500000 : 100000)) return;
      seen.add(url);
      const format = isData
        ? (url.match(/data:image\/([a-z]+)/)?.[1] || 'data')
        : extractFormat(url);
      // Estimate size: from performance entries, or from data URI length.
      let size = sizeMap.get(url) || null;
      if (!size && isData) {
        // Base64 data URI: ~0.75 bytes per character after the comma.
        const commaIdx = url.indexOf(',');
        if (commaIdx > 0) size = Math.round((url.length - commaIdx - 1) * 0.75);
      }
      items.push({
        // Don't truncate data URIs — they need the full string to render.
        // Regular URLs are truncated to keep the JSON response small.
        url: isData ? url : url.substring(0, 2000),
        kind,
        width: w || null,
        height: h || null,
        naturalWidth: nw || null,
        naturalHeight: nh || null,
        format,
        size: size || null,
        selector: selector || null,
        alt: alt || null
      });
    };

    const selectorFor = (el) => {
      if (el.id) return '#' + CSS.escape(el.id);
      const tag = el.tagName.toLowerCase();
      const cls = el.className && typeof el.className === 'string'
        ? '.' + el.className.trim().split(/\s+/).filter(Boolean).slice(0, 2).map(CSS.escape).join('.')
        : '';
      return tag + cls;
    };

    // <img> elements
    document.querySelectorAll('img').forEach((img, i) => {
      add(img.currentSrc || img.src, 'image',
        img.width, img.height, img.naturalWidth, img.naturalHeight,
        selectorFor(img), img.alt);
    });

    // <picture> sources
    document.querySelectorAll('picture source').forEach(src => {
      const srcset = src.srcset?.split(',')[0]?.trim().split(' ')[0];
      if (srcset) add(srcset, 'image', null, null, null, null, selectorFor(src), null);
    });

    // CSS background-images
    const all = document.querySelectorAll('*');
    const sample = all.length > 3000
      ? [...all].filter((_, i) => i % Math.ceil(all.length / 3000) === 0)
      : [...all];
    for (const el of sample) {
      const bg = getComputedStyle(el).backgroundImage;
      if (bg && bg !== 'none') {
        const matches = bg.match(/url\(["']?([^"')]+)["']?\)/g);
        if (matches) {
          for (const m of matches) {
            const url = m.replace(/url\(["']?/, '').replace(/["']?\)/, '');
            if (!url.startsWith('data:') || url.length < 50000) {
              add(url, 'background', el.clientWidth, el.clientHeight, null, null, selectorFor(el), null);
            }
          }
        }
      }
    }

    // Inline SVGs — stored as data URIs. The thumbnail cache renders them
    // via canvas on demand (AsyncImage can't handle SVG natively).
    document.querySelectorAll('svg').forEach((svg) => {
      const rect = svg.getBoundingClientRect();
      if (rect.width > 0 && rect.height > 0) {
        try {
          const serializer = new XMLSerializer();
          const svgStr = serializer.serializeToString(svg);
          // Use TextEncoder for proper UTF-8 → base64 encoding.
          const bytes = new TextEncoder().encode(svgStr);
          let binary = '';
          for (const b of bytes) binary += String.fromCharCode(b);
          const dataUri = 'data:image/svg+xml;base64,' + btoa(binary);
          add(dataUri, 'svg',
            Math.round(rect.width), Math.round(rect.height), null, null,
            selectorFor(svg), null);
        } catch (e) { /* skip unrenderable SVG */ }
      }
    });

    // Video posters and sources
    document.querySelectorAll('video').forEach(video => {
      if (video.poster) add(video.poster, 'image', null, null, null, null, selectorFor(video), null);
      if (video.currentSrc) add(video.currentSrc, 'video',
        video.clientWidth, video.clientHeight, video.videoWidth, video.videoHeight,
        selectorFor(video), null);
    });

    // Canvas snapshots
    document.querySelectorAll('canvas').forEach(canvas => {
      try {
        const dataUrl = canvas.toDataURL('image/png');
        if (dataUrl.length < 500000) {
          add(dataUrl, 'canvas', canvas.width, canvas.height, canvas.width, canvas.height,
            selectorFor(canvas), null);
        }
      } catch (e) { /* tainted canvas */ }
    });

    // Icons
    document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]').forEach(link => {
      add(link.href, 'icon', null, null, null, null, null, null);
    });

    return items.slice(0, 300);
    """#

    /// Downloads a media item by fetching it and returning base64 data.
    static func fetchAsBase64(url: String) -> String {
        let u = url.debugDescription
        return """
        (async () => {
          try {
            const response = await fetch(\(u));
            if (!response.ok) return null;
            const blob = await response.blob();
            return new Promise((resolve) => {
              const reader = new FileReader();
              reader.onloadend = () => resolve(reader.result);
              reader.readAsDataURL(blob);
            });
          } catch (e) {
            return null;
          }
        })()
        """
    }

    /// Converts an SVG data URI to a PNG at the given size using canvas.
    static func svgToPNG(svgDataURI: String, width: Int, height: Int) -> String {
        let uri = svgDataURI.debugDescription
        return """
        (async () => {
          return new Promise((resolve) => {
            const img = new Image();
            img.onload = () => {
              const canvas = document.createElement('canvas');
              canvas.width = \(width);
              canvas.height = \(height);
              const ctx = canvas.getContext('2d');
              ctx.drawImage(img, 0, 0, \(width), \(height));
              resolve(canvas.toDataURL('image/png'));
            };
            img.onerror = () => resolve(null);
            img.src = \(uri);
          });
        })()
        """
    }

    /// Exports a canvas element as a data URL in the given format.
    static func canvasToDataURL(selector: String, format: String) -> String {
        let sel = selector.debugDescription
        let fmt = format.debugDescription
        return """
        (() => {
          const canvas = document.querySelector(\(sel));
          if (!canvas || canvas.tagName !== 'CANVAS') return null;
          try {
            return canvas.toDataURL('image/\(fmt)');
          } catch (e) {
            return null; // tainted canvas
          }
        })()
        """
    }

    /// Converts an image URL to a different format via canvas.
    /// Supports png, jpeg, webp. Returns a data URL or null on failure.
    static func convertFormat(url: String, format: String, quality: Double = 0.92) -> String {
        let u = url.debugDescription
        let fmt = format.debugDescription
        return """
        (async () => {
          return new Promise((resolve) => {
            const img = new Image();
            img.crossOrigin = 'anonymous';
            img.onload = () => {
              try {
                const canvas = document.createElement('canvas');
                canvas.width = img.naturalWidth;
                canvas.height = img.naturalHeight;
                const ctx = canvas.getContext('2d');
                // JPEG doesn't support transparency — fill white first.
                if (\(fmt) === 'jpeg') {
                  ctx.fillStyle = '#FFFFFF';
                  ctx.fillRect(0, 0, canvas.width, canvas.height);
                }
                ctx.drawImage(img, 0, 0);
                resolve(canvas.toDataURL('image/\(fmt)', \(quality)));
              } catch (e) { resolve(null); }
            };
            img.onerror = () => resolve(null);
            img.src = \(u);
          });
        })()
        """
    }

    /// Fetches the Content-Length header for a URL to estimate file size.
    static func estimateSize(url: String) -> String {
        let u = url.debugDescription
        return """
        (async () => {
          try {
            const response = await fetch(\(u), { method: 'HEAD' });
            const len = response.headers.get('content-length');
            return len ? parseInt(len, 10) : null;
          } catch (e) {
            return null;
          }
        })()
        """
    }

}
