#if os(macOS)
import AppKit
import WebKit
import CoreServices
import Security
import BrowserEngine
import CryptoKit
import BrowserCore

/// One WKWebView, behind the engine-neutral `EnginePage`.
@MainActor
public final class WebKitPage: NSObject, EnginePage {
    public let id = UUID()
    public let state = PageState()
    public weak var delegate: (any EnginePageDelegate)?
    let webView: BrowsaWebView
    let profile: BrowsingProfile
    private(set) weak var engine: WebKitEngine?
    private var observations: [NSKeyValueObservation] = []
    /// Set while a restored session hasn't shown a page yet. WebKit can sit on a restored history
    /// entry forever (reload just retries it), where a fresh load of the same address works.
    private var awaitingRestore = false
    /// The last ⌘-click / middle-click whose new tab this page's `decidePolicyFor` already opened
    /// (the navigation was cancelled there). WebKit on macOS 27 can still call `createWebViewWith`
    /// for the same navigation afterwards; that call must not open a second, blank tab.
    private var handledNewTab: (url: URL, at: Date)?
    /// Set on a popup between WebKit asking for its web view and the popup's first main-frame load.
    /// That load is what the popup was made for, so it stays here even when WebKit reports it as a
    /// new-tab gesture (Open Link in New Tab arrives as a link click with button 2).
    private var isAwaitingPopupLoad = false
    /// The certificate each site ("host:port") last showed this page, so a certificate failure can
    /// say which one was refused. Cleared with each new document.
    private var seenCertificates: [String: String] = [:]
    /// The committed main-frame URL and the provisional one, when a navigation is in flight.
    /// Authentication challenges also arrive for subresources, so these identify the site whose
    /// chain may be shown in the address bar.
    private var mainFrameURL: URL?
    private var pendingMainFrameURL: URL?
    /// The http:// address being tried over https, when it mustn't load as written.
    private var upgrading: URL?
    /// The provisional main-frame load that owns pendingMainFrameURL and suspendedConnection.
    /// Identity matters: an older load can fail after a newer one has started.
    private var provisionalNavigation: WKNavigation?
    private var provisionalURL: URL?
    /// The visible document's connection, held while a provisional navigation replaces it. A
    /// cancelled load can then restore exactly what was on screen instead of losing its chain.
    private struct SuspendedConnection {
        let url: URL?
        let chain: CertificateChain?
        let isSecure: Bool
        let exceptionGranted: Bool
    }
    private var suspendedConnection: SuspendedConnection?

    public var view: NSView { webView }

    private func suspendConnection() {
        guard suspendedConnection == nil else { return }
        suspendedConnection = SuspendedConnection(url: mainFrameURL ?? webView.url ?? state.url,
                                                  chain: state.certificateChain,
                                                  isSecure: state.isSecure,
                                                  exceptionGranted: state.certificateExceptionGranted)
    }

    private func clearConnectionForProvisionalNavigation() {
        suspendConnection()
        state.certificateChain = nil
        state.isSecure = false
        state.certificateExceptionGranted = false
    }

    /// WebKit leaves the navigation out for some loads it starts itself (back and forward from its page cache).
    /// Those count as the current one.
    private func isCurrentProvisional(_ navigation: WKNavigation?) -> Bool {
        guard let navigation, let active = provisionalNavigation else { return true }
        return active === navigation
    }

    private func clearProvisional(_ navigation: WKNavigation?) {
        guard navigation == nil || provisionalNavigation === navigation else { return }
        provisionalNavigation = nil
        provisionalURL = nil
    }

    private func restoreSuspendedConnection() {
        // A newer provisional load owns the suspended state; never restore over it.
        guard provisionalNavigation == nil, let suspended = suspendedConnection else { return }
        pendingMainFrameURL = nil
        mainFrameURL = suspended.url ?? webView.url ?? mainFrameURL
        state.certificateChain = suspended.chain
        state.certificateExceptionGranted = suspended.exceptionGranted
        // Once WebKit has stopped, its current value is authoritative for the document still up.
        state.isSecure = webView.isLoading ? suspended.isSecure : webView.hasOnlySecureContent
        suspendedConnection = nil
        validateCertificateChain()
    }

    private func noteMainFrameNavigation(_ url: URL, clearCertificate: Bool = false) {
        pendingMainFrameURL = url
        if clearCertificate { clearConnectionForProvisionalNavigation() }
    }

    private func cancelPendingNavigation(_ url: URL) {
        upgrading = nil
        guard pendingMainFrameURL == url else { return }
        if provisionalNavigation != nil {
            // This policy decision belongs to a newer request, while an older provisional load
            // still owns the visible document's suspended state. Put its URL back and let its
            // own commit/failure callback finish the transition.
            pendingMainFrameURL = provisionalURL ?? webView.url ?? mainFrameURL
            return
        }
        pendingMainFrameURL = nil
        if suspendedConnection != nil { restoreSuspendedConnection() }
    }

    private func validateCertificateChain() {
        guard let chain = state.certificateChain else { return }
        let url = pendingMainFrameURL ?? mainFrameURL
        if let url, Self.isMainSite(host: chain.host, port: chain.port, url: url) { return }
        state.certificateChain = nil
    }

    init(configuration: WKWebViewConfiguration, engine: WebKitEngine, profile: BrowsingProfile) {
        self.engine = engine
        self.profile = profile
        webView = BrowsaWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.allowsLinkPreview = true
        if #available(macOS 13.3, *) { webView.isInspectable = true }
        observe()
    }

