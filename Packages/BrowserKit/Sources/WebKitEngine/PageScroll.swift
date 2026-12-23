#if os(macOS)
import WebKit

/// Tells the app when a page's main frame scrolls, so a floating address bar can tuck itself
/// away on the way down and come back on the way up. macOS's WKWebView keeps no AppKit scroll
/// view in its hierarchy to watch, so the report comes from a small script in its own world, out
/// of the page's reach: scroll deltas, coalesced on a short timer (not requestAnimationFrame,
/// which a window that isn't rendering never fires, leaving the report pending forever).
enum PageScroll {
    @MainActor static let world = WKContentWorld.world(name: "browsa.scroll")
    static let messageName = "browsaScroll"

    @MainActor static var script: WKUserScript {
        WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world)
    }

    final class Handler: NSObject, WKScriptMessageHandler {
        private let onScroll: @MainActor (WKWebView, Double) -> Void

        init(onScroll: @escaping @MainActor (WKWebView, Double) -> Void) {
            self.onScroll = onScroll
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let delta = message.body as? Double, let webView = message.webView else { return }
            MainActor.assumeIsolated { onScroll(webView, delta) }
        }
    }

    private static let source = """
    (function () {
      if (window.__browsaScroll) return;
      window.__browsaScroll = true;
      // Capture phase also sees overflow containers, whose scroll events do not bubble to window.
      var last = new WeakMap(), pending = 0, scheduled = 0;
      var initialY = window.scrollY || 0;
      last.set(window, initialY);
      last.set(document, initialY);
      function position(target) {
        if (target === window || target === document || target === document.scrollingElement) {
          var root = document.documentElement, body = document.body;
          return window.scrollY || (root ? root.scrollTop : 0) || (body ? body.scrollTop : 0) || 0;
        }
        return target && target.nodeType === 1 ? target.scrollTop || 0 : null;
      }
      function report() {
        scheduled = 0;
        var d = pending;
        pending = 0;
        if (!d) return;
        try { webkit.messageHandlers.\(messageName).postMessage(d); } catch (e) {}
      }
      window.addEventListener('scroll', function (event) {
        var target = event.target || document;
        var y = position(target);
        if (y === null) return;
        // Document, window and scrollingElement can alternate as event targets; they are one position.
        var key = (target === window || target === document || target === document.scrollingElement) ? document : target;
        var previous = last.has(key) ? last.get(key) : 0;
        last.set(key, y);
        // Past either end the page is rubber-banding, and the spring back would read as a scroll
        // the other way: pulling down at the top would show the bar and the bounce hide it again.
        // So only movement inside the scrollable range counts, plus the pull past the top itself
        // (a reveal); the bounce back to the top or the bottom counts as nothing.
        var max = key === document
          ? Math.max(0, (document.scrollingElement || document.documentElement).scrollHeight - window.innerHeight)
          : Math.max(0, target.scrollHeight - target.clientHeight);
        var clamp = function (v) { return Math.min(Math.max(v, 0), max); };
        var d = clamp(y) - clamp(previous);
        if (y < 0 && y < previous) d = y - previous;
        if (!d) return;
        pending += d;
        if (!scheduled) scheduled = setTimeout(report, 50);
      }, { passive: true, capture: true });
    })();
    """
}
#endif
