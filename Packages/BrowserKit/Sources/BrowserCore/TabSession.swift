#if os(iOS)
import BrowserEngine
import Foundation
import UIKit
import WebKit
import Suggest

/// Owns one live WKWebView for one Tab, and mirrors its state back onto the Tab model.
@MainActor
public final class TabSession: NSObject {
    public let tab: BrowserTab
    public let webView: WKWebView
    private var observations: [NSKeyValueObservation] = []
    private(set) weak var browser: BrowserState?
    /// Set when the user navigates from the address bar so history records a "typed" visit.
    var pendingVisitSource: Frecency.VisitSource?
    private var chromeTracker = ScrollChromeTracker()
    /// iOS killed the web process while this tab was out of sight, or Browsa was. Reload when it's next seen.
    private var needsRecovery = false
    private var lastTermination: Date?
    /// What the main page asked for as it started loading, and the same for the page that's showing.
    private var asked = PageRequest()
    private var shown = PageRequest()
    /// A new page is on its way and hasn't replaced the old one yet.
    private var isAwaitingNewPage = false
    /// The phone was folded or unfolded while a page was on its way.
    private var matchesSiteModeOnArrival = false
    private var siteModeTask: Task<Void, Never>?
    /// The certificate each site ("host:port") last showed this tab, so a failure can offer "Visit Anyway".
    private var seenCertificates: [String: String] = [:]
    /// The address on its way, if its https was only a guess (`LocalAddress`).
    private var guessedAddress: URL?
    /// What each frame last said about its video and sound.
    private var frameActivity = PageActivity.Frames()
    /// The site the zoom was last set for.
    private var zoomedHost: String?
    /// Addresses this tab was sent a file for, not a web page. Kept because going back to one doesn't ask again.
    private var fileAddresses: Set<URL> = []
    /// The address you asked for yourself, until it's dealt with: one that opens another app needn't ask.
    var typedAddress: URL?
    /// Sites told "Not Now" about opening an app in this tab, as "host scheme", and the ones being asked about now.
    var declinedApps: Set<String> = []
    var askingApps: Set<String> = []

    private struct PageRequest {
        /// Nil until a page has asked.
        var isDesktop: Bool?
        var isFormAnswer = false
        var isBackOrForward = false
    }