    private func observe() {
        let state = self.state
        observations = [
            webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let u = wv.url else { return }
                    state.url = u
                    guard let self else { return }
                    // KVO is the earliest reliable redirect-target signal. Keep the provisional
                    // site current so its auth challenge is not matched against the previous page.
                    if self.pendingMainFrameURL != nil || self.suspendedConnection != nil {
                        // Follow redirects for the active load, but don't let a newer policy
                        // request overwrite the URL owned by that load.
                        if self.provisionalNavigation != nil,
                           self.pendingMainFrameURL == nil || self.pendingMainFrameURL == self.provisionalURL {
                            self.provisionalURL = u
                        }
                        self.pendingMainFrameURL = u
                    } else if self.mainFrameURL == nil {
                        self.mainFrameURL = u
                    }
                }
            },
            webView.observe(\.title, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.title = wv.title ?? "" }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.progress = wv.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.isLoading = wv.isLoading }
            },
            webView.observe(\.canGoBack, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.canGoForward = wv.canGoForward }
            },
            webView.observe(\.hasOnlySecureContent, options: [.initial, .new]) { wv, _ in
                MainActor.assumeIsolated { state.isSecure = wv.hasOnlySecureContent }
            },
            webView.observe(\.cameraCaptureState, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.isCapturingMedia = wv.cameraCaptureState == .active || wv.microphoneCaptureState == .active }
            },
            webView.observe(\.microphoneCaptureState, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.isCapturingMedia = wv.cameraCaptureState == .active || wv.microphoneCaptureState == .active }
            },
            webView.observe(\.themeColor, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { state.themeColor = wv.themeColor?.cgColor }
            },
            webView.observe(\.cameraCaptureState, options: [.new]) { wv, _ in
                MainActor.assumeIsolated {
                    state.isCapturing = wv.cameraCaptureState != .none || wv.microphoneCaptureState != .none
                    state.camera = CaptureState(wv.cameraCaptureState)
                }
            },
            webView.observe(\.microphoneCaptureState, options: [.new]) { wv, _ in
                MainActor.assumeIsolated {
                    state.isCapturing = wv.cameraCaptureState != .none || wv.microphoneCaptureState != .none
                    state.microphone = CaptureState(wv.microphoneCaptureState)
                }
            },
        ]
    }

    /// What each frame last said about sound and typing.
    private var frameActivity = PageActivity.Frames()

    /// A frame's activity script reported in.
    func activityChanged(_ report: PageActivity.Report) {
        frameActivity.update(report)
        updateActivity()
    }

    private func updateActivity() {
        let media = frameActivity.media, typed = frameActivity.hasTypedText
        if state.isPlayingAudio != media.isAudible { state.isPlayingAudio = media.isAudible }
        if state.hasUnsavedInput != typed { state.hasUnsavedInput = typed }
        if state.media != media { state.media = media }
    }

    // MARK: Media

    public func media(_ action: MediaAction) { frameActivity.perform(action, in: webView) }

    // MARK: EnginePage

    public func load(_ url: URL) {
        awaitingRestore = false
        noteMainFrameNavigation(url, clearCertificate: true)
        webView.load(URLRequest(url: url))
    }

    /// From the site itself, never the cache.
    func loadFresh(_ url: URL) {
        awaitingRestore = false
        noteMainFrameNavigation(url, clearCertificate: true)
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    public func loadHTML(_ html: String, baseURL: URL?) {
        if let baseURL { noteMainFrameNavigation(baseURL, clearCertificate: true) }
        else {
            clearConnectionForProvisionalNavigation()
            mainFrameURL = nil
            pendingMainFrameURL = nil
        }
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    public func reload() {
        if awaitingRestore, let url = webView.url ?? state.url {
            // The restored entry never loaded: start over with a plain request instead.
            awaitingRestore = false
            webView.stopLoading()
            load(url)
        } else if webView.url != nil { webView.reload() }
        else if let url = state.url { load(url) }
    }

    public func reloadFromOrigin() { webView.reloadFromOrigin() }
    public func stopLoading() { webView.stopLoading() }
    public func goBack() { webView.goBack() }
    public func goForward() { webView.goForward() }

    public var zoom: Double {
        get { webView.pageZoom }
        set { webView.pageZoom = newValue }
    }

    public var customUserAgent: String? {
        get { webView.customUserAgent }
        set { if webView.customUserAgent != newValue { webView.customUserAgent = newValue } }
    }

    public func find(_ text: String, backwards: Bool) async -> Bool {
        guard !text.isEmpty else { clearFind(); return false }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        let found = (try? await webView.find(text, configuration: config).matchFound) ?? false
        // WebKit marks the match only as a selection, which goes grey while the find field has
        // focus, so it looked like nothing was found. Paint it with a CSS custom highlight too.
        _ = try? await webView.evaluateJavaScript(found ? Self.highlightMatch : Self.clearHighlight,
                                                  contentWorld: .defaultClient)
        return found
    }

    public func findMatches(_ text: String) async -> FindMatches? {
        guard !text.isEmpty,
              let result = try? await webView.callAsyncJavaScript(Self.countMatches, arguments: ["q": text],
                                                                   contentWorld: .defaultClient) as? [Int],
              result.count == 3 else { return nil }
        return FindMatches(current: result[0], total: result[1], capped: result[2] == 1)
    }

    public func clearFind() {
        webView.evaluateJavaScript("window.getSelection().removeAllRanges();" + Self.clearHighlight,
                                   in: nil, in: .defaultClient)
    }

    private static let highlightMatch = """
        (() => {
          const sel = getSelection();
          if (!sel.rangeCount || !window.CSS || !CSS.highlights) return;
          let sheet = document.__browsaFindSheet;
          if (!sheet) {
            sheet = new CSSStyleSheet();
            document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
            document.__browsaFindSheet = sheet;
          }
          // The match is the page's selection, which paints over a highlight, so colour that too
          // while find is open. Separate rules, so one selector a build doesn't know can't drop all.
          const mark = 'background-color: #ffd60a !important; color: #000 !important;';
          sheet.replaceSync('');
          for (const sel of ['::highlight(browsa-find)', '::selection', '::selection:window-inactive']) {
            try { sheet.insertRule(sel + ' { ' + mark + ' }', sheet.cssRules.length); } catch (e) {}
          }
          // The other matches, softer, like Safari and Chrome.
          try { sheet.insertRule('::highlight(browsa-find-all) { background-color: rgba(255, 214, 10, 0.35); }', 0); } catch (e) {}
          CSS.highlights.set('browsa-find', new Highlight(sel.getRangeAt(0).cloneRange()));
        })();
        """
    /// Counts visible matches of `q` (case-insensitive, within single text nodes, up to 1000), marks
    /// them all, and works out which one the selection is on. Returns [current, total, capped].
    private static let countMatches = """
        const needle = q.toLocaleLowerCase();
        const sel = getSelection();
        const cur = sel.rangeCount ? sel.getRangeAt(0) : null;
        const root = document.body || document.documentElement;
        const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE']);
        const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
          acceptNode(node) {
            const el = node.parentElement;
            if (!el || skip.has(el.tagName) || !el.getClientRects().length) return NodeFilter.FILTER_REJECT;
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        const limit = 1000;
        const ranges = [];
        let current = 0;
        let node;
        while ((node = walker.nextNode()) && ranges.length < limit) {
          const text = node.data.toLocaleLowerCase();
          let i = text.indexOf(needle);
          while (i !== -1 && ranges.length < limit) {
            const r = document.createRange();
            r.setStart(node, i);
            r.setEnd(node, i + needle.length);
            ranges.push(r);
            if (cur && !current && r.compareBoundaryPoints(Range.START_TO_START, cur) === 0) current = ranges.length;
            i = text.indexOf(needle, i + needle.length);
          }
        }
        if (window.CSS && CSS.highlights) CSS.highlights.set('browsa-find-all', new Highlight(...ranges));
        return [current, ranges.length, ranges.length >= limit ? 1 : 0];
        """

    private static let clearHighlight = """
        if (window.CSS && CSS.highlights) { CSS.highlights.delete('browsa-find'); CSS.highlights.delete('browsa-find-all'); }
        if (document.__browsaFindSheet) document.__browsaFindSheet.replaceSync('');
        """

    public func sessionState() -> Data? { webView.interactionState as? Data }

    /// Restoring saved state can come to nothing, so load the URL if the page stays empty.
    /// Restoring saved state can come to nothing, or hang on the restored entry, so if no page has
    /// been committed shortly after, load the address afresh.
    func restore(_ data: Data, fallback: URL?) {
        state.url = fallback
        if let fallback { noteMainFrameNavigation(fallback, clearCertificate: true) }
        else {
            clearConnectionForProvisionalNavigation()
            mainFrameURL = nil
            pendingMainFrameURL = nil
        }
        awaitingRestore = true
        webView.interactionState = data
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.awaitingRestore else { return }
            if self.webView.url == nil, !self.webView.isLoading, let fallback {
                self.awaitingRestore = false
                self.load(fallback)
                return
            }
            // Still loading the restored entry: give it a little longer, then start over.
            try? await Task.sleep(for: .seconds(4))
            guard self.awaitingRestore, let url = self.webView.url ?? fallback else { return }
            self.awaitingRestore = false
            self.webView.stopLoading()
            self.load(url)
        }
    }

    public func evaluate(_ body: String, inWorld world: String) async throws -> Any? {
        // "page" is the page's own world, where its scripts and globals live.
        try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: world == "page" ? .page : Self.world(named: world))
    }

    /// Worlds scripts have run in. WebKit forgets a named world, and everything a script left in it, as soon
    /// as nothing holds on to it, so without this each call would start from nothing in the same page.
    private static var worlds: [String: WKContentWorld] = [:]

    private static func world(named name: String) -> WKContentWorld {
        if let world = worlds[name] { return world }
        let world = WKContentWorld.world(name: name)
        worlds[name] = world
        return world
    }

    public var isMuted = false {
        didSet {
            // WebKit's own page mute, the one behind Safari's speaker button; 1 is "audio".
            let set = NSSelectorFromString("_setPageMuted:")
            guard isMuted != oldValue, webView.responds(to: set) else { return }
            typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
            unsafeBitCast(webView.method(for: set), to: Setter.self)(webView, set, isMuted ? 1 : 0)
        }
    }

    public func pdf() async -> Data? { try? await webView.pdf() }

    public func snapshot(rect: CGRect?) async -> CGImage? {
        await snapshot(rect: rect, snapshotWidth: nil)
    }

    public func snapshot(snapshotWidth: CGFloat) async -> CGImage? {
        await snapshot(rect: nil, snapshotWidth: snapshotWidth)
    }

    private func snapshot(rect: CGRect?, snapshotWidth: CGFloat?) async -> CGImage? {
        guard webView.window != nil else { return nil }
        var configuration: WKSnapshotConfiguration?
        if rect != nil || snapshotWidth != nil {
            configuration = WKSnapshotConfiguration()
            if let rect {
                let visible = rect.intersection(webView.bounds)
                guard !visible.isNull, visible.width >= 1, visible.height >= 1 else { return nil }
                configuration?.rect = visible
            }
            if let snapshotWidth {
                configuration?.snapshotWidth = NSNumber(value: Double(snapshotWidth))
            }
        }
        // Without a requested width, WebKit draws at the display's own scale (2x on Retina).
        let image = try? await webView.takeSnapshot(configuration: configuration)
        return image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    public func close() {
        webView.stopLoading()
        observations = []
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        engine?.unregister(self)
    }

    private func host(of frame: WKFrameInfo) -> String {
        let h = frame.securityOrigin.host
        return h.isEmpty ? (webView.url?.host() ?? "This page") : h
    }

    /// Whether a navigation action is a ⌘-click or middle-click on a link: one whose new tab
    /// `decidePolicyFor` opens itself, so `createWebViewWith` must not open another.
    private static func isNewTabGesture(_ action: WKNavigationAction) -> Bool {
        opensNewTab(kind: action.navigationType == .linkActivated ? .link : .other, flags: action.modifierFlags,
                    buttonNumber: action.buttonNumber, isPopupFirstLoad: false)
    }

    /// `WKNavigationAction.buttonNumber` is a mask of WebKit's buttons, not an NSEvent button number:
    /// left 1, right 2, middle 4 (WebEventFactory::toNSButtonNumber). Matching 2 caught the right
    /// button, which every right-click › Open Link in New Tab carries.
    nonisolated static let middleButton = 1 << 2

    /// Whether a link navigation goes to a new tab instead of this page: a ⌘-click or a middle-click,
    /// except a popup's first load, which is the new tab already.
    nonisolated static func opensNewTab(kind: NavigationRequest.Kind, flags: NSEvent.ModifierFlags, buttonNumber: Int,
                            isPopupFirstLoad: Bool) -> Bool {
        !isPopupFirstLoad && kind == .link && (flags.contains(.command) || buttonNumber & middleButton != 0)
    }

    /// Shift-click or Option-click on a link opens it over the page. With ⌘ it's a new tab, as is a middle-click.
    nonisolated static func wantsPeek(isLink: Bool, flags: NSEvent.ModifierFlags, buttonNumber: Int) -> Bool {
        isLink && !flags.isDisjoint(with: [.shift, .option]) && !flags.contains(.command) && buttonNumber & middleButton == 0
    }

    /// Whether `url` is the link of a new-tab gesture `decidePolicyFor` just handled. Consumes the
    /// record, so one gesture can't suppress two popups.
    private func consumeHandledNewTab(_ url: URL) -> Bool {
        guard let handled = handledNewTab, handled.url == url, Date().timeIntervalSince(handled.at) < 2 else { return false }
        handledNewTab = nil
        return true
    }
}

