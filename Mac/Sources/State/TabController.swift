import AppKit
import Observation
import BrowserCore
import BrowserEngine
import Suggest
import SyncWiring

/// Ties one tab to its live page: mirrors the page's state onto the tab, and answers the page's
/// questions for the browser.
@MainActor
final class TabController: EnginePageDelegate {
    let tab: BrowserTab
    /// The engine the page runs on (`EngineInfo.id`): WebKit, or Chromium for a call tab.
    let engineID: String
    private(set) var page: (any EnginePage)!
    private weak var library: Library?
    /// The window showing this tab, if any.
    private var window: Browser? { library?.window(showing: tab) }
    /// How the next finished load should count in history.
    private var pendingSource: Frecency.VisitSource?
    /// The address on its way, if its https was only a guess (`LocalAddress`).
    private var guessedAddress: URL?
    /// The address last given to `load`, as opposed to one the page went to by itself.
    private var askedFor: URL?
    /// The page's process died while it was out of sight. Reload when it's shown again.
    private var needsRecovery = false
    private var lastTermination: Date?

    init(tab: BrowserTab, library: Library, engineID: String? = nil, makePage: (TabController) -> any EnginePage) {
        self.tab = tab
        self.engineID = engineID ?? library.engine.info.id
        self.library = library
        page = makePage(self)
        page.delegate = self
        if let host = tab.url?.host() { setZoom(Preferences.zoom(for: host)) }
        mirror()
    }