    /// - Parameter loadInitial: false for popups, where WebKit itself loads the request into
    ///   the web view we return from `createWebViewWith`.
    init(tab: BrowserTab, configuration: WKWebViewConfiguration, browser: BrowserState, loadInitial: Bool = true) {
        self.tab = tab
        self.browser = browser
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        // The edges belong to back and forward. The tab strip starts from the tabs button.
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.isInspectable = true
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // The layouts set the insets themselves, so the page reaches the top edge instead of
        // sitting under a blank safe-area band.
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // Cmd-F and the command bar's "Find on Page" use the system find bar (as Safari does).
        webView.isFindInteractionEnabled = true
        // Pull to refresh, with the system control.
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pulledToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh

        observe()
        if browser.pageObserver != nil { watchesTouches = true }
        useSavedZoom()

        if !loadInitial {
            // WebKit drives the first load.
        } else if tab.interactionState != nil || tab.url != nil {
            showLastPictureUntilPainted()
            browser.pool.afterContentRules { [weak self] in
                guard let self else { return }
                if let state = tab.interactionState {
                    webView.interactionState = state
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(2))
                        self?.loadIfRestoreStalled()
                    }
                } else if let url = tab.url {
                    webView.load(URLRequest(url: url))
                }
            }
        }
    }

    private func observe() {
        let tab = self.tab
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
                MainActor.assumeIsolated {
                    guard let u = wv.url, tab.url != u else { return }
                    tab.url = u
                    // Browsa Sync (nil when it's off): the address changed, by a commit or the page itself.
                    if !tab.isPrivate, let observer = self?.browser?.pageObserver { observer.pageAddressChanged(tab: tab) }
                }
            },
            webView.observe(\.title, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { tab.title = wv.title ?? "" }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { wv, _ in
                MainActor.assumeIsolated {
                    tab.estimatedProgress = wv.estimatedProgress
                    if wv.estimatedProgress > 0.6 { tab.isAwaitingFirstPaint = false }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { tab.isLoading = wv.isLoading }
            },
            webView.observe(\.underPageBackgroundColor, options: [.initial, .new]) { wv, _ in
                MainActor.assumeIsolated { tab.pageBackground = wv.underPageBackgroundColor.cgColor }
            },
            webView.observe(\.canGoBack, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { tab.canGoBack = wv.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.new]) { wv, _ in
                MainActor.assumeIsolated { tab.canGoForward = wv.canGoForward }
            },
            // Scroll direction drives the compact chrome. One Bool flips with hysteresis, and
            // SwiftUI animates between two fixed layouts. No geometry readers.
            webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
                MainActor.assumeIsolated { self?.scrollChanged(sv) }
            },
        ]
    }

    private func scrollChanged(_ sv: UIScrollView) {
        let changed = chromeTracker.update(offsetY: sv.contentOffset.y,
                                           contentHeight: sv.contentSize.height,
                                           viewportHeight: sv.bounds.height,
                                           topInset: sv.adjustedContentInset.top)
        if changed { tab.isChromeCompact = chromeTracker.isCompact }
    }

    @objc private func pulledToRefresh(_ sender: UIRefreshControl) {
        if webView.url == nil && tab.url == nil { sender.endRefreshing(); return }
        reloadOrLoad()
    }

    private func endRefreshing() {
        if webView.scrollView.refreshControl?.isRefreshing == true {
            webView.scrollView.refreshControl?.endRefreshing()
        }
    }

    /// Tapping the compact pill brings the full bar back.
    public func expandChrome() {
        chromeTracker.expand()
        tab.isChromeCompact = false
    }

    public func load(_ url: URL, source: Frecency.VisitSource = .typed) {
        pendingVisitSource = source
        guessedAddress = source == .address ? url : nil
        typedAddress = source == .typed || source == .address ? url : nil
        browser?.pageObserver?.userStartedNavigation(tabID: tab.id)
        if browser?.pendingRemoteLoads.isEmpty == false { browser?.pendingRemoteLoads[tab.id] = nil }
        webView.load(URLRequest(url: url))
    }

    /// Loads an address that came from another device (Browsa Sync). Not a navigation the user started here, so
    /// it (and any redirect it causes) isn't sent back.
    func loadRemotePage(_ url: URL) {
        tab.loadError = nil
        guessedAddress = nil
        webView.load(URLRequest(url: url))
    }

    /// Whether the page has a text field, text area or editable element focused (someone may be typing). Runs in
    /// Browsa's own content world, out of the page's reach.
    func hasFocusedField() async -> Bool {
        let script = "var e=document.activeElement;if(!e)return false;if(e.isContentEditable)return true;"
            + "var t=e.tagName;return t==='INPUT'||t==='TEXTAREA'||t==='SELECT';"
        let answer = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil,
                                                             contentWorld: .world(name: "browsa.sync"))
        return answer as? Bool ?? false
    }

    /// Browsa Sync: tell it when the user touches the page, so a tab that arrived from another device becomes
    /// theirs again. On only while Sync runs; the recognizer never delays or cancels the page's own touches.
    var watchesTouches = false {
        didSet {
            guard watchesTouches != oldValue else { return }
            if watchesTouches {
                let tap = UITapGestureRecognizer(target: self, action: #selector(pageTouched))
                tap.cancelsTouchesInView = false
                tap.delaysTouchesEnded = false
                tap.delegate = self
                webView.addGestureRecognizer(tap)
                touchWatcher = tap
            } else if let touchWatcher {
                webView.removeGestureRecognizer(touchWatcher)
                self.touchWatcher = nil
            }
        }
    }
    private var touchWatcher: UITapGestureRecognizer?

    @objc private func pageTouched() {
        browser?.pageObserver?.userInteracted(tabID: tab.id)
    }

    /// Covers the blank web view with the tab's last picture while it loads. The time limit is for
    /// a restore that never reports back.
    private func showLastPictureUntilPainted() {
        tab.isAwaitingFirstPaint = true
        let tab = self.tab
        Task {
            try? await Task.sleep(for: .seconds(6))
            tab.isAwaitingFirstPaint = false
        }
    }

    /// Called whenever the tab comes on screen, and for the tab on screen when you come back to Browsa.
    func recoverIfNeeded() {
        // The layout can also ask in the background, when iOS has it redrawn.
        guard needsRecovery, UIApplication.shared.applicationState != .background else { return }
        needsRecovery = false
        recover()
    }

    private func recover() {
        webViewLog.notice("recovering by reload: \(self.tab.url?.host() ?? "no host", privacy: .public)")
        showLastPictureUntilPainted()
        reloadOrLoad()
    }

    /// A web view that has no page of its own has nothing for `reload()` to act on, and does nothing. One showing
    /// an error still has the page from before, so it's the address that failed that's tried again.
    func reloadOrLoad() {
        if let failed = tab.loadError?.url, failed != webView.url {
            load(failed, source: .reload)
        } else if webView.url != nil || webView.backForwardList.currentItem != nil {
            // Once iOS has killed a page, WebKit has no address for it, but still knows which page to bring back.
            // Loading it as a new one would put it in the history twice.
            webView.reload()
        } else if let url = tab.url {
            webView.load(URLRequest(url: url))
        }
    }

    /// Restoring saved state can come to nothing, leaving the tab showing a URL the web view doesn't have.
    private func loadIfRestoreStalled() {
        guard webView.url == nil, !webView.isLoading, let url = tab.url else { return }
        webViewLog.notice("restore stalled, loading: \(url.host() ?? "no host", privacy: .public)")
        webView.load(URLRequest(url: url))
    }

    // MARK: Zoom

    func setZoom(_ zoom: Double) {
        if abs(webView.pageZoom - zoom) > 0.001 { webView.pageZoom = zoom }
        if tab.pageZoom != zoom { tab.pageZoom = zoom }
    }

    /// Shows a site at the size saved for it, once each time the tab goes to another site.
    private func useSavedZoom() {
        guard let browser, let url = webView.url ?? tab.url else { return }
        let host = URLNormalizer.displayHost(url)
        guard host != zoomedHost else { return }
        zoomedHost = host
        setZoom(PageZoom.saved(for: host, in: browser.settings.siteZoom))
    }

    // MARK: Desktop or mobile, after a fold

    /// Loads the page again if it's the desktop site on the folded phone, or the mobile one on the inner
    /// display. Only the tab on screen, and not while that would lose something (`PageUse`): then it stays
    /// as it is until the next page, or the next time the tab is shown.
    func matchSiteModeToScreen() {
        siteModeTask?.cancel()
        // A page on its way may have asked for the other kind of site just before the fold.
        guard !isAwaitingNewPage else { matchesSiteModeOnArrival = true; return }
        guard hasWrongSiteMode else { return }
        siteModeTask = Task { [weak self] in
            // The fold finishes first, and one that's undone straight away changes nothing.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, hasWrongSiteMode else { return }
            guard !isAwaitingNewPage else { matchesSiteModeOnArrival = true; return }
            let use = await pageUse()
            guard !Task.isCancelled, hasWrongSiteMode, !isAwaitingNewPage else { return }
            guard SiteMode.mayReload(use) else {
                webViewLog.notice("fold: page in use, left as it is")
                return
            }
            webViewLog.notice("fold: reloading as the \(self.shown.isDesktop == true ? "mobile" : "desktop", privacy: .public) site")
            webView.reloadFromOrigin()
        }
    }

    private var hasWrongSiteMode: Bool {
        guard let browser, browser.pagesFollowTheFold, browser.currentTab?.id == tab.id, tab.loadError == nil,
              let isDesktop = shown.isDesktop, let url = webView.url,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return false }
        return isDesktop != browser.prefersDesktop(for: url)
    }

    /// Asks the page and WebKit what loading it again would interrupt.
    private func pageUse() async -> PageUse {
        let answer = try? await webView.callAsyncJavaScript(PageUse.script, arguments: [:], in: nil,
                                                             contentWorld: .world(name: "browsa.fold")) as? [String: Any]
        let audible = answer?["audible"] as? Bool ?? false
        let silent = answer?["silent"] as? Bool ?? false
        // Media in a frame from another site is missing from the page's own answer, but not from WebKit's.
        let isPlaying = await webView.requestMediaPlaybackState() == .playing
        return PageUse(hasTypedText: answer?["typed"] as? Bool ?? false,
                       isPlaying: audible || (isPlaying && !silent),
                       isInCall: webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none,
                       cameFromAForm: shown.isFormAnswer)
    }

    /// Back and forward can bring a page back whole, as the kind of site it was before the fold, whatever
    /// this navigation asked for. In desktop mode WebKit tells pages they're on a Mac.
    private func checkSiteModeAfterBackOrForward() {
        Task { [weak self] in
            guard let self, let platform = try? await webView.evaluateJavaScript("navigator.platform") as? String,
                  !isAwaitingNewPage, shown.isBackOrForward else { return }
            let isDesktop = platform == "MacIntel"
            guard shown.isDesktop != isDesktop else { return }
            shown.isDesktop = isDesktop
            tab.isDesktopSite = isDesktop
            matchSiteModeToScreen()
        }
    }

    private func newPageArrived(_ arrived: Bool) {
        isAwaitingNewPage = false
        if arrived { shown = asked }
        guard matchesSiteModeOnArrival else { return }
        matchesSiteModeOnArrival = false
        matchSiteModeToScreen()
    }

    /// A frame's activity script reported in.
    func activityChanged(_ report: PageActivity.Report) {
        frameActivity.update(report)
        mediaChanged()
    }

    private func mediaChanged() {
        let media = TabMedia(frameActivity.media)
        if tab.media != media { tab.media = media }
    }

    /// Pops the page's main video out, or puts it back, whatever the site's own player offers.
    func togglePictureInPicture() { frameActivity.perform(.togglePictureInPicture, in: webView) }

    /// Captures state so the web view can be torn down and rebuilt later.
    func freeze() {
        // Not while an address from another device is loading: this would be the old page's list.
        guard browser?.remoteLoads.mayKeepPageState(of: tab.id) ?? true else { return }
        tab.interactionState = webView.interactionState as? Data
    }
}