// MARK: - Navigation

extension WebKitPage: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        // Shift-click (or Option-click) on a web link: offered as a Peek first (before Safari's option-click download).
        if Self.wantsPeek(isLink: navigationAction.navigationType == .linkActivated, flags: navigationAction.modifierFlags,
                          buttonNumber: navigationAction.buttonNumber), let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https", let delegate {
            let glance = NavigationRequest(url: url, kind: .link, isMainFrame: true, method: "GET", wantsGlance: true)
            if await delegate.page(self, decide: glance) == .cancel { return (.cancel, preferences) }
        }
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        guard let url = navigationAction.request.url else { return (.allow, preferences) }
        let kind: NavigationRequest.Kind = switch navigationAction.navigationType {
        case .linkActivated: .link
        case .formSubmitted, .formResubmitted: .formSubmit
        case .backForward: .backForward
        case .reload: .reload
        default: .other
        }
        // Whether it loads in this page. A link to a new tab (target="_blank") is asked about here first, with no
        // target frame, and again in the new tab: nothing about this page changes, and nothing may be loaded in it.
        let loadsHere = navigationAction.targetFrame?.isMainFrame ?? false
        // The certificate shown for the page follows the main frame's address (see validateCertificateChain).
        if loadsHere { noteMainFrameNavigation(url) }
        let flags = navigationAction.modifierFlags
        let isPopupFirstLoad = isAwaitingPopupLoad && (navigationAction.targetFrame?.isMainFrame ?? true)
        if isPopupFirstLoad { isAwaitingPopupLoad = false }
        // A ⌘-click or middle-click on a link opens it in a new tab (decided below), not in this one.
        var newTab = Self.opensNewTab(kind: kind, flags: flags, buttonNumber: navigationAction.buttonNumber,
                                      isPopupFirstLoad: isPopupFirstLoad)
        // Click IDs (gclid, fbclid, msclkid…) off a page's address before it loads (PrivacySwitches).
        // Not for a new-tab gesture: the link goes to its own tab, where the cleaning applies to that
        // tab's load instead of navigating this one.
        if !newTab, loadsHere, (navigationAction.request.httpMethod ?? "GET") == "GET",
           let clean = PrivacySwitches.withoutClickIDs(url) {
            var request = navigationAction.request
            request.url = clean
            noteMainFrameNavigation(clean, clearCertificate: true)
            webView.load(request)
            return (.cancel, preferences)
        }
        if profile == .ephemeral, engine?.protectsPrivatePages == true { PrivacySwitches.protectPrivatePage(preferences) }
        PrivacySwitches.globalPrivacyControl(engine?.sendsGlobalPrivacyControl ?? false, in: preferences)
        // An http:// address is tried over https first. The app says what happens when that fails.
        if #available(macOS 15.2, *) {
            // WebKit asks again for the https address it made. That's the same attempt, so it gets the same answer:
            // a site that sends https back to http would load unencrypted otherwise.
            let isSameAttempt = loadsHere && upgrading != nil && url.scheme?.lowercased() == "https" && url.host() == upgrading?.host()
            let policy: HTTPSPolicy = if isSameAttempt { .require }
                else if loadsHere, url.scheme?.lowercased() == "http" { delegate?.page(self, httpsPolicyFor: url) ?? .prefer }
                else { .prefer }
            preferences.preferredHTTPSNavigationPolicy = switch policy {
            case .prefer: .automaticFallbackToHTTP
            case .require: .errorOnFailure
            case .asWritten: .keepAsRequested
            }
            if loadsHere, !isSameAttempt { upgrading = policy == .require ? url : nil }
        }
        // Chrome's sign-in redirect for extensions (https://<id>.chromiumapp.org/…), which never loads.
        if #available(macOS 15.4, *), ExtensionAuth.redirectOwner(url) != nil, navigationAction.targetFrame?.isMainFrame ?? true {
            if ExtensionAuth.isSimulated(url) { return (.allow, preferences) }
            if ExtensionAuth.intercept(url, in: webView, page: self, host: engine?.webExtensions?.host) {
                cancelPendingNavigation(url)
                return (.cancel, preferences)
            }
        }
        // An extension's page (its own web view setup) leaving for the web, e.g. 1Password's Sign In: the
        // web page goes in a normal tab, so it gets Browsa's usual web view.
        let fromExtension = ExtensionAddress.isExtensionPage(webView.url) && (navigationAction.targetFrame?.isMainFrame ?? true)
            && (url.scheme == "http" || url.scheme == "https")
        if fromExtension { newTab = true }
        let request = NavigationRequest(url: url, kind: kind,
                                        isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
                                        method: navigationAction.request.httpMethod ?? "GET",
                                        wantsNewTab: newTab, wantsForeground: newTab && (flags.contains(.shift) || fromExtension))
        guard let delegate else { return (.allow, preferences) }
        switch await delegate.page(self, decide: request) {
        case .allow:
            return (.allow, preferences)
        case .cancel:
            cancelPendingNavigation(url)
            // The delegate opened a tab for a ⌘-click / middle-click. WebKit (macOS 27) can still ask
            // `createWebViewWith` for a web view for the same navigation: remember it, so that call
            // doesn't open a second, blank tab.
            if request.wantsNewTab { handledNewTab = (url, .now) }
            return (.cancel, preferences)
        case .download:
            cancelPendingNavigation(url)
            return (.download, preferences)
        case .redirect(let target):
            // The new tab asks for itself, and is sent on then.
            guard loadsHere else { return (.allow, preferences) }
            var r = navigationAction.request
            r.url = target
            noteMainFrameNavigation(target, clearCertificate: true)
            webView.load(r)
            return (.cancel, preferences)
        case .allowWith(let desktop, let ua):
            preferences.preferredContentMode = desktop ? .desktop : .mobile
            customUserAgent = ua
            return (.allow, preferences)
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let url = navigationResponse.response.url {
            noteMainFrameNavigation(url)
            validateCertificateChain()
        }
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        return navigationResponse.canShowMIMEType ? .allow : .download
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if pendingMainFrameURL == nil, let url = webView.url { pendingMainFrameURL = url }
        provisionalNavigation = navigation
        provisionalURL = pendingMainFrameURL ?? webView.url ?? state.url
        // A reload can keep the same URL, so the old document's chain must not survive it. The
        // suspended copy remains available if this provisional load is cancelled.
        clearConnectionForProvisionalNavigation()
    }

    public func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard isCurrentProvisional(navigation) else { return }
        if let url = webView.url { noteMainFrameNavigation(url) }
        provisionalURL = pendingMainFrameURL ?? webView.url ?? provisionalURL
        // The redirect target can be a different site with a different certificate. KVO and the
        // response policy keep pendingMainFrameURL current even when webView.url lags here.
        clearConnectionForProvisionalNavigation()
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard isCurrentProvisional(navigation) else { return }
        clearProvisional(navigation)
        awaitingRestore = false
        upgrading = nil
        mainFrameURL = webView.url ?? pendingMainFrameURL ?? mainFrameURL
        pendingMainFrameURL = nil
        captureCommittedCertificate()
        validateCertificateChain()
        // KVO only reports edges; sample the authoritative value for same-URL secure reloads too.
        state.isSecure = webView.hasOnlySecureContent
        suspendedConnection = nil
        // A new document: the old one's sound and drafts are gone, and its frames report afresh.
        frameActivity = PageActivity.Frames()
        seenCertificates = [:]
        updateActivity()
        delegate?.page(self, didCommit: webView.url)
        engine?.extensionPageChanged(self)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard isCurrentProvisional(navigation) else {
            // The committed document can finish its subresources while a newer provisional load
            // is in flight. Don't touch the newer state, but still record this document's finish.
            if let url = mainFrameURL ?? webView.url ?? state.url {
                delegate?.page(self, didFinish: url, title: webView.title ?? state.title)
            }
            return
        }
        clearProvisional(navigation)
        pendingMainFrameURL = nil
        if let url = webView.url { mainFrameURL = url }
        state.isSecure = webView.hasOnlySecureContent
        suspendedConnection = nil
        if engine?.pageAccessibility.reducesMotion == true { AccessibleStyle.moveImages(false, in: webView) }
        guard let url = webView.url else { return }
        delegate?.page(self, didFinish: url, title: webView.title ?? "")
        engine?.extensionPageChanged(self)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // A superseded load must not restore or clear the newer load's connection state.
        guard isCurrentProvisional(navigation) else { return }
        clearProvisional(navigation)
        let ns = error as NSError
        if Self.isIgnorable(ns) {
            // Stop, a download takeover, and frame interruption leave the old document visible.
            restoreSuspendedConnection()
            return
        }
        mainFrameURL = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? pendingMainFrameURL ?? webView.url ?? mainFrameURL
        pendingMainFrameURL = nil
        suspendedConnection = nil
        state.isSecure = false
        state.certificateExceptionGranted = false
        // Keep a refused certificate's chain: the error page can offer its details as well as
        // the existing Visit Anyway action.
        report(error)
    }

    // A failure after the page committed leaves the page up, so it isn't reported as an error page.

    nonisolated static func isIgnorable(_ error: NSError) -> Bool {
        // Cancelled loads and "frame load interrupted" (a download took over) aren't failures.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return true }
        return error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code)
    }

    private func report(_ error: any Error) {
        var ns = error as NSError
        if Self.isIgnorable(ns) { return }
        if let url = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL, let host = url.host(), let code = engine?.lookupFailure(for: host) {
            // The system's words for this error, which it only has for errors of its own.
            let words = code == NSURLErrorCannotFindHost ? "A server with the specified hostname could not be found."
                : code == NSURLErrorTimedOut ? "The request timed out."
                : code == NSURLErrorNotConnectedToInternet ? "The Internet connection appears to be offline." : "Could not connect to the server."
            ns = NSError(domain: NSURLErrorDomain, code: code, userInfo: [NSURLErrorFailingURLErrorKey: url, NSLocalizedDescriptionKey: words])
        }
        // Not when there's no such site, or no internet: loading it unencrypted wouldn't help.
        if let asked = upgrading, !(ns.domain == NSURLErrorDomain && Self.unreachableErrors.contains(ns.code)) {
            upgrading = nil
            var info = ns.userInfo
            info[HTTPSPolicy.unencryptedErrorKey] = true
            info[NSURLErrorFailingURLErrorKey] = asked
            delegate?.page(self, didFailWith: NSError(domain: ns.domain, code: ns.code, userInfo: info))
            return
        }
        upgrading = nil
        // A certificate failure carries the certificate that was refused, for "Visit Anyway".
        ns = ServerCertificate.adding(seenCertificates, to: ns, url: webView.url)
        delegate?.page(self, didFailWith: ns)
    }

    private static let unreachableErrors: Set<Int> = [
        NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed,
    ]

    /// Every HTTPS connection asks. Nothing changes unless the app trusts a certificate the system
    /// doesn't: then the site loads as if it were trusted.
    private func serverTrust(_ challenge: URLAuthenticationChallenge) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard let trust = space.serverTrust else { return (.performDefaultHandling, nil) }
        let siteURL = pendingMainFrameURL ?? mainFrameURL ?? webView.url ?? state.url
        let isMainSite = Self.isMainSite(host: space.host, port: space.port, url: siteURL)
        // A page can load ads, trackers and other subresources over HTTPS too. Only the main
        // site's chain belongs in its address bar; exception handling below still sees every challenge.
        if isMainSite, let chain = Self.certificateChain(of: trust, host: space.host, port: space.port) { state.certificateChain = chain }
        guard let delegate, let fingerprint = Self.fingerprint(of: trust) else {
            return (.performDefaultHandling, nil)
        }
        let certificate = ServerCertificate(host: space.host, port: space.port, fingerprint: fingerprint)
        seenCertificates[certificate.site] = fingerprint
        let accepted = delegate.page(self, trusts: certificate)
        if accepted, isMainSite, !Self.systemTrusts(trust) {
            // Encryption is present, but the system did not validate this identity. The UI must
            // say the user/settings accepted it rather than calling the connection simply secure.
            state.certificateExceptionGranted = true
        }
        guard accepted else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    /// WebKit only asks about server trust on a new TLS connection. A page that arrives over a
    /// reused or shared connection, from the cache or from back/forward gets no challenge, so its
    /// chain would stay empty. The committed document's own trust fills that gap; the caller's
    /// validateCertificateChain still drops it if it isn't the main site's.
    private func captureCommittedCertificate() {
        guard state.certificateChain == nil, let trust = webView.serverTrust,
              let url = webView.url, url.scheme?.lowercased() == "https", let host = url.host() else { return }
        state.certificateChain = Self.certificateChain(of: trust, host: host, port: url.port ?? 443)
        // The page loaded, so a certificate the system doesn't trust was accepted by an exception
        // on an earlier connection. Say so rather than presenting it as plainly secure.
        // WebKit has already evaluated this trust; read its stored result rather than evaluating
        // again on the main thread, which can block on revocation checks.
        var result = SecTrustResultType.invalid
        if SecTrustGetTrustResult(trust, &result) == errSecSuccess,
           result != .proceed, result != .unspecified, result != .invalid {
            state.certificateExceptionGranted = true
        }
    }

    /// Whether a server-trust challenge belongs to the main HTTPS site, rather than a subresource.
    nonisolated static func isMainSite(host: String, port: Int, url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let urlHost = url.host() else { return false }
        let expectedPort = url.port ?? 443
        guard port == 0 || port == expectedPort else { return false }
        return ServerCertificate.site(host: host, port: expectedPort)
            == ServerCertificate.site(host: urlHost, port: expectedPort)
    }

    /// The DER chain, leaf first, for the native certificate panel to reconstruct later.
    private static func certificateChain(of trust: SecTrust, host: String, port: Int) -> CertificateChain? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty else { return nil }
        let certificates = chain.map { SecCertificateCopyData($0) as Data }
        return CertificateChain(host: host, port: port, certificates: certificates,
                                fingerprint: fingerprint(of: certificates[0]))
    }

    /// SHA-256 of the site's own certificate, the first in the chain.
    private static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else { return nil }
        return fingerprint(of: SecCertificateCopyData(leaf) as Data)
    }

    private static func fingerprint(of der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    private static func systemTrusts(_ trust: SecTrust) -> Bool {
        var error: CFError?
        return SecTrustEvaluateWithError(trust, &error)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        engineLog.error("web process terminated: \(webView.url?.host() ?? "no host", privacy: .public)")
        delegate?.pageContentProcessDidTerminate(self)
    }

    public func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust { return serverTrust(challenge) }
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method),
              let delegate else { return (.performDefaultHandling, nil) }
        guard challenge.previousFailureCount < 3 else { return (.cancelAuthenticationChallenge, nil) }
        let answer = await delegate.page(self, show: .credentials(host: challenge.protectionSpace.host,
                                                                  realm: challenge.protectionSpace.realm))
        guard case .credentials(let user, let password) = answer else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        engine?.downloads.adopt(download, from: self)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        engine?.downloads.adopt(download, from: self)
    }

    /// Download Image, Download Linked File and Download Video in the page's menu. WebKit starts these
    /// itself and reports them here, not through `didBecome`; unanswered, the download has nowhere to go.
    @objc(_webView:contextMenuDidCreateDownload:)
    public func webView(_ webView: WKWebView, contextMenuDidCreateDownload download: WKDownload) {
        engine?.downloads.adopt(download, from: self)
    }
}

