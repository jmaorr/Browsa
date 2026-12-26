#if os(macOS)
import BrowserEngine
import WebKit

/// Settings › Accessibility on every page. Sizes and the Tab key are WebKit's own switches; the rest is a style.
enum AccessibleStyle {
    @MainActor static let world = WKContentWorld.world(name: "BrowsaAccessibility")

    /// Puts the style on the page, changes it, or takes it away.
    static func source(_ css: String) -> String {
        let text = (try? JSONEncoder().encode(css)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        (() => {
          const css = \(text), id = 'browsa-accessibility';
          const put = () => {
            let style = document.getElementById(id);
            if (!css) { style?.remove(); return true; }
            const root = document.head || document.documentElement;
            if (!root) return false;
            if (!style) { style = document.createElement('style'); style.id = id; root.appendChild(style); }
            style.textContent = css;
            return true;
          };
          if (!put()) new MutationObserver((_, o) => { if (put()) o.disconnect(); }).observe(document, { childList: true });
        })();
        """
    }

    @MainActor static func apply(_ look: PageAccessibility, to preferences: WKPreferences) {
        preferences.minimumFontSize = CGFloat(look.smallestText)
        preferences.tabFocusesLinks = look.tabReachesLinks
    }

    /// GIFs and other moving images. Private API, so only where it answers.
    @MainActor static func moveImages(_ on: Bool, in view: WKWebView) {
        let selector = NSSelectorFromString(on ? "_playAllAnimationsWithCompletionHandler:" : "_pauseAllAnimationsWithCompletionHandler:")
        guard view.responds(to: selector) else { return }
        typealias Call = @convention(c) (AnyObject, Selector, @escaping @convention(block) () -> Void) -> Void
        unsafeBitCast(view.method(for: selector), to: Call.self)(view, selector, {})
    }
}
#endif