extension TabSession: WKNavigationDelegate {
    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        tab.loadError = nil
        isAwaitingNewPage = true
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        browser?.remoteLoads.ended(tab.id)
        expandChrome()   // new page: show the full bar
        tab.loadError = nil
        guessedAddress = nil
        tab.isFile = webView.url.map(fileAddresses.contains) ?? false
        browser?.cancelPrompts(for: tab.id)   // dialogs from the previous page are moot
        useSavedZoom()
        frameActivity = PageActivity.Frames()
        mediaChanged()
        newPageArrived(true)
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endRefreshing()
        tab.isAwaitingFirstPaint = false
        if shown.isBackOrForward { checkSiteModeAfterBackOrForward() }
        guard let url = webView.url, !tab.isPrivate else { return }
        let source = pendingVisitSource ?? .link
        pendingVisitSource = nil
        let title = webView.title ?? ""
        browser?.pageObserver?.pageFinishedLoading(tabID: tab.id)
        if let history = browser?.history {
            Task { await history.recordVisit(url: url, title: title, source: source) }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        endRefreshing()
        tab.isAwaitingFirstPaint = false
    }

    /// The page never arrived: show our error page instead of a blank screen.
    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let ns = ServerCertificate.adding(seenCertificates, to: error as NSError, url: webView.url)
        // A typed local address with no https there: it's still on its way, over http.
        if let browser, let url = LocalAddress.httpURL(after: ns, guessed: guessedAddress, in: browser.settings,
                                                       privateExceptions: tab.isPrivate ? browser.privateCertificateExceptions : [:]) {
            guessedAddress = nil
            webView.load(URLRequest(url: url))
            return
        }
        endRefreshing()
        tab.isAwaitingFirstPaint = false
        newPageArrived(false)
        guard !LoadError.isIgnorable(ns) else { return }
        let failed = (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url
        tab.loadError = LoadError(url: failed, error: ns)
        expandChrome()
    }