// MARK: - UI

extension WebKitPage: WKUIDelegate {
    /// WebKit's private UI delegate call for the picture in picture window's "back to tab" button (Safari uses it
    /// to switch to the tab). WebKit waits for the page to be visible before putting the video back, so without
    /// this, the button did nothing for a tab that wasn't on screen. The close button doesn't come here.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        delegate?.pageWantsVideoBack(self)
    }

    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // The same ⌘-click / middle-click that `decidePolicyFor` already opened a tab for can reach
        // here too (macOS 27 delivers the gesture to both delegate methods): don't open a second,
        // blank tab for it.
        if Self.isNewTabGesture(navigationAction), let url = navigationAction.request.url,
           consumeHandledNewTab(url) { return nil }
        guard let engine, let delegate else { return nil }
        let popup = engine.makePopup(configuration: configuration, opener: self)
        let features = PopupFeatures(width: windowFeatures.width?.doubleValue,
                                     height: windowFeatures.height?.doubleValue,
                                     hidesToolbars: windowFeatures.toolbarsVisibility?.boolValue == false)
        guard let popupDelegate = delegate.page(self, openedPopup: popup, url: navigationAction.request.url,
                                                features: features) else {
            popup.close()
            return nil
        }
        popup.delegate = popupDelegate
        popup.isAwaitingPopupLoad = true
        return popup.webView
    }

    public func webViewDidClose(_ webView: WKWebView) {
        delegate?.pageDidRequestClose(self)
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        _ = await delegate?.page(self, show: .alert(host: host(of: frame), message: message))
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await delegate?.page(self, show: .confirm(host: host(of: frame), message: message)) == .ok
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                        defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let answer = await delegate?.page(self, show: .prompt(host: host(of: frame), message: prompt, defaultText: defaultText ?? ""))
        if case .text(let t) = answer { return t }
        return nil
    }

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        // tools/audio-bench runs unattended: its local page gets the mic without asking (test builds only).
        if AudioBench.isEnabled {
            FileHandle.standardError.write(Data("AudioBench: media capture asked by \(origin.host), type \(type.rawValue)\n".utf8))
            if type == .microphone, ["localhost", "127.0.0.1"].contains(origin.host) { return .grant }
        }
        guard let delegate else { return .deny }
        let kind: EnginePermission = switch type {
        case .camera: .camera
        case .microphone: .microphone
        default: .cameraAndMicrophone
        }
        return await delegate.page(self, requestPermission: kind, host: origin.host) ? .grant : .deny
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        await delegate?.page(self, chooseFiles: FileChooserRequest(allowsMultiple: parameters.allowsMultipleSelection,
                                                                   allowsDirectories: parameters.allowsDirectories))
    }
}