    /// Copies the page's live state onto the tab whenever it changes.
    private func mirror() {
        guard let page else { return }
        withObservationTracking {
            let s = page.state
            _ = (s.url, s.title, s.progress, s.isLoading, s.canGoBack, s.canGoForward, s.isSecure, s.camera, s.microphone, s.media)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.sync()
                self?.mirror()
            }
        }
        sync()
    }

    private func sync() {
        guard let s = page?.state else { return }
        if let url = s.url, tab.url != url {
            tab.url = url
            // Browsa Sync (nil when it's off): the address changed, by a commit or the page itself.
            if !tab.isPrivate, let sync = library?.syncCoordinator { sync.pageAddressChanged(tab: tab) }
        }
        if !s.title.isEmpty, tab.title != s.title { tab.title = s.title }
        // Only real changes, so views watching the tab don't redraw for nothing.
        if tab.estimatedProgress != s.progress { tab.estimatedProgress = s.progress }
        if tab.isLoading != s.isLoading { tab.isLoading = s.isLoading }
        if tab.canGoBack != s.canGoBack { tab.canGoBack = s.canGoBack }
        if tab.canGoForward != s.canGoForward { tab.canGoForward = s.canGoForward }
        if tab.isSecure != s.isSecure { tab.isSecure = s.isSecure }
        let call = s.camera == .off && s.microphone == .off ? nil : TabCall(camera: s.camera == .on, microphone: s.microphone == .on)
        if tab.call != call { tab.call = call }
        let m = s.media
        let media = TabMedia(hasVideo: m.hasVideo, isPlaying: m.isPlaying, hasPlayed: m.hasPlayed,
                             isAudible: m.isAudible, isWatching: m.isWatching, isPictureInPicture: m.isPictureInPicture)
        if tab.media != media {
            let wasOut = tab.media.isPictureInPicture
            tab.media = media
            if wasOut, !media.isPictureInPicture { library?.videoPiP.didLeavePictureInPicture(tab) }
        }
    }

    func load(_ url: URL, source: Frecency.VisitSource) {
        if let library, library.needsEngineSwap(self, to: url) {
            library.swapEngine(of: tab, to: url, source: source)
            return
        }
        switch source {
        case .typed, .address, .bookmark: library?.agents?.userLeads(tab)
        case .link, .reload: break
        }
        pendingSource = source
        guessedAddress = source == .address ? url : nil
        askedFor = url
        tab.loadError = nil
        library?.syncCoordinator?.userStartedNavigation(tabID: tab.id)
        if library?.pendingRemoteLoads.isEmpty == false { library?.pendingRemoteLoads[tab.id] = nil }
        page.load(url)
    }

    /// Loads an address that came from another device (Browsa Sync). Not the user's own navigation, so it (and
    /// any redirect it causes) isn't sent back.
    func loadRemotePage(_ url: URL) {
        if let library, library.needsEngineSwap(self, to: url) {
            library.swapEngine(of: tab, to: url, source: .link)
            return
        }
        tab.loadError = nil
        guessedAddress = nil
        page.load(url)
    }

    /// Whether the page has a text field, text area or editable element focused (someone may be typing).
    func hasFocusedField() async -> Bool {
        let script = "var e=document.activeElement;if(!e)return false;if(e.isContentEditable)return true;"
            + "var t=e.tagName;return t==='INPUT'||t==='TEXTAREA'||t==='SELECT';"
        return (try? await page.evaluate(script, inWorld: "browsa.sync")) as? Bool ?? false
    }

    func freeze() {
        // Not while an address from another device is loading: this would be the old page's list.
        guard library?.remoteLoads.mayKeepPageState(of: tab.id) ?? true else { return }
        if let state = page?.sessionState() { tab.interactionState = state }
    }

    func recoverIfNeeded() {
        guard needsRecovery else { return }
        needsRecovery = false
        page.reload()
    }

    // MARK: Zoom

    /// Zooms the page and keeps the tab's copy in step, so the address bar's badge updates straight away.
    private func setZoom(_ z: Double) {
        page.zoom = z
        if tab.pageZoom != z { tab.pageZoom = z }
    }

    /// After the zoom for all sites changed (Settings › Accessibility).
    func applySavedZoom() {
        if let host = tab.url?.host() { setZoom(Preferences.zoom(for: host)) }
    }

    func zoom(by direction: Int) {
        // Actual Size goes back to the zoom you chose for all sites.
        let next = direction == 0 ? Preferences.defaultZoom : PageZoom.step(from: page.zoom, direction > 0 ? .bigger : .smaller)
        setZoom(next)
        // Private tabs zoom for now only: the saved per-site zoom would record the host.
        if !tab.isPrivate, let host = tab.url?.host() { Preferences.setZoom(next, for: host) }
        window?.showToast(direction == 0 && next == 1 ? String(localized: "Actual Size") : String(localized: "Zoom \(PageZoom.percent(next))"))
    }

    // MARK: EnginePageDelegate

    func pageWantsVideoBack(_ page: any EnginePage) {
        library?.videoPiP.bringBack(tab)
    }

    /// The page scrolled: the showing window's floating address bar leaves on the way down. A jump far
    /// past a flick is scroll restoration (back/forward returning to where you were), not a gesture,
    /// so it leaves the bar alone.
    func page(_ page: any EnginePage, didScroll delta: Double) {
        PageSurface.pageScrolled()
        guard abs(delta) < 8000 else { return }
        window?.notePageScrolled(CGFloat(delta))
    }

    func pageReachedTop(_ page: any EnginePage) { window?.notePageReachedTop() }

    func page(_ page: any EnginePage, decide request: NavigationRequest) async -> NavigationDecision {
        guard let library else { return .allow }
        // Browsa Sync (nil when it's off): a click, form, back or forward, or reload is the user's own.
        if request.isMainFrame, request.kind != .other, !request.wantsNewTab, !request.wantsGlance,
           let sync = library.syncCoordinator {
            sync.userStartedNavigation(tabID: tab.id)
            // The user went elsewhere: an address from another device no longer waits to load here.
            if !library.pendingRemoteLoads.isEmpty { library.pendingRemoteLoads[tab.id] = nil }
        }
        if request.wantsGlance {
            guard let window = library.window(showing: tab) ?? library.activeWindow else { return .allow }
            window.openGlance(request.url, isPrivate: tab.isPrivate)
            return .cancel
        }
        if request.wantsNewTab {
            library.openInNewTab(request.url, from: tab, foreground: request.wantsForeground)
            return .cancel
        }
        // A collection someone shared: Browsa offers to add it, rather than open the page that lists it.
        if request.isMainFrame, SharedCollection(link: request.url) != nil, let window = library.window(showing: tab) ?? library.activeWindow {
            let url = request.url
            Task {
                _ = window.openSharedCollection(url)
                if tab.url == nil || tab.url == url { window.close(tab) }
            }
            return .cancel
        }
        // Your own click on a link, not an agent's, which comes without the mouse.
        if request.isMainFrame, request.kind == .link, NSApp.isActive, library.window(showing: tab) != nil,
           CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseUp) < 1 {
            library.agents.userLeads(tab)
        }
        let scheme = request.url.scheme?.lowercased() ?? ""
        guard ["http", "https", "about", "blob", "data", "file", "javascript", "webkit-extension", "chrome-extension"].contains(scheme) else {
            // mailto:, zoommtg:, App Store links and the like belong to other apps. Browsa asks first (as
            // Chrome does), so a page can't throw you into an app: Zoom's join page fires zoommtg: on its
            // own, and saying no keeps its "join from your browser" option. Email links just open.
            Task { await openInApp(request) }
            return .cancel
        }
        // A call site (or leaving one) moves the tab to the engine it runs on.
        if request.isMainFrame, request.method == "GET", library.needsEngineSwap(self, to: request.url) {
            library.swapEngine(of: tab, to: request.url)
            return .cancel
        }
        // In private windows always: there's no reason a link should say who sent you there.
        if request.isMainFrame, library.settings.cleanLinks || (tab.isPrivate && library.protectsPrivateWindows), request.method == "GET",
           !library.settings.blockingDisabled(for: request.url.host()),
           let clean = LinkCleaner.clean(request.url) {
            return .redirect(clean)
        }
        return .allow
    }

    /// Hands a link to the app that opens it, asking first, as Safari and Chrome do: a page could
    /// otherwise launch Zoom, FaceTime or the App Store by itself. "Always Open" and "Don't Open" are
    /// kept per site and per kind of link (Slite documents from slite.com, say). "Open" and "Not Now"
    /// aren't kept, so the site asks again next time. A frame inside the page (an ad, an embed) only
    /// gets to ask when it was a click on a link. Email links open straight away.
    private func openInApp(_ request: NavigationRequest) async {
        let url = request.url
        let scheme = url.scheme?.lowercased() ?? ""
        guard request.isMainFrame || request.kind == .link else { return }
        // An agent's click isn't yours: it doesn't start a call or an email, or open an app you always let the site open.
        if let agents = library?.agents, agents.isWorking(in: tab) {
            agents.holdBack(tab, "The page wanted to open another app (\(scheme): link). Browsa doesn't open apps for agents. If it's needed, use page_handoff so the user can click it.")
            return
        }
        if scheme == "mailto" {
            // On the website you picked (in its Space, if it has a rule), or in the app you picked.
            if let page = EmailLinks.page(for: url), let window {
                window.newTab(url: page, isPrivate: tab.isPrivate, source: .link)
                return
            }
            if EmailLinks.app != nil { EmailLinks.openInApp(url); return }
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else {
            window?.showToast(String(localized: "No app on this Mac opens \(scheme): links"))
            return
        }
        // Typed into the address bar on an empty tab, an email link, or a phone, FaceTime or message link you
        // clicked: nothing to ask. A page firing a call or message link by itself asks, as Safari does.
        let clickedContact = ["tel", "facetime", "facetime-audio", "sms"].contains(scheme) && request.kind == .link
        let isTyped = pendingSource == .typed && request.kind != .link && url == askedFor
        guard scheme != "mailto", !clickedContact, !isTyped else {
            NSWorkspace.shared.open(url)
            return
        }
        guard let library else { return }
        // An empty window a site opened has no address of its own. It used to open apps without asking.
        let site = page.state.url?.host() ?? tab.url.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0.host() : nil }
        let host = site ?? Prompt.Kind.noSite
        let app = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        let isPrivate = tab.isPrivate
        switch site.flatMap({ Self.openAppAnswer(library, host: $0, scheme: scheme, isPrivate: tab.isPrivate) }) {
        case true?:
            NSWorkspace.shared.open(url)
            window?.showToast(String(localized: "Opened in \(app)"), actions: [
                ToastAction(title: String(localized: "Stop Always Opening")) { [weak library] in
                    library.map { Self.setOpenAppAnswer(nil, in: $0, host: host, scheme: scheme, isPrivate: isPrivate) }
                }
            ])
            return
        case false?:
            // Said Don't Open. A click still says why nothing happened; a page firing it by itself stays quiet.
            if request.kind == .link {
                window?.showToast(String(localized: "\(host) can't open \(app)"), actions: [
                    ToastAction(title: String(localized: "Ask Again")) { [weak library] in
                        library.map { Self.setOpenAppAnswer(nil, in: $0, host: host, scheme: scheme, isPrivate: isPrivate) }
                    }
                ])
            }
            return
        case nil:
            break
        }
        // A page that fires its app link by itself on every load (Zoom's join page) asks once per tab
        // after "Not Now". A click on a link always asks.
        let declineKey = host + " " + scheme
        if request.kind != .link, declinedApps.contains(declineKey) { return }
        // One question at a time: a page firing the link again while it's asking doesn't stack another.
        guard !askingApps.contains(declineKey), let window else { return }
        askingApps.insert(declineKey)
        let answer = await window.ask(.openApp(app: app, appURL: appURL, host: host), from: tab)
        askingApps.remove(declineKey)
        switch answer {
        case Prompt.alwaysOpen:
            if let site { Self.setOpenAppAnswer(true, in: library, host: site, scheme: scheme, isPrivate: tab.isPrivate) }
            NSWorkspace.shared.open(url)
        case Prompt.neverOpen:
            if let site { Self.setOpenAppAnswer(false, in: library, host: site, scheme: scheme, isPrivate: tab.isPrivate) }
            else { declinedApps.insert(declineKey) }
        case .ok:
            NSWorkspace.shared.open(url)
        default:
            declinedApps.insert(declineKey)
        }
    }

    /// "Not Now" answers in this tab, as "host scheme", so a page can't ask again by itself.
    private var declinedApps: Set<String> = []
    /// Open-in-app questions showing now, as "host scheme".
    private var askingApps: Set<String> = []

    /// Saved open-in-app answers live in the site's permissions as "open:slite" (true Always Open,
    /// false Don't Open). Before these choices Browsa kept every answer as "app:slite", an Esc
    /// included, so of those only a yes still counts.
    static let openAppPrefix = "open:"
    private static let legacyOpenAppPrefix = "app:"

    /// Always Open (true), Don't Open (false), or ask (nil). A private tab also sees its own answers.
    static func openAppAnswer(_ library: Library, host: String, scheme: String, isPrivate: Bool) -> Bool? {
        let saved = library.sitePermissions(for: host, isPrivate: isPrivate)
        if let answer = saved[openAppPrefix + scheme] { return answer }
        return saved[legacyOpenAppPrefix + scheme] == true ? true : nil
    }

    /// Keeps an answer. From a private tab it lasts until the private space closes and isn't saved.
    static func setOpenAppAnswer(_ answer: Bool?, in library: Library, host: String, scheme: String, isPrivate: Bool) {
        if !isPrivate { library.setSitePermission(legacyOpenAppPrefix + scheme, nil, for: host, isPrivate: false) }
        library.setSitePermission(openAppPrefix + scheme, answer, for: host, isPrivate: isPrivate)
    }

    /// A site's saved open-in-app answers (from its permissions), by kind of link ("slite"), ignoring an old saved "no".
    static func openAppAnswers(_ saved: [String: Bool]) -> [String: Bool] {
        var answers: [String: Bool] = [:]
        for (key, value) in saved {
            if key.hasPrefix(legacyOpenAppPrefix), value { answers[String(key.dropFirst(legacyOpenAppPrefix.count))] = true }
        }
        for (key, value) in saved where key.hasPrefix(openAppPrefix) {
            answers[String(key.dropFirst(openAppPrefix.count))] = value
        }
        return answers
    }

    static func isOpenAppKey(_ key: String) -> Bool { key.hasPrefix(openAppPrefix) || key.hasPrefix(legacyOpenAppPrefix) }

    /// The app that opens one kind of link ("slite" is Slite), or the kind of link when no app does now.
    static func appName(forScheme scheme: String) -> String {
        guard let url = URL(string: scheme + "://"), let app = NSWorkspace.shared.urlForApplication(toOpen: url) else { return scheme + String(localized: ": links") }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    func page(_ page: any EnginePage, didCommit url: URL?) {
        library?.remoteLoads.ended(tab.id)
        tab.loadGeneration += 1
        tab.loadError = nil
        guessedAddress = nil
        if library?.pageFeeds[tab.id] != nil { library?.pageFeeds[tab.id] = nil }
        library?.windows.forEach { $0.cancelPrompts(for: tab.id); $0.closeReader(for: tab, unlessAt: url) }
        if let library { page.isMuted = library.isMuted(tab) }
        if let host = url?.host() {
            let z = Preferences.zoom(for: host)
            if abs(page.zoom - z) > 0.001 { setZoom(z) }
        }
    }

    func page(_ page: any EnginePage, didFinish url: URL, title: String) {
        library?.syncCoordinator?.pageFinishedLoading(tabID: tab.id)
        library?.scheduleSave()
        library?.liveFolderPageFinished(url, in: tab)
        Task { [weak self] in
            guard let self else { return }
            await self.library?.detectPageFeed(page, url: url, in: self.tab)
        }
        guard !tab.isPrivate, let history = library?.history else { pendingSource = nil; return }
        let source = pendingSource ?? .link
        pendingSource = nil
        Task { await history.recordVisit(url: url, title: title, source: source) }
    }

    func page(_ page: any EnginePage, didFailWith error: NSError) {
        // A typed local address with no https there: it's still on its way, over http.
        if let library, let url = LocalAddress.httpURL(after: error, guessed: guessedAddress, in: library.settings,
                                                       privateExceptions: tab.isPrivate ? library.privateCertificateExceptions : [:]) {
            guessedAddress = nil
            page.load(url)
            return
        }
        let failed = (error.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? page.state.url
        tab.loadGeneration += 1
        tab.loadError = LoadError(url: failed, error: error)
    }

    func pageContentProcessDidTerminate(_ page: any EnginePage) {
        guard window != nil else { needsRecovery = true; return }
        // Dying again straight after a reload is the page itself; reloading would loop.
        let diedRecently = lastTermination.map { Date().timeIntervalSince($0) < 10 } ?? false
        lastTermination = .now
        if diedRecently {
            tab.loadError = LoadError(url: tab.url, error: NSError(domain: "Browsa", code: 1,
                                                                   userInfo: [NSLocalizedDescriptionKey: String(localized: "This page keeps crashing.")]))
        } else {
            page.reload()
        }
    }

    func page(_ page: any EnginePage, openedPopup popup: any EnginePage, url: URL?) -> (any EnginePageDelegate)? {
        library?.openPopup(from: tab, page: popup, url: url)
    }

    /// A sized popup (a sign-in, usually) gets a small window of its own, as in Safari and Chrome, so the
    /// tab list stays as it was. Anything else becomes a tab under this one.
    func page(_ page: any EnginePage, openedPopup popup: any EnginePage, url: URL?,
              features: PopupFeatures) -> (any EnginePageDelegate)? {
        guard let library else { return nil }
        // An agent works in tabs: a window of its own would land on your screen, and the agent couldn't use it.
        if features.wantsWindow, !library.agents.isWorking(in: tab) { return library.openPopupWindow(from: tab, page: popup, features: features) }
        return library.openPopup(from: tab, page: popup, url: url)
    }

    func pageDidRequestClose(_ page: any EnginePage) {
        library?.close(tab)
    }

    func page(_ page: any EnginePage, show dialog: EngineDialog) async -> EngineDialogResponse {
        // Nobody's looking, so nobody can answer. The agent hears what it said.
        if let agents = library?.agents, agents.isWorking(in: tab), library?.window(showing: tab) == nil {
            switch dialog {
            case .alert(_, let message): agents.holdBack(tab, "The page said: “\(message.prefix(300))”")
            case .confirm(_, let message), .prompt(_, let message, _):
                agents.holdBack(tab, "The page asked: “\(message.prefix(300))” It got Cancel, as the user isn't watching this tab. If the answer should be yes, use page_handoff.")
            case .credentials: agents.holdBack(tab, "The page wants a user name and password. Use page_handoff so the user can sign in.")
            }
            return .cancel
        }
        guard let window else { return .cancel }
        return await window.ask(.dialog(dialog), from: tab)
    }

    func page(_ page: any EnginePage, requestPermission permission: EnginePermission, host: String) async -> Bool {
        guard let library else { return false }
        // Screen sharing is asked every time, like other browsers do.
        let remembers = permission != .screen
        if remembers, let saved = library.sitePermissions(for: host, isPrivate: tab.isPrivate)[permission.rawValue] { return saved }
        guard let window else { return false }
        let answer = await window.ask(.permission(permission, host: host), from: tab)
        // Cancelled because the tab went away: don't remember a "no" the user never gave.
        guard answer != .cancel || window.currentTab?.id == tab.id else { return false }
        let granted = answer == .ok
        // A private tab's answer lasts until the private space closes, and isn't saved.
        if permission == .notifications, granted { SiteNotifications.shared.requestAuthorization(in: window) }
        if remembers { library.setSitePermission(permission.rawValue, granted, for: host, isPrivate: tab.isPrivate) }
        return granted
    }

    func page(_ page: any EnginePage, httpsPolicyFor url: URL) -> HTTPSPolicy {
        library?.httpsPolicy(for: url, isPrivate: tab.isPrivate) ?? .prefer
    }

    func page(_ page: any EnginePage, trusts certificate: ServerCertificate) -> Bool {
        guard let library else { return false }
        return library.settings.trusts(certificate, privateExceptions: tab.isPrivate ? library.privateCertificateExceptions : [:])
    }

    /// "Visit Anyway" on a certificate error: trust the certificate the site showed, then load it again.
    /// A private tab's exception lasts until the private space closes, and isn't saved.
    func visitAnyway() {
        if let error = tab.loadError, error.kind == .unencrypted, let url = error.url, let library {
            library.allowUnencrypted(url, isPrivate: tab.isPrivate)
            load(url, source: .typed)
            return
        }
        guard let error = tab.loadError, let fingerprint = error.certificateFingerprint,
              let url = error.url, let host = url.host(), let library else { return }
        let site = ServerCertificate.site(host: host, port: url.port)
        if tab.isPrivate {
            library.privateCertificateExceptions[site] = fingerprint
        } else {
            library.settings.certificateExceptions[site] = fingerprint
        }
        load(url, source: .typed)
    }

    func page(_ page: any EnginePage, showNotification notification: WebNotification) async -> Bool {
        guard !tab.isPrivate else { return false }
        return await SiteNotifications.shared.show(notification, from: tab, in: window ?? library?.activeWindow)
    }

    func page(_ page: any EnginePage, closeNotification id: String, tag: String?) {
        SiteNotifications.shared.close(tab: tab.id, id: id, tag: tag)
    }

    func page(_ page: any EnginePage, chooseFiles request: FileChooserRequest) async -> [URL]? {
        if let agents = library?.agents, agents.isWorking(in: tab) {
            agents.holdBack(tab, "The page asked for a file. Browsa doesn't choose files for agents: use page_handoff so the user can.")
            return nil
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = request.allowsMultiple
        panel.canChooseDirectories = request.allowsDirectories
        panel.canChooseFiles = true
        if let window = page.view.window ?? NSApp.keyWindow {
            return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
        }
        return panel.runModal() == .OK ? panel.urls : nil
    }

    func page(_ page: any EnginePage, didStartDownload download: EngineDownload) {
        guard let library else { return }
        library.add(download, from: window)
    }

    func page(_ page: any EnginePage, wasSharedWithExtension name: String) {
        window?.showToast(String(localized: "\(name) can see this site until tomorrow"), actions: [
            ToastAction(title: String(localized: "Reload")) { [weak page] in page?.reload() }
        ])
    }

    func pageDidDeclineCookieBanner(_ page: any EnginePage) {
        guard let browser = window, let url = page.state.url,
              browser.lastCookieToastURL != url else { return }
        browser.lastCookieToastURL = url
        browser.showToast(String(localized: "Cookie banner declined"))
    }
}
