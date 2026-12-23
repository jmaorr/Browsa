import WebKit

/// Sends a site's own fullscreen button to the system video player, as Safari on iPhone does.
///
/// Element fullscreen is off on iOS (see `WebViewPool`), so `requestFullscreen` doesn't exist.
/// Sites that check for it then do one of two things: call the video's
/// `webkitEnterFullscreen()` (the system player, which is what we want), or, more often with a
/// desktop site, blow their player up to fill the page with CSS, which is what Browsa showed.
/// This script answers `requestFullscreen` on any element by handing the video in it (or the
/// main video on the page) to the system player, with picture in picture, AirPlay and the system
/// scrubber, and says fullscreen is available (when the page has a video, or says it will) so sites
/// take that path. It runs in every frame, because embedded players (YouTube, Vimeo) live in iframes.
@MainActor enum NativeVideoFullscreen {
    static let script = WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    private static let source = """
    (function () {
      if (window.__browsaNativeVideo) return;
      window.__browsaNativeVideo = true;
      if (!window.HTMLVideoElement || !HTMLVideoElement.prototype.webkitEnterFullscreen) return;
      var slice = Array.prototype.slice;
      function area(v) { var r = v.getBoundingClientRect(); return r.width * r.height; }
      // Every video under a node, including those a player keeps in a component of its own (a shadow root).
      function videosIn(node) {
        var found = slice.call(node.querySelectorAll('video'));
        if (node.shadowRoot) found = found.concat(videosIn(node.shadowRoot));
        node.querySelectorAll('*').forEach(function (el) { if (el.shadowRoot) found = found.concat(videosIn(el.shadowRoot)); });
        return found;
      }
      // The video in the element the site wanted fullscreen, or failing that the main one on the
      // page: playing first, then the biggest.
      function videoFor(el) {
        if (el instanceof HTMLVideoElement) return el;
        var list = el && el.querySelectorAll ? videosIn(el) : [];
        if (!list.length) list = videosIn(document);
        list = list.filter(function (v) { return area(v) > 0; });
        list.sort(function (a, b) { return (a.paused - b.paused) || (area(b) - area(a)); });
        return list[0] || null;
      }
      function enter() {
        var v = videoFor(this);
        if (v) {
          // Some sites switch picture in picture off, which takes its button out of the system player too.
          v.removeAttribute('disablepictureinpicture');
          try { v.webkitEnterFullscreen(); return Promise.resolve(); } catch (e) {}
        }
        return Promise.reject(new TypeError('Fullscreen is not available for this element'));
      }
      function playing() {
        return videosIn(document).filter(function (v) { return v.webkitDisplayingFullscreen; })[0] || null;
      }
      function exit() {
        var v = playing();
        if (v) v.webkitExitFullscreen();
        return Promise.resolve();
      }
      function define(proto, names, descriptor) {
        names.forEach(function (n) {
          try { Object.defineProperty(proto, n, Object.assign({ configurable: true }, descriptor)); } catch (e) {}
        });
      }
      define(Element.prototype, ['requestFullscreen', 'webkitRequestFullscreen', 'webkitRequestFullScreen'],
             { value: enter, writable: true });
      define(Document.prototype, ['exitFullscreen', 'webkitExitFullscreen', 'webkitCancelFullScreen'],
             { value: exit, writable: true });
      // Only with a video to hand over, so games, slides and maps still see no fullscreen and keep
      // their own fallback. Players often ask once, before they've made their video, so a page that
      // says it's about a video, or is a player embedded in another page, counts from the start.
      var hasHadVideo = false;
      function expectsVideo() {
        if (hasHadVideo) return true;
        hasHadVideo = !!document.querySelector('video, meta[property^="og:video"], meta[name="twitter:player"]')
          || (window !== window.top && /(^|[/.])(embed|player|video)s?([/.]|$)/i.test(location.hostname + location.pathname))
          || (document.readyState !== 'loading' && videosIn(document).length > 0);
        return hasHadVideo;
      }
      define(Document.prototype, ['fullscreenEnabled', 'webkitFullscreenEnabled'],
             { get: expectsVideo });
    })();
    """
}