/// Items the app adds to a page's right-click menu (Add Note, say). Given the web view and the
/// click point in it, top-left origin, in CSS pixels at zoom 1.
@MainActor
public enum PageMenuItems {
    public static var provider: ((NSView, CGPoint) -> [NSMenuItem])?

    /// A link's items, in the order other browsers have taught people to expect. WebKit starts with Open Link.
    private static let linkOrder = ["OpenLinkInNewWindow", "OpenLink", "CopyLink", "DownloadLinkedFile"]

    /// Puts a link's items in `linkOrder` and the app's own items after the page's main ones, never first:
    /// at the end of the link's group, or else in a group of their own after the one with Copy in it.
    static func arrange(_ menu: NSMenu, adding items: [NSMenuItem]) {
        func index(_ name: String) -> Int? {
            menu.items.firstIndex { $0.identifier?.rawValue == "WKMenuItemIdentifier" + name }
        }
        func groupEnd(_ start: Int) -> Int {
            menu.items[start...].firstIndex(where: \.isSeparatorItem) ?? menu.items.count
        }
        let links = linkOrder.compactMap { index($0).map { menu.items[$0] } }
        if let top = links.map({ menu.index(of: $0) }).min() {
            for item in links { menu.removeItem(item) }
            for (offset, item) in (links + items).enumerated() { menu.insertItem(item, at: top + offset) }
            return
        }
        guard !items.isEmpty else { return }
        var at = groupEnd(["Copy", "CopyImage", "CopyMediaLink"].lazy.compactMap(index).first ?? 0)
        if at > 0 {
            menu.insertItem(.separator(), at: at)
            at += 1
        }
        for (offset, item) in items.enumerated() { menu.insertItem(item, at: at + offset) }
    }
}

