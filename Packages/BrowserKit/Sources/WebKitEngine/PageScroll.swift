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
      var last = window.scrollY || 0, scheduled = 0;
      function report() {
        scheduled = 0;
        var y = window.scrollY || 0, d = y - last;
        if (!d) return;
        last = y;
        try { webkit.messageHandlers.\(messageName).postMessage(d); } catch (e) {}
      }
      window.addEventListener('scroll', function () {
        if (scheduled) return;
        scheduled = setTimeout(report, 50);
      }, { passive: true });
    })();
    """
}
#endif
