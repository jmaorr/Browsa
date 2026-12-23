#if os(macOS)
import AppKit
import WebKit
import BrowserEngine

/// An extension's toolbar popup, in a popover of Browsa's own.
///
/// WebKit offers a popover of its own (`WKWebExtension.Action.popupPopover`), and it works for most
/// extensions, but for some the popup's messages never reach the extension's background and the
/// popup waits on a spinner for ever (Bitwarden), while the same page in a view built from the
/// extension's configuration talks to its background fine. So the page is loaded here, in such a
/// view. Sized as Chrome sizes a popup: to its content, 25 to 800 points wide and up to 600 tall.
/// `window.close()` closes it; windows it opens become tabs.
///
/// The approach is Search's (Office Commun, MIT, ExtensionPopup.swift).
@available(macOS 15.4, *)
@MainActor
final class ExtensionPopup: NSObject, WKUIDelegate, WKNavigationDelegate, NSPopoverDelegate {
    static let shared = ExtensionPopup()

    private var popover: NSPopover?
    private var web: WKWebView?
    private var measuring: Timer?
    private var ticks = 0
    private weak var host: (any EngineExtensionHost)?
    static let initialSize = NSSize(width: 360, height: 240)
    private static var lastSize: [String: NSSize] = [:]
    private var extensionID = ""
    /// The largest size above the placeholder this popup has needed. A page that rewrites its own
    /// dimensions when the view resizes (Proton Pass) must not collapse a declared larger popup on a
    /// later measurement. Popups within the placeholder keep following the page either way.
    private var sizeFloor: NSSize?
    /// The page's own background behind the popover's frame and arrow, so the frame doesn't show the
    /// system popover colour around a page that paints itself differently (Proton Pass is near-black).
    private var frameTint: NSView?
    private var pageColor: NSColor?
    /// The popup the person last closed by clicking outside it, and when.
    private var lastClosed: (id: String, at: Date)?

    /// The popup as WebKit knows it: a tab-like page of the window in front (Chrome gives a popup no
    /// tab, but WebKit routes a page's messages through one).
    private var tab: PopupTab?
    private weak var extensions: WebKitExtensions?