/// WKWebView with Browsa's link menu wording: windows are tabs here.
final class BrowsaWebView: WKWebView {
    /// WebKit adds extensions' menu items (chrome.contextMenus) as bare titles. Give each the icon of the
    /// extension it belongs to, as Chrome does, so "Save to Cosmos" shows Cosmos's logo. Items are
    /// matched by title against each extension's own items for this page; an item that already has
    /// an image, or a submenu WebKit titled with the extension's name, is matched the same way.
    @available(macOS 15.4, *)
    private func markExtensionItems(in menu: NSMenu) {
        guard let controller = configuration.webExtensionController,
              let page = navigationDelegate as? WebKitPage else { return }
        var icons: [String: NSImage] = [:]
        for context in controller.extensionContexts {
            guard let icon = context.webExtension.icon(for: CGSize(width: 16, height: 16)) else { continue }
            let name = context.webExtension.displayName ?? ""
            if !name.isEmpty { icons[name] = icon }
            for item in context.menuItems(for: page) { icons[item.title] = icon }
        }
        guard !icons.isEmpty else { return }
        for item in menu.items where item.image == nil && !item.isSeparatorItem && item.identifier == nil {
            guard let icon = icons[item.title] else { continue }
            let sized = icon.copy() as? NSImage ?? icon
            sized.size = NSSize(width: 16, height: 16)
            item.image = sized
        }
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        var p = convert(event.locationInWindow, from: nil)
        if !isFlipped { p.y = bounds.height - p.y }
        p = CGPoint(x: p.x / pageZoom, y: p.y / pageZoom)
        PageMenuItems.arrange(menu, adding: PageMenuItems.provider?(self, p) ?? [])
        if #available(macOS 15.4, *) { markExtensionItems(in: menu) }
        for item in menu.items {
            switch item.identifier?.rawValue {
            case "WKMenuItemIdentifierOpenLinkInNewWindow": item.title = String(localized: "Open Link in New Tab")
            case "WKMenuItemIdentifierOpenImageInNewWindow": item.title = String(localized: "Open Image in New Tab")
            case "WKMenuItemIdentifierOpenMediaInNewWindow": item.title = String(localized: "Open Video in New Tab")
            case "WKMenuItemIdentifierOpenFrameInNewWindow": item.title = String(localized: "Open Frame in New Tab")
            default: break
            }
        }
    }
}

// MARK: - Downloads

/// Saves WKDownloads into the engine's downloads folder and mirrors them onto `EngineDownload`s.
@MainActor
final class DownloadBridge: NSObject, WKDownloadDelegate {
    weak var engine: WebKitEngine?
    private var items: [ObjectIdentifier: EngineDownload] = [:]
    private var progress: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// The page each download started from, for its quarantine record.
    private var origins: [ObjectIdentifier: URL] = [:]
    /// Names asked for up front (an extension's chrome.downloads.download({ filename })).
    private var requestedNames: [ObjectIdentifier: String] = [:]

    func adopt(_ download: WKDownload, from page: WebKitPage, filename: String? = nil) {
        download.delegate = self
        if let filename, !filename.isEmpty { requestedNames[ObjectIdentifier(download)] = filename }
        let source = download.originalRequest?.url
        origins[ObjectIdentifier(download)] = page.webView.url
        let item = EngineDownload(filename: source?.lastPathComponent ?? String(localized: "Download"), sourceURL: source)
        item.cancelHandler = { [weak download] in download?.cancel { _ in } }
        let key = ObjectIdentifier(download)
        items[key] = item
        progress[key] = download.progress.observe(\.fractionCompleted) { p, _ in
            let f = p.fractionCompleted
            Task { @MainActor in item.progress = f }
        }
        page.delegate?.page(page, didStartDownload: item)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let dir = engine?.downloadsDirectory ?? URL.downloadsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // "folder/name.png" from an extension: just the name; folders inside Downloads aren't made.
        let asked = requestedNames.removeValue(forKey: ObjectIdentifier(download))
            .map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        let dest = Self.uniqueDestination(for: asked ?? suggestedFilename, in: dir)
        if let item = items[ObjectIdentifier(download)] {
            item.filename = dest.lastPathComponent
            item.fileURL = dest
        }
        return dest
    }