    /// Password-protected pages (HTTP Basic/Digest/NTLM), and certificates (`serverTrust`).
    public func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust { return serverTrust(challenge.protectionSpace) }
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM].contains(method),
              let browser else { return (.performDefaultHandling, nil) }
        // Three wrong tries in a row: stop asking and let the server's error page show.
        guard challenge.previousFailureCount < 3 else { return (.cancelAuthenticationChallenge, nil) }
        let host = challenge.protectionSpace.host
        let answer = await browser.ask(.credentials(realm: challenge.protectionSpace.realm), host: host,
                                       message: String(localized: "Sign in to \(host)"), from: tab)
        guard case .credentials(let user, let password) = answer else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(user: user, password: password, persistence: .forSession))
    }

    /// Every secure connection asks. The system's own checks decide, unless the user chose to trust this
    /// certificate: then the site loads as if it were trusted.
    private func serverTrust(_ space: URLProtectionSpace) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let trust = space.serverTrust, let certificate = ServerCertificate(space) else {
            return (.performDefaultHandling, nil)
        }
        seenCertificates[certificate.site] = certificate.fingerprint
        guard let browser, browser.trusts(certificate, in: tab) else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webViewLog.error("web process terminated: \(self.tab.url?.host() ?? "no host", privacy: .public), in window \(webView.window != nil, privacy: .public), app state \(UIApplication.shared.applicationState.rawValue, privacy: .public)")
        // iOS kills web content under memory pressure. A tab out of sight waits until it's shown,
        // so a low-memory phone isn't reloading every tab at once.
        guard webView.window != nil else {
            needsRecovery = true
            return
        }
        // With Browsa in the background, a reload would take back the memory iOS just asked for, and being killed for
        // that again isn't the page crashing. Its last picture stands in until you're back.
        guard UIApplication.shared.applicationState == .active else {
            needsRecovery = true
            tab.isAwaitingFirstPaint = true
            return
        }
        // Dying again straight after a reload is the page itself, and reloading would loop forever.
        let diedRecently = lastTermination.map { Date().timeIntervalSince($0) < 10 } ?? false
        lastTermination = .now
        if diedRecently {
            let error = NSError(domain: "Browsa", code: 1,
                                userInfo: [NSLocalizedDescriptionKey: String(localized: "This page keeps crashing.")])
            tab.loadError = LoadError(url: tab.url, error: error)
        } else {
            recover()
        }
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if navigationAction.shouldPerformDownload { return (.download, preferences) }
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return (.allow, preferences) }
        if ["http", "https", "about", "blob", "data", "file"].contains(scheme) {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            // Browsa Sync (nil when it's off): a click, form, back or forward, or reload is the user's own.
            if isMainFrame, navigationAction.navigationType != .other, let observer = browser?.pageObserver {
                observer.userStartedNavigation(tabID: tab.id)
                // The user went elsewhere: an address from another device no longer waits to load here.
                if browser?.pendingRemoteLoads.isEmpty == false { browser?.pendingRemoteLoads[tab.id] = nil }
            }
            // Tracking parameters come off before the page ever sees them. Only plain GET
            // navigations are rewritten, so form posts and redirects with bodies are untouched.
            if isMainFrame, let browser, browser.settings.cleanLinks,
               navigationAction.request.httpMethod ?? "GET" == "GET",
               !browser.settings.blockingDisabled(for: url.host()),
               let clean = LinkCleaner.clean(url) {
                var request = navigationAction.request
                request.url = clean
                webView.load(request)
                return (.cancel, preferences)
            }
            // Adaptive Dark Mode for this load: off unless the setting is on and the system is dark, so a
            // reload or a new page matches the current appearance (WebKit's own switch ignores it).
            if isMainFrame, let browser { AdaptiveDarkMode.setForceDisabled(!browser.adaptiveDarkModeIsActive, in: preferences) }
            // An http:// address is tried over https first, and loaded as written only if that fails.
            if #available(iOS 18.2, macOS 15.2, *) { preferences.preferredHTTPSNavigationPolicy = .automaticFallbackToHTTP }
            // Desktop site on the inner display, mobile on the outer (per-site overrides win).
            if isMainFrame, let browser {
                let desktop = browser.prefersDesktop(for: url)
                preferences.preferredContentMode = desktop ? .desktop : .mobile
                // WebKit's desktop UA would still carry the mobile "Safari" tokens, so send
                // Mac Safari's exact string instead.
                let ua = desktop ? SafariUserAgent.desktop : nil
                if webView.customUserAgent != ua { webView.customUserAgent = ua }
                tab.isDesktopSite = desktop
                asked = PageRequest(isDesktop: desktop, isFormAnswer: navigationAction.request.httpMethod ?? "GET" != "GET",
                                    isBackOrForward: navigationAction.navigationType == .backForward)
            }
            return (.allow, preferences)
        }
        // tel:, mailto:, App Store links, other apps' own links.
        openInApp(url, scheme: scheme, action: navigationAction)
        return (.cancel, preferences)
    }

    /// Anything WebKit can't render inline (zips, dmgs, Content-Disposition: attachment) becomes a download.
    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if let http = navigationResponse.response as? HTTPURLResponse,
           let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().hasPrefix("attachment") {
            return .download
        }
        guard navigationResponse.canShowMIMEType else { return .download }
        if navigationResponse.isForMainFrame, let url = navigationResponse.response.url {
            // A form's answer can't be fetched again by its address, so it doesn't count.
            if PageFile.isFile(mimeType: navigationResponse.response.mimeType), !asked.isFormAnswer {
                fileAddresses.insert(url)
            } else {
                fileAddresses.remove(url)
            }
        }
        return .allow
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        browser?.downloads.adopt(download, from: self)
        closeIfNothingToShow()
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        browser?.downloads.adopt(download, from: self)
        closeIfNothingToShow()
    }

    /// Saves what's at `url` to Downloads, with this tab's sign-ins, and stays on the page.
    func download(_ url: URL) {
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
            guard let self, let browser else { return }
            browser.downloads.adopt(download, from: self)
            browser.showToast("Downloading")
        }
    }

    /// A link opened this tab and turned out to be a download or another app's, so there's no page to show: back to
    /// where it came from.
    func closeIfNothingToShow() {
        guard tab.isOpenedByLink, webView.backForwardList.currentItem == nil else { return }
        // After WebKit has finished handing the download over.
        Task { [weak self] in
            guard let self, let browser, webView.backForwardList.currentItem == nil else { return }
            tab.url = nil   // Nothing to bring back with Reopen Closed Tab.
            browser.close(tab)
        }
    }
}