    func show(_ url: URL, for context: WKWebExtensionContext, from anchor: NSView, host: (any EngineExtensionHost)?,
              extensions: WebKitExtensions?) {
        close()
        guard let configuration = context.webViewConfiguration else { return }
        self.host = host
        self.extensions = extensions
        extensionID = context.uniqueIdentifier
        let cached = Self.lastSize[extensionID]
        let size = cached ?? Self.initialSize
        if let cached, Self.isLargerThanInitial(cached) { sizeFloor = cached } else { sizeFloor = nil }
        // As in Chrome, a popup may use sound without another click (Shazam listens as it opens).
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let web = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        web.uiDelegate = self
        web.navigationDelegate = self
        web.load(URLRequest(url: url))

        // The page is the popover's whole content, so it always fills it; opaque white behind it,
        // as Chrome paints a popup, rather than the popover's translucent material.
        web.underPageBackgroundColor = .white
        let controller = NSViewController()
        controller.view = web
        controller.preferredContentSize = size
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = size
        popover.behavior = .transient
        popover.delegate = self
        self.web = web
        self.popover = popover
        let tab = PopupTab(web: web, window: extensions?.frontWindow())
        self.tab = tab
        extensions?.controller.didOpenTab(tab)
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        // Followed as it fills in (a list arriving from the background), for as long as it's open.
        measuring = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.measure() }
        }
    }

    func isShowing(_ id: String) -> Bool { popover?.isShown == true && extensionID == id }

    #if DEBUG
    /// Debug checks: the open popup's page.
    var debugWeb: WKWebView? { web }
    #endif

    /// Whether a click on this extension's button should only close its popup, as a second click does in
    /// Chrome and Safari. A transient popover closes on the mouse-down outside it, which is the button's
    /// own click, before the button's action runs: so a popup that closed a moment ago from that same
    /// click counts as open.
    func dismissesOnToggle(_ id: String) -> Bool {
        if popover?.isShown == true, extensionID == id {
            close()
            return true
        }
        if let last = lastClosed, last.id == id, Date().timeIntervalSince(last.at) < 0.4 {
            lastClosed = nil
            return true
        }
        return false
    }

    func close() {
        frameTint = nil
        pageColor = nil
        measuring?.invalidate()
        measuring = nil
        forgetTab()
        let closing = popover
        popover = nil
        web?.navigationDelegate = nil
        web?.uiDelegate = nil
        web = nil
        closing?.performClose(nil)
    }

    /// The size Chrome would give the page: its own width (or its narrowest), and its height laid out
    /// at that width, within 25-800 x 25-600. Search's measure (Office Commun, MIT, ExtensionPopup.swift).
    static let preferred = """
    () => {
      const d = document.documentElement, v = document.compatMode === "BackCompat" ? document.body : d;
      if (!v) return null;
      const m = window.__browsaSizing || (window.__browsaSizing = {});
      const saved = d.getAttribute("style");
      const back = () => saved === null ? d.removeAttribute("style") : d.setAttribute("style", saved);
      // The overflow the view takes: the root's, or the body's handed up.
      const root = getComputedStyle(d), body = document.body && getComputedStyle(document.body);
      const view = root.overflowX === "visible" && root.overflowY === "visible" && body ? body : root;
      const bar = innerWidth - v.clientWidth, barAcross = innerHeight - v.clientHeight;
      const across = view.overflowX === "scroll" ? barAcross : 0;
      let gutter = view.overflowY === "scroll" ? bar : 0;
      const box = d.getBoundingClientRect();
      // A width the page sets for itself shows as one the view doesn't
      // have, excluding its scrollbar; one equal to the view is either
      // filling it or the width it was given last time, remembered.
      let w;
      if (Math.abs(box.width - v.clientWidth) > 1) w = m.w = box.width;
      else if (m.w && Math.abs(m.w - v.clientWidth) <= 1) w = m.w;
      else {
        d.style.setProperty("width", "min-content", "important");
        const narrowest = d.getBoundingClientRect().width;
        back();
        w = narrowest >= 100 ? narrowest : Math.max(narrowest, d.scrollWidth);
      }
      let width;
      const lay = () => {
        back();
        width = Math.min(800, Math.max(25, Math.ceil(w + gutter)));
        d.style.setProperty("width", (width - gutter) + "px", "important");
        let h = d.getBoundingClientRect().height;
        if (Math.abs(h - innerHeight) > 1) m.h = h;
        else if (m.h && Math.abs(m.h - innerHeight) <= 1) h = m.h;
        else {
          d.style.setProperty("height", "auto", "important");
          d.style.setProperty("min-height", "0", "important");
          h = d.getBoundingClientRect().height;
        }
        return h;
      };
      let h = lay();
      // Taller than the popup: it scrolls, and a scroll bar shown always
      // takes its room across.
      if (gutter !== bar && h + across > 600) { gutter = bar; h = lay(); }
      back();
      return [width, Math.min(600, Math.max(25, Math.ceil(h + across)))];
    }
    """

    static func isLargerThanInitial(_ size: NSSize) -> Bool {
        size.width > initialSize.width || size.height > initialSize.height
    }

    private static func union(_ a: NSSize, _ b: NSSize) -> NSSize {
        NSSize(width: max(a.width, b.width), height: max(a.height, b.height))
    }

    static func measuredSize(width: Double, height: Double, now: NSSize, either: Bool, floor: NSSize?) -> NSSize {
        let measured = NSSize(width: width, height: height)
        var wanted = either ? measured : union(now, measured)
        if let floor { wanted = union(wanted, floor) }
        return wanted
    }

    static func updatedFloor(_ current: NSSize?, applying size: NSSize) -> NSSize? {
        guard isLargerThanInitial(size) else { return current }
        return current.map { union($0, size) } ?? size
    }

    private func measure() {
        guard let web, let popover else { return }
        ticks += 1
        // Every quarter second: for its first two seconds the popup follows the page either way, then
        // only grows, so a page that settles doesn't set it rocking; after six seconds, once a second.
        if ticks > 24, ticks % 4 != 0 { return }
        let either = ticks <= 8
        web.evaluateJavaScript(Self.topColor) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, popover === self.popover, let css = value as? String,
                      let color = Self.color(css: css) else { return }
                self.tintFrame(color)
            }
        }
        web.evaluateJavaScript("(\(Self.preferred))()") { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, popover === self.popover, let pair = value as? [Double], pair.count == 2 else { return }
                let now = popover.contentSize
                let wanted = Self.measuredSize(width: pair[0], height: pair[1], now: now,
                                               either: either, floor: self.sizeFloor)
                self.apply(wanted)
            }
        }
    }

    /// The background colour at the top middle of the page, where the arrow joins it: the first element
    /// up from the one there that paints a background, else the body's or the root's.
    static let topColor = """
    (() => {
      const clear = c => !c || c === "transparent" || /rgba\\([^)]*,\\s*0\\)$/.test(c);
      let e = document.elementFromPoint(innerWidth / 2, 2);
      for (; e; e = e.parentElement) {
        const c = getComputedStyle(e).backgroundColor;
        if (!clear(c)) return c;
      }
      for (const e of [document.body, document.documentElement]) {
        if (!e) continue;
        const c = getComputedStyle(e).backgroundColor;
        if (!clear(c)) return c;
      }
      return null;
    })()
    """

    /// `rgb(r, g, b)` or `rgba(r, g, b, a)` as computed style gives it; nil for anything else.
    static func color(css: String) -> NSColor? {
        guard let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close].split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count >= 4 ? parts[3] : 1
        guard alpha > 0.9 else { return nil }
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: 1)
    }

    /// Paints the popover's frame (arrow included) in the page's colour, and matches its appearance so
    /// the frame's edge suits it: dark for a dark page, light for a light one.
    private func tintFrame(_ color: NSColor) {
        guard let popover, pageColor != color,
              let frame = popover.contentViewController?.view.window?.contentView?.superview else { return }
        pageColor = color
        web?.underPageBackgroundColor = color
        let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
        popover.appearance = NSAppearance(named: luminance < 0.5 ? .darkAqua : .aqua)
        let tint = frameTint ?? {
            let view = NSView(frame: frame.bounds)
            view.autoresizingMask = [.width, .height]
            view.wantsLayer = true
            frame.addSubview(view, positioned: .below, relativeTo: nil)
            frameTint = view
            return view
        }()
        tint.layer?.backgroundColor = color.cgColor
    }

    private func apply(_ size: NSSize) {
        guard let popover else { return }
        guard abs(size.width - popover.contentSize.width) > 1 || abs(size.height - popover.contentSize.height) > 1 else { return }
        sizeFloor = Self.updatedFloor(sizeFloor, applying: size)
        popover.contentViewController?.preferredContentSize = size
        popover.contentSize = size
        Self.lastSize[extensionID] = size
    }

    /// The document is built: the moment Chrome sizes a popup, before the page's scripts look at the
    /// room they have (WebKit tells a navigation delegate that has this method).
    @objc(_webView:navigationDidFinishDocumentLoad:)
    func webView(_ webView: WKWebView, navigationDidFinishDocumentLoad navigation: WKNavigation?) {
        guard webView === web else { return }
        ticks = 0
        measure()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === web else { return }
        measure()
    }

    // MARK: WKUIDelegate

    func webViewDidClose(_ webView: WKWebView) { close() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { _ = host?.openExtensionTab(url: url, windowID: nil, active: true) }
        return nil
    }

    // MARK: WKNavigationDelegate

    /// A link the popup follows to the web opens in a tab, as in Chrome, and the popup closes.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, navigationAction.targetFrame?.isMainFrame ?? true,
              url.scheme == "http" || url.scheme == "https" else { return .allow }
        _ = host?.openExtensionTab(url: url, windowID: nil, active: true)
        close()
        return .cancel
    }

    // MARK: NSPopoverDelegate

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        lastClosed = (extensionID, .now)
        frameTint = nil
        pageColor = nil
        measuring?.invalidate()
        measuring = nil
        forgetTab()
        popover = nil
        web = nil
    }

    private func forgetTab() {
        if let tab { extensions?.controller.didCloseTab(tab, windowIsClosing: false) }
        tab = nil
    }

    #if DEBUG
    /// The popover's window, for the compat harness's pictures.
    var debugWindow: NSWindow? { popover?.contentViewController?.view.window }
    #endif
}

/// The popup as a tab for WebKit's extension messaging (Search's PopupPage).
@available(macOS 15.4, *)
@MainActor
final class PopupTab: NSObject, WKWebExtensionTab {
    weak var web: WKWebView?
    let owner: ExtensionWindow?

    init(web: WKWebView, window: ExtensionWindow?) {
        self.web = web
        self.owner = window
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { NSNotFound }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func title(for context: WKWebExtensionContext) -> String? { web?.title }
    func url(for context: WKWebExtensionContext) -> URL? { web?.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(web?.isLoading ?? false) }
    func isSelected(for context: WKWebExtensionContext) -> Bool { false }
    func close(for context: WKWebExtensionContext) async throws { ExtensionPopup.shared.close() }
}
#endif