    func downloadDidFinish(_ download: WKDownload) {
        let key = ObjectIdentifier(download)
        items[key]?.progress = 1
        items[key]?.status = .finished
        if let url = items[key]?.fileURL {
            Self.quarantine(url, source: items[key]?.sourceURL, origin: origins[key])
        }
        // Bounce the Downloads stack in the Dock, like Safari.
        if let url = items[key]?.fileURL {
            DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: url.path)
        }
        finish(key)
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        let key = ObjectIdentifier(download)
        if items[key]?.status == .running { items[key]?.status = .failed(error.localizedDescription) }
        finish(key)
    }

    private func finish(_ key: ObjectIdentifier) {
        progress[key] = nil
        items[key] = nil
        origins[key] = nil
    }

    /// Marks a finished download as coming from the internet, so Gatekeeper checks an app or
    /// installer before it first opens, as it does for Safari's downloads. Browsa isn't sandboxed,
    /// so macOS doesn't do this for it. A file that already carries the mark keeps it.
    nonisolated static func quarantine(_ file: URL, source: URL?, origin: URL?) {
        var url = file
        if let existing = try? url.resourceValues(forKeys: [.quarantinePropertiesKey]), existing.quarantineProperties != nil { return }
        var props: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
            kLSQuarantineAgentNameKey as String: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Browsa",
            kLSQuarantineAgentBundleIdentifierKey as String: Bundle.main.bundleIdentifier ?? "com.orriginal.browsa",
            kLSQuarantineTimeStampKey as String: Date(),
        ]
        // Only real web addresses are recorded: a data: or blob: URL can be huge and says nothing.
        if let source, ["http", "https"].contains(source.scheme?.lowercased() ?? "") { props[kLSQuarantineDataURLKey as String] = source }
        if let origin, ["http", "https"].contains(origin.scheme?.lowercased() ?? "") { props[kLSQuarantineOriginURLKey as String] = origin }
        var values = URLResourceValues()
        values.quarantineProperties = props
        do { try url.setResourceValues(values) } catch { print("Couldn't quarantine \(file.lastPathComponent): \(error)") }
    }

    /// "report.pdf" becomes "report 2.pdf" if taken.
    nonisolated static func uniqueDestination(for filename: String, in dir: URL) -> URL {
        let fm = FileManager.default
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var candidate = dir.appending(path: filename)
        var n = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appending(path: ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        return candidate
    }
}
#endif

private extension CaptureState {
    init(_ state: WKMediaCaptureState) {
        switch state {
        case .active: self = .on
        case .muted: self = .muted
        default: self = .off
        }
    }
}