extension TabSession: WKUIDelegate {
    /// target=_blank and window.open -> new tab in the same space.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let browser, let url = navigationAction.request.url else { return nil }
        // Returning the new web view (built from `configuration`) keeps window.opener working.
        return browser.openPopup(url: url, configuration: configuration, from: tab)
    }

    public func webViewDidClose(_ webView: WKWebView) {
        browser?.close(tab)
    }

    /// The floating video window's "back to page" button. WebKit puts the video back once its page is on
    /// screen, so with another tab showing, the button did nothing. This isn't in the public headers; if it
    /// ever goes, that's what happens again.
    @objc(_webViewFullscreenMayReturnToInline:)
    func webViewFullscreenMayReturnToInline(_ webView: WKWebView) {
        guard let browser, browser.currentTab?.id != tab.id else { return }
        browser.select(tab)
    }

    // MARK: JavaScript dialogs

    private func host(of frame: WKFrameInfo) -> String {
        frame.securityOrigin.host.isEmpty ? (webView.url.map(URLNormalizer.displayHost) ?? String(localized: "This page")) : frame.securityOrigin.host
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        _ = await browser?.ask(.alert, host: host(of: frame), message: message, from: tab)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await browser?.ask(.confirm, host: host(of: frame), message: message, from: tab) == .ok
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                        defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let answer = await browser?.ask(.textInput(defaultText: defaultText ?? ""), host: host(of: frame), message: prompt, from: tab)
        if case .text(let t) = answer { return t }
        return nil
    }

    // MARK: Permissions

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        guard let browser else { return .deny }
        let kind: SitePermission = switch type {
        case .camera: .camera
        case .microphone: .microphone
        default: .cameraAndMicrophone
        }
        return await browser.decide(kind, host: origin.host, tab: tab)
    }

    /// WebKit has no async version of this one: written as async it compiles, but is never called.
    public func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                        initiatedByFrame frame: WKFrameInfo,
                        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        guard let browser else { return decisionHandler(.deny) }
        let host = origin.host
        Task { decisionHandler(await browser.decide(.motion, host: host, tab: tab)) }
    }

    // MARK: Long-press on links

    public func webView(_ webView: WKWebView, contextMenuConfigurationFor elementInfo: WKContextMenuElementInfo) async
        -> UIContextMenuConfiguration? {
        guard let url = elementInfo.linkURL else {
            // Images and other elements keep WebKit's own menu.
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { UIMenu(children: $0) }
        }
        guard let browser else { return nil }
        // Everything the menu needs is read here, on the main actor, so the menu closures only
        // hop back to it to act (UIKit may call them from a nonisolated context).
        let tab = self.tab
        let isFavorite = browser.isFavorite(url)
        let act: @Sendable (@escaping @MainActor (BrowserState, TabSession?) -> Void) -> UIActionHandler = { body in
            { [weak browser, weak self] _ in Task { @MainActor in if let browser { body(browser, self) } } }
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { suggested in
            let open = UIMenu(options: .displayInline, children: [
                UIAction(title: String(localized: "Open in New Tab"), image: UIImage(systemName: "plus.square.on.square"),
                         handler: act { b, _ in b.openLinkInNewTab(url) }),
                UIAction(title: String(localized: "Open in Background"), image: UIImage(systemName: "square.stack"),
                         handler: act { b, _ in b.openInBackground(url, from: tab) }),
            ])
            var more: [UIMenuElement] = [
                UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "link"), handler: act { b, _ in b.copyToPasteboard(url) }),
                UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up"), handler: act { _, s in s?.share(url) }),
            ]
            if PageFile.canDownload(url) {
                more.insert(UIAction(title: String(localized: "Download File"), image: UIImage(systemName: "arrow.down.circle"),
                                     handler: act { _, s in s?.download(url) }), at: 0)
            }
            if !isFavorite {
                more.append(UIAction(title: String(localized: "Add to Favourites"), image: UIImage(systemName: "star"), handler: act { b, _ in
                    b.addFavorite(url: url, title: URLNormalizer.displayHost(url))
                    b.showToast(String(localized: "Added to Favourites"))
                }))
            }
            // Keep WebKit's extras (image actions), minus duplicates.
            let ours: Set<String> = [String(localized: "Open"), String(localized: "Open Link"), String(localized: "Open in New Tab"), String(localized: "Copy Link"), String(localized: "Share…"), String(localized: "Share"), String(localized: "Add to Reading List")]
            let extras = suggested.filter { !ours.contains(($0 as? UIAction)?.title ?? ($0 as? UIMenu)?.title ?? "") }
            return UIMenu(children: [open, UIMenu(options: .displayInline, children: more)]
                          + (extras.isEmpty ? [] : [UIMenu(options: .displayInline, children: extras)]))
        }
    }

    /// Tapping the link preview opens it in this tab, like Safari.
    public func webView(_ webView: WKWebView, contextMenuForElement elementInfo: WKContextMenuElementInfo,
                        willCommitWithAnimator animator: any UIContextMenuInteractionCommitAnimating) {
        guard let url = elementInfo.linkURL else { return }
        animator.addCompletion { [weak self] in self?.load(url, source: .link) }
    }

    private func share(_ url: URL) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = webView
        vc.popoverPresentationController?.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
        var top = webView.window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        top?.present(vc, animated: true)
    }
}
extension TabSession {
    /// The visible page, drawn at a reduced scale. Returns nil when the web view isn't in a window.
    func renderThumbnail(maxWidth: CGFloat = 420) -> UIImage? {
        guard webView.window != nil, webView.bounds.width > 0 else { return nil }
        let bounds = webView.bounds
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(webView.window?.screen.scale ?? 2, maxWidth / bounds.width * 2)
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            webView.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
    }
}


extension TabSession: UIGestureRecognizerDelegate {
    /// The touch watcher recognizes alongside the page's own gestures, never instead of them.
    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                  shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif
