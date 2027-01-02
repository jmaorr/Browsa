#if os(macOS)
import AppKit
import WebKit
import OSLog
import Network
import BrowserEngine
import BrowserCore

let engineLog = Logger(subsystem: "com.orriginal.browsa", category: "webkit")

/// The WebKit engine: every page is a WKWebView, the same engine Safari uses.
///
/// Blocking uses BrowserCore's AdGuard-derived content rule lists and DuckDuckGo's autoconsent,
/// exactly like the iOS app.
@MainActor
public final class WebKitEngine: BrowserEngine, CallAudioConfigurable, BoostsConfigurable, WebNotificationsConfigurable, LookupConfigurable,
                                  PageAccessibilityConfigurable {
    public let info: EngineInfo
    public var downloadsDirectory: URL
    public var developerToolsEnabled = false {
        didSet {
            for c in [standardConfiguration, ephemeralConfiguration] + profileConfigurations.values {
                Self.setDeveloperExtras(developerToolsEnabled, on: c)
            }
            for page in livePages.values.compactMap(\.page) {
                Self.setDeveloperExtras(developerToolsEnabled, on: page.webView.configuration)
            }
        }
    }

    /// WebKit only offers Inspect Element in the context menu with this preference on. It has no
    /// public setter; Safari's Develop menu can inspect Browsa's pages either way (`isInspectable`).
    private static func setDeveloperExtras(_ on: Bool, on configuration: WKWebViewConfiguration) {
        configuration.preferences.setValue(on, forKey: "developerExtrasEnabled")
    }

    /// Browsa's own mic processing for calls (Resources/call-audio.js) instead of Apple's voice
    /// processing, which lets echo through and over-boosts some audio interfaces. Applies to pages
    /// loaded after it changes.
    public var callAudioProcessing = true {
        didSet { if callAudioProcessing != oldValue { for controller in allContentControllers { install(on: controller, rules: false) } } }
    }
    /// Settings › Audio. Pages read it about once a second while a call runs, so changes apply live;
    /// switching processing to the system's applies to pages loaded after.
    public var callAudio = CallAudioTuning() {
        didSet { callAudioProcessing = callAudio.processing == .browsa }
    }
    public var onCallAudioStats: ((CallAudioStats) -> Void)?
    /// Boosts turned on, by id. Pages loaded later get them from their user scripts; pages open now on
    /// a style's site get it added or taken away in place.
    public var enabledBoosts: Set<String> = [] {
        didSet {
            guard enabledBoosts != oldValue else { return }
            for controller in allContentControllers { install(on: controller, rules: false) }
            let changed = enabledBoosts.symmetricDifference(oldValue)
            for page in livePages.values.compactMap(\.page) {
                for style in Boost.all where changed.contains(style.id) && style.matches(page.webView.url) {
                    let source = enabledBoosts.contains(style.id) ? style.enableSource : style.disableSource
                    page.webView.evaluateJavaScript(source, completionHandler: nil)
                }
            }
        }
    }
    /// Boosts people made, that are on. See `BoostsConfigurable.userBoosts`.
    public var userBoosts: [PageBoost] = [] {
        didSet {
            guard userBoosts != oldValue else { return }
            for controller in allContentControllers { install(on: controller, rules: false) }
        }
    }
    private static let callAudioScript: WKUserScript? = {
        guard let url = Bundle.module.url(forResource: "call-audio", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // In a block with the bridge helper, which the script reaches Browsa through (PageBridge).
        return WKUserScript(source: "{\n" + PageBridge.pageHelper + "\n" + source + "\n}", injectionTime: .atDocumentStart,
                            forMainFrameOnly: false, in: .page)
    }()

    private let standardConfiguration: WKWebViewConfiguration
    private var ephemeralConfiguration: WKWebViewConfiguration
    /// One per `.persistent` profile, made on first use: the standard configuration with the
    /// profile's own data store. Copies share the content controller and extension controller, so
    /// rules, scripts and extensions reach every profile.
    private var profileConfigurations: [UUID: WKWebViewConfiguration] = [:]
    /// For pages the app renders (Reader): no storage, no JavaScript, no rules or scripts.
    private let staticConfiguration: WKWebViewConfiguration
    private var ruleLists: [WKContentRuleList] = []
    /// For private pages: the same, and always the tracker list (`protectsPrivatePages`).
    private var privateRuleLists: [WKContentRuleList] = []
    private var blocking = BlockingConfiguration(isEnabled: false, ruleGroups: [], allowlist: [], declineCookieBanners: false)
    /// Pages that are alive, to reach their content controllers and map script messages back.
    private var livePages: [ObjectIdentifier: WeakPage] = [:]

    // MARK: Notifications

    /// Content controllers that already have the notifications handler.
    private let notificationControllers = NSHashTable<WKUserContentController>.weakObjects()

    public var notificationPermissions: [String: Bool] = [:] {
        didSet { if notificationPermissions != oldValue { for controller in allContentControllers { install(on: controller, rules: false) } } }
    }

    public func notificationClicked(_ id: String, on page: any EnginePage) {
        guard let page = page as? WebKitPage, let id = WebNotifications.Handler.cleanID(id) else { return }
        page.webView.evaluateJavaScript("window.\(WebNotifications.eventFunction) && window.\(WebNotifications.eventFunction)('\(id)', 'click')",
                                        in: nil, in: .page) { _ in }
    }
    private var rulesReady = false
    private var waitingForRules: [() -> Void] = []
    let downloads = DownloadBridge()
    /// `WebKitExtensions` on macOS 15.4 and later. Typed loosely: stored properties can't be gated by OS version.
    private let extensionSupport: AnyObject?
    @available(macOS 15.4, *)
    var webExtensions: WebKitExtensions? { extensionSupport as? WebKitExtensions }
    #if DEBUG
    /// Debug checks: the extensions listening to what's playing.
    public var debugTabAudioListeners: [String] {
        if #available(macOS 15.4, *) { return ExtensionTabAudio.listeners }
        return []
    }

    /// Debug checks: runs a script in the extension popup that's open.
    public func debugPopup(_ script: String) async -> String {
        guard #available(macOS 15.4, *), let web = ExtensionPopup.shared.debugWeb else { return "no popup open" }
        do { return try await web.callAsyncJavaScript(script, contentWorld: .page).map { "\($0)" } ?? "null" } catch { return "\(error)" }
    }

    /// Debug checks: each loaded extension's id, name, popup page and manifest.
    public func debugExtensionPopups() -> [(id: String, name: String, popup: URL?, manifest: [String: Any], errors: [String])] {
        if #available(macOS 15.4, *) { return webExtensions?.debugPopups() ?? [] }
        return []
    }

    /// Debug checks: the extension popup popover's window while one is up, and closing it.
    public func debugPopupWindow() -> NSWindow? {
        if #available(macOS 15.4, *) { return ExtensionPopup.shared.debugWindow }
        return nil
    }
    public func debugClosePopup() {
        if #available(macOS 15.4, *) { ExtensionPopup.shared.close() }
    }
    #endif

    public init(downloadsDirectory: URL = URL.downloadsDirectory) {
        self.downloadsDirectory = downloadsDirectory
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var caps: EngineCapabilities = [.contentBlocking, .isolatedScripts, .sessionRestore, .pageZoom, .findInPage, .developerTools]
        // WebKit runs passkeys and security keys for any site only in apps carrying Apple's managed
        // com.apple.developer.web-browser.public-key-credential entitlement. Only a release built with
        // BROWSA_PASSKEYS=1 has it (tools/mac-passkeys.sh signs it in with Apple's provisioning profile),
        // and the same switch sets this Info.plist key (a "YES" string, like BrowsaUpdates);
        // docs/mac-releases.md, "Passkeys for websites".
        let passkeyFlag: Any? = Bundle.main.object(forInfoDictionaryKey: "BrowsaHasBrowserEntitlement")
        if passkeyFlag as? String == "YES" || passkeyFlag as? Bool == true { caps.insert(.passkeys) }
        standardConfiguration = Self.makeConfiguration(store: .default())
        ephemeralConfiguration = Self.makeConfiguration(store: .nonPersistent())
        // Extensions only reach web views made from a configuration that already has the controller.
        if #available(macOS 15.4, *) {
            let ext = WebKitExtensions()
            standardConfiguration.webExtensionController = ext.controller
            ephemeralConfiguration.webExtensionController = ext.controller
            extensionSupport = ext
            caps.insert(.webExtensions)
        } else {
            extensionSupport = nil
        }
        info = EngineInfo(id: "webkit", name: "WebKit", version: "macOS \(os.majorVersion).\(os.minorVersion)", capabilities: caps)
        staticConfiguration = Self.makeConfiguration(store: .nonPersistent())
        staticConfiguration.defaultWebpagePreferences.allowsContentJavaScript = false
        downloads.engine = self
        // An extension's chrome.proxy (Proton VPN) lands here and is applied to the data stores. Set last:
        // the closure captures self, which Swift allows only once every stored property has a value.
        if #available(macOS 15.4, *) {
            ExtensionProxy.apply = { [weak self] config, includePrivate in
                self?.applyExtensionProxy(config, includePrivate: includePrivate)
            }
        }
    }

    static func makeConfiguration(store: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.upgradeKnownHostsToHTTPS = true
        // Sound waits for a click, as in Safari; muted video (previews, GIF-like loops) plays on its own.
        c.mediaTypesRequiringUserActionForPlayback = AudioBench.isEnabled ? [] : .audio
        c.defaultWebpagePreferences.preferredContentMode = .desktop
        // Sites' own fullscreen buttons (YouTube, Netflix) work on the Mac.
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isTextInteractionEnabled = true
        c.allowsAirPlayForMediaPlayback = true
        // Picture in picture for any video (Browsa's button, ⌥⌘P, popping out when you switch tabs). On by
        // default in WebKit; set in case a build ships it off. Private API, so only where it answers.
        if c.preferences.responds(to: NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")) {
            c.preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
        }
        // WKWebView's default user agent leaves out Safari's "Version/… Safari/…" tokens, and some
        // sites then serve older pages or call the browser unsupported.
        c.applicationNameForUserAgent = SafariUserAgent.applicationName
        MainActor.assumeIsolated {
            PrivacySwitches.preventCrossSiteTracking(in: store)
            PrivacySwitches.filterLinkDecoration(true, in: c.preferences)
            PrivacySwitches.backspaceStays(c.preferences)
        }
        return c
    }

    // MARK: Pages

    public func makePage(options: PageOptions, delegate: any EnginePageDelegate) -> any EnginePage {
        if !options.allowsJavaScript {
            let page = WebKitPage(configuration: staticConfiguration, engine: self, profile: .ephemeral)
            page.delegate = delegate
            if pageAccessibility.reducesMotion { AccessibleStyle.moveImages(false, in: page.webView) }
            if let url = options.url { page.load(url) }
            return page
        }
        var configuration = self.configuration(for: options.profile)
        if #available(macOS 15.4, *), let url = options.url, let own = webExtensions?.configuration(for: url) {
            configuration = own
        }
        let page = WebKitPage(configuration: configuration, engine: self, profile: options.profile)
        page.delegate = delegate
        register(page)
        if options.sessionState != nil || options.url != nil {
            afterRules { [weak page] in
                guard let page else { return }
                if let state = options.sessionState {
                    page.restore(state, fallback: options.url)
                } else if let url = options.url, options.skipsCache {
                    page.loadFresh(url)
                } else if let url = options.url {
                    page.load(url)
                }
            }
        }
        return page
    }

    func configuration(for profile: BrowsingProfile) -> WKWebViewConfiguration {
        switch profile {
        case .standard: return standardConfiguration
        case .ephemeral: return ephemeralConfiguration
        case .persistent(let id):
            if let c = profileConfigurations[id] { return c }
            let c = standardConfiguration.copy() as! WKWebViewConfiguration
            c.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
            PrivacySwitches.preventCrossSiteTracking(in: c.websiteDataStore)
            if #available(macOS 14.0, *) { c.websiteDataStore.proxyConfigurations = proxies(isPrivate: false) }
            if #available(macOS 15.4, *) { c.webExtensionController = webExtensions?.controller }
            Self.setDeveloperExtras(developerToolsEnabled, on: c)
            AccessibleStyle.apply(pageAccessibility, to: c.preferences)
            profileConfigurations[id] = c
            install(on: c.userContentController)
            return c
        }
    }

    /// The proxy an extension set with chrome.proxy (ExtensionProxy), applied to every profile's
    /// website data store and remembered for stores made later. Private windows get it only when the
    /// extension that set it is allowed in private windows; Browsa's own internal pages
    /// (`staticConfiguration`) never do.
    private var pendingExtensionProxy: nw_proxy_config_t?
    private var extensionProxyInPrivate = false
    func applyExtensionProxy(_ config: nw_proxy_config_t?, includePrivate: Bool) {
        guard #available(macOS 14.0, *) else { return }
        pendingExtensionProxy = config
        extensionProxyInPrivate = includePrivate && config != nil
        applyProxies()
    }

    @available(macOS 14.0, *)
    private func applyProxies() {
        for store in [standardConfiguration.websiteDataStore] + profileConfigurations.values.map(\.websiteDataStore) {
            store.proxyConfigurations = proxies(isPrivate: false)
        }
        ephemeralConfiguration.websiteDataStore.proxyConfigurations = proxies(isPrivate: true)
    }

    /// An extension's proxy (a VPN) does the lookups itself, so it goes first.
    @available(macOS 14.0, *)
    private func proxies(isPrivate: Bool) -> [ProxyConfiguration] {
        if let config = pendingExtensionProxy, !isPrivate || extensionProxyInPrivate { return ExtensionProxy.configurations(for: config) }
        guard let lookupRelay else { return [] }
        // Port 9 answers nothing: without its relay a page fails, rather than being looked up in the open.
        var config = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: lookupRelay.port ?? 9))
        config.allowFailover = false
        config.applyCredential(username: LookupRelay.user, password: lookupRelay.password)
        return [config]
    }

    // MARK: Accessibility

    public var pageAccessibility = PageAccessibility() {
        didSet {
            guard pageAccessibility != oldValue else { return }
            let look = pageAccessibility, pages = livePages.values.compactMap { $0.page?.webView }
            // Reader's pages share `staticConfiguration`, so an open one follows too.
            for c in [standardConfiguration, ephemeralConfiguration, staticConfiguration] + profileConfigurations.values + pages.map(\.configuration) {
                AccessibleStyle.apply(look, to: c.preferences)
            }
            for view in pages {
                if look.reducesMotion != oldValue.reducesMotion { AccessibleStyle.moveImages(!look.reducesMotion, in: view) }
            }
            guard look.css != oldValue.css else { return }
            let old = accessibleSheet
            accessibleSheet = AccessibleStyle.sheet(look.css)
            for controller in allContentControllers + [staticConfiguration.userContentController] {
                AccessibleStyle.swap(old, for: accessibleSheet, on: controller)
            }
        }
    }
    private var accessibleSheet: NSObject?

    // MARK: Encrypted lookups (LookupRelay)

    private var lookupRelay: LookupRelay?
    func lookupFailure(for host: String) -> Int? { lookupRelay?.takeFailure(for: host) }
    public var lookupService: LookupService? {
        get { lookupRelay?.service }
        set {
            guard newValue != lookupRelay?.service, #available(macOS 14.0, *) else { return }
            let old = lookupRelay
            lookupRelay = newValue.map(LookupRelay.init)
            applyProxies()
            old?.stop()
            // What Browsa fetches itself: icons, suggestions, filter lists.
            NWParameters.PrivacyContext.default.requireEncryptedNameResolution(newValue != nil, fallbackResolver: newValue.map(LookupRelay.resolver))
        }
    }

    /// A popup WebKit asked for. It must be built from WebKit's own configuration.
    func makePopup(configuration: WKWebViewConfiguration, opener: WebKitPage) -> WebKitPage {
        let page = WebKitPage(configuration: configuration, engine: self, profile: opener.profile)
        register(page)
        return page
    }

    func register(_ page: WebKitPage) {
        livePages[ObjectIdentifier(page.webView)] = WeakPage(page: page)
        livePages = livePages.filter { $0.value.page != nil }
        // A popup can bring its own content controller; give it the current rules and scripts.
        install(on: page.webView.configuration.userContentController)
        if pageAccessibility.reducesMotion { AccessibleStyle.moveImages(false, in: page.webView) }
        if #available(macOS 15.4, *) { webExtensions?.pageOpened(page) }
    }

    func unregister(_ page: WebKitPage) {
        livePages[ObjectIdentifier(page.webView)] = nil
        if #available(macOS 15.4, *) { webExtensions?.pageClosed(page) }
    }

    func extensionPageChanged(_ page: WebKitPage) {
        if #available(macOS 15.4, *) { webExtensions?.pageChanged(page) }
    }

    // MARK: Extensions

    public var extensions: [EngineExtension] {
        if #available(macOS 15.4, *) { return webExtensions?.loaded ?? [] }
        return []
    }

    public var extensionHost: (any EngineExtensionHost)? {
        get {
            if #available(macOS 15.4, *) { return webExtensions?.host }
            return nil
        }
        set {
            if #available(macOS 15.4, *) { webExtensions?.host = newValue }
        }
    }

    public func loadInstalledExtensions() async -> [String] {
        await loadInstalledExtensions(folders: [], includeApps: true)
    }

    public func loadInstalledExtensions(folders: [ExtensionFolder], includeApps: Bool) async -> [String] {
        guard #available(macOS 15.4, *), let ext = webExtensions else { return ["needs macOS 15.4"] }
        let problems = await ext.loadInstalled(folders: folders, includeApps: includeApps)
        // Pages the loaded extensions list may now talk to them (ExtensionExternal).
        for controller in allContentControllers { install(on: controller) }
        return problems
    }

    public func unloadExtensions() {
        if #available(macOS 15.4, *) { webExtensions?.unloadAll() }
    }

    public func unloadExtension(id: String) {
        if #available(macOS 15.4, *) { webExtensions?.unload(id) }
    }

    public func forgetExtension(id: String) {
        if #available(macOS 15.4, *) { webExtensions?.forget(id) }
    }

    public func extensionUsesOldAddress(id: String) -> Bool {
        if #available(macOS 15.4, *) { return webExtensions?.usesLegacyAddress(id) ?? false }
        return false
    }

    public func moveExtensionToNewAddress(id: String) {
        if #available(macOS 15.4, *) { webExtensions?.moveToChromeAddress(id) }
    }

    public func extensionAllowedInPrivate(id: String) -> Bool { WebKitExtensionsPrivacy.isAllowed(id) }

    public func setExtension(id: String, allowedInPrivate: Bool) {
        WebKitExtensionsPrivacy.set(id, allowed: allowedInPrivate)
        if #available(macOS 15.4, *) { webExtensions?.applyPrivateAccess(id) }
    }

    public func extensionSiteAccess(id: String) -> ExtensionSiteAccess { ExtensionAccess.mode(id) }

    public func setExtension(id: String, siteAccess: ExtensionSiteAccess) {
        ExtensionAccess.set(id, siteAccess)
        if #available(macOS 15.4, *) { webExtensions?.applySiteAccess(id) }
    }

    public func extensionOptionalAccess(id: String) -> Set<String> { ExtensionGrants.of(id) }

    public func setExtension(id: String, optional items: Set<String>, allowed: Bool) {
        if #available(macOS 15.4, *) { webExtensions?.setOptional(id, items, allowed: allowed) }
    }

    public func performAction(extensionID: String, for page: (any EnginePage)?, anchor: NSView?) {
        if #available(macOS 15.4, *) { webExtensions?.performAction(extensionID: extensionID, for: page as? WebKitPage, anchor: anchor) }
    }

    public func extensionActionState(extensionID: String, for page: (any EnginePage)?) -> EngineActionState? {
        if #available(macOS 15.4, *) { return webExtensions?.actionState(extensionID: extensionID, for: page as? WebKitPage) }
        return nil
    }

    public func pageDidBecomeActive(_ page: any EnginePage) {
        guard #available(macOS 15.4, *), let page = page as? WebKitPage else { return }
        webExtensions?.pageActivated(page)
    }

    func page(for webView: WKWebView) -> WebKitPage? { livePages[ObjectIdentifier(webView)]?.page }

    // MARK: Blocking

    public func applyBlocking(_ configuration: BlockingConfiguration) async {
        blocking = configuration
        let groups = Set(configuration.ruleGroups.compactMap(FilterGroup.init(rawValue:)))
        // Asked for together: anything not asked for is thrown away as out of date.
        let ordinary: Set<FilterGroup> = configuration.isEnabled ? groups : []
        let inPrivate = configuration.protectsPrivatePages ? ordinary.union([.privacy]) : ordinary
        let lists = await ContentBlocker.shared.lists(byGroup: inPrivate, allowlist: configuration.allowlist)
        guard blocking == configuration else { return }   // a newer call won
        ruleLists = lists.filter { $0.group.map(ordinary.contains) ?? !ordinary.isEmpty }.map(\.list)
        privateRuleLists = lists.map(\.list)
        for controller in allContentControllers { install(on: controller) }
        markRulesReady()
    }

    public func updateBlockingRules(force: Bool) async throws -> Date? {
        let blocker = ContentBlocker.shared
        if force || blocker.needsUpdate {
            _ = try await blocker.update(groups: Set(FilterGroup.allCases))
            await applyBlocking(blocking)
        }
        return blocker.metadata.lastUpdated
    }

    /// Rule counts per group from the last download, for Settings.
    /// Settings › Privacy › Global Privacy Control, for each navigation (WebKitPage).
    var sendsGlobalPrivacyControl: Bool { blocking.globalPrivacyControl }
    var protectsPrivatePages: Bool { blocking.protectsPrivatePages }

    public var blockingRuleCount: Int {
        let meta = ContentBlocker.shared.metadata
        return blocking.ruleGroups.reduce(0) { $0 + (meta.ruleCounts[$1] ?? 0) }
    }

    private var allContentControllers: [WKUserContentController] {
        var seen = Set<ObjectIdentifier>()
        return ([standardConfiguration.userContentController, ephemeralConfiguration.userContentController]
            + profileConfigurations.values.map(\.userContentController)
            + livePages.values.compactMap { $0.page?.webView.configuration.userContentController })
            .filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    /// Puts Browsa's rule lists and scripts on a content controller. `rules: false` swaps only the scripts,
    /// for changes that don't touch blocking (a Boost, call audio, notification answers): re-adding every
    /// rule list makes every open page's process take them again.
    private func install(on controller: WKUserContentController, rules: Bool = true) {
        if rules {
            controller.removeAllContentRuleLists()
            (controller === ephemeralConfiguration.userContentController ? privateRuleLists : ruleLists).forEach(controller.add)
        }
        controller.removeAllUserScripts()
        controller.removeScriptMessageHandler(forName: CookieBannerHandler.messageName, contentWorld: CookieBannerHandler.world)
        let cookieScripts = blocking.declineCookieBanners ? CookieBannerHandler.scripts(skipping: blocking.allowlist) : []
        if !cookieScripts.isEmpty {
            cookieScripts.forEach(controller.addUserScript)
            let handler = CookieBannerHandler { [weak self] webView in
                guard let page = self?.page(for: webView) else { return }
                page.delegate?.pageDidDeclineCookieBanner(page)
            }
            controller.add(handler, contentWorld: CookieBannerHandler.world, name: CookieBannerHandler.messageName)
        }
        controller.addUserScript(PageActivity.script)
        controller.removeScriptMessageHandler(forName: PageActivity.messageName, contentWorld: PageActivity.world)
        controller.add(PageActivity.Handler { [weak self] webView, report in
            self?.page(for: webView)?.activityChanged(report)
        }, contentWorld: PageActivity.world, name: PageActivity.messageName)
        controller.addUserScript(PageScroll.script)
        controller.removeScriptMessageHandler(forName: PageScroll.messageName, contentWorld: PageScroll.world)
        controller.add(PageScroll.Handler(onScroll: { [weak self] webView, delta in
            guard let page = self?.page(for: webView) else { return }
            page.delegate?.page(page, didScroll: delta)
        }, onTop: { [weak self] webView in
            guard let page = self?.page(for: webView) else { return }
            page.delegate?.pageReachedTop(page)
        }), contentWorld: PageScroll.world, name: PageScroll.messageName)
        // Browsa's handlers for page-world scripts live in its own world, behind the relay (PageBridge).
        controller.addUserScript(PageBridge.relay)
        controller.removeScriptMessageHandler(forName: CallAudioHandler.name, contentWorld: .page)
        controller.removeScriptMessageHandler(forName: CallAudioHandler.name, contentWorld: PageBridge.world)
        if callAudioProcessing, let script = Self.callAudioScript {
            controller.addUserScript(script)
            controller.addScriptMessageHandler(CallAudioHandler(tuning: { [weak self] in self?.callAudio ?? CallAudioTuning() },
                                                               stats: { [weak self] in self?.onCallAudioStats?($0) }),
                                              contentWorld: PageBridge.world, name: CallAudioHandler.name)
        }
        if let fixes = SiteOptimisations.script { controller.addUserScript(fixes) }
        // YouTube's ads are announced in the player's own data, so the rules alone leave a blank wait.
        if blocking.isEnabled, blocking.ruleGroups.contains(FilterGroup.ads.rawValue) {
            YouTubeAds.scripts(skipping: blocking.allowlist).forEach(controller.addUserScript)
        }
        for style in Boost.all where enabledBoosts.contains(style.id) {
            let hosts = (try? JSONEncoder().encode(style.hosts)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            let source = """
            if (\(hosts).some(function (d) { var h = location.hostname; return h === d || h.endsWith('.' + d); })) {
            \(style.enableSource)
            }
            """
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
        }
        AccessibleStyle.swap(nil, for: accessibleSheet, on: controller)
        for boost in userBoosts { Self.boostScripts(boost).forEach(controller.addUserScript) }
        controller.addUserScript(WebNotifications.script(saved: notificationPermissions))
        // Added once per controller and never swapped: a page keeps talking to the handler it started with.
        if !notificationControllers.contains(controller) {
            notificationControllers.add(controller)
            controller.addScriptMessageHandler(WebNotifications.Handler(page: { [weak self] in self?.page(for: $0) },
                                                                        saved: { [weak self] in self?.notificationPermissions ?? [:] }),
                                              contentWorld: PageBridge.world, name: WebNotifications.messageName)
        }
        if #available(macOS 15.4, *), let listings = webExtensions?.externalListings, let external = ExtensionExternal.script(listings) {
            controller.addUserScript(external)
        }
        // Only where WebKit can't send the real header and property itself (macOS before 27).
        if blocking.globalPrivacyControl, !PrivacySwitches.nativeGlobalPrivacyControl {
            controller.addUserScript(WKUserScript(source: Self.globalPrivacyControlScript, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: .page))
        }
    }

    /// Two scripts per Boost someone made, both checking the host first: the style goes in as early as the
    /// page has an element to hold it, the script once the document has loaded.
    static func boostScripts(_ boost: PageBoost) -> [WKUserScript] {
        let world = WKContentWorld.world(name: PageBoost.world)
        let host = PageBoost.jsString(boost.host.lowercased())
        let guardHost = "const h = location.hostname.toLowerCase(), H = \(host); if (!(h === H || h.endsWith('.' + H))) return;"
        var scripts: [WKUserScript] = []
        if !boost.css.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let source = "(() => { \(guardHost)\n\(PageBoost.applyCSSFunction)\n__browsaBoostCSS(\(PageBoost.jsString(boost.css))); })();"
            scripts.append(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        if !boost.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let source = "(() => { \(guardHost)\n try {\n\(boost.script)\n} catch (e) { console.error('Browsa Boost:', e); } })();"
            scripts.append(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        }
        return scripts
    }

    /// Global Privacy Control: sites that honour it treat the visitor as opted out of the sale or
    /// sharing of their data. Defined on the page's own Navigator so the page's scripts see it.
    private static let globalPrivacyControlScript = """
    (() => {
      try {
        if ('globalPrivacyControl' in Navigator.prototype) return;
        Object.defineProperty(Navigator.prototype, 'globalPrivacyControl', {
          get() { return true }, configurable: true, enumerable: true
        });
      } catch (e) {}
    })();
    """

    /// Restored tabs wait for the rule lists, so they can't load unblocked at launch.
    private func afterRules(_ work: @escaping () -> Void) {
        if rulesReady { work(); return }
        waitingForRules.append(work)
        // A page without blocking beats a blank one if compiling takes long.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.markRulesReady()
        }
    }

    private func markRulesReady() {
        rulesReady = true
        let waiting = waitingForRules
        waitingForRules = []
        waiting.forEach { $0() }
    }

    // MARK: Data

    public func clearWebsiteData(for profile: BrowsingProfile) async {
        let store = configuration(for: profile).websiteDataStore
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        if profile == .standard { HTTPCookieStorage.shared.removeCookies(since: .distantPast) }
    }

    public func clearWebsiteData(for profile: BrowsingProfile, host: String) async {
        await configuration(for: profile).websiteDataStore
            .removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: dataRecords(for: profile, host: host))
    }

    public func websiteDataSite(for profile: BrowsingProfile, host: String) async -> String? {
        await dataRecords(for: profile, host: host).first?.displayName
    }

    /// WebKit keeps a site's data under its registrable domain: "example.com" for "app.example.com".
    private func dataRecords(for profile: BrowsingProfile, host: String) async -> [WKWebsiteDataRecord] {
        let host = host.lowercased()
        return await configuration(for: profile).websiteDataStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()).filter {
            let name = $0.displayName.lowercased()
            return host == name || host.hasSuffix("." + name)
        }
    }

    public func cookies(for profile: BrowsingProfile, url: URL) async -> [HTTPCookie] {
        guard let host = url.host()?.lowercased() else { return [] }
        let all = await configuration(for: profile).websiteDataStore.httpCookieStore.allCookies()
        let now = Date.now
        return all.filter { c in
            let domain = c.domain.lowercased()
            let bare = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            let hostMatches = host == bare || (domain.hasPrefix(".") && host.hasSuffix(domain)) || host.hasSuffix("." + bare)
            return hostMatches && url.path().hasPrefix(c.path) && (c.expiresDate.map { $0 > now } ?? true)
                && (!c.isSecure || url.scheme == "https")
        }
    }

    public func deleteProfile(_ id: UUID) async {
        profileConfigurations[id] = nil
        // WebKit refuses while a web view still uses the store; the caller closes the pages first.
        try? await WKWebsiteDataStore.remove(forIdentifier: id)
    }

    public func resetEphemeralProfile() {
        // Web views copy their configuration when made, so the next private page gets a fresh
        // store and keeps the same rules and scripts.
        ephemeralConfiguration.websiteDataStore = .nonPersistent()
        PrivacySwitches.preventCrossSiteTracking(in: ephemeralConfiguration.websiteDataStore)
        if #available(macOS 14.0, *) { ephemeralConfiguration.websiteDataStore.proxyConfigurations = proxies(isPrivate: true) }
    }
}

private struct WeakPage {
    weak var page: WebKitPage?
}

/// User agent tokens that match Safari on this Mac.
enum SafariUserAgent {
    /// "Version/<the installed Safari's version> Safari/605.1.15", as Safari itself sends: tabs and
    /// extension backgrounds alike. The macOS version alone under-claims on macOS 14 and 15 (Safari
    /// there is 17 and 18), and sites then serve older pages. From Search (Office Commun, MIT, Tab.swift).
    static let applicationName = "Version/\(safariVersion) Safari/605.1.15"

    static var safariVersion: String {
        for path in ["/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"] {
            if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String { return version }
        }
        // Safari can't be read: the Safari this macOS shipped with. From macOS 26 Safari shares its
        // number; before, it was 3 ahead (14 -> 17, 15 -> 18). Under-claiming gets older pages that
        // still run; over-claiming sends what the engine can't.
        let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return os >= 26 ? "\(os).0" : "\(os + 3).0"
    }
}
/// Hands the call audio script WebRTC's audio processing (WebAssembly, about a megabyte) when a page
/// first opens a processed mic, so pages that never use the mic don't carry it. Page world: sites can
/// ask for it too, which costs nothing but the bytes.
final class CallAudioHandler: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "browsaCallAudio"
    @MainActor private static var apmBase64: String?? = nil
    private let tuning: @MainActor () -> CallAudioTuning
    private let stats: @MainActor (CallAudioStats) -> Void

    init(tuning: @escaping @MainActor () -> CallAudioTuning, stats: @escaping @MainActor (CallAudioStats) -> Void) {
        self.tuning = tuning
        self.stats = stats
    }

    @MainActor
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let body = message.body as? [String: Any] ?? [:]
        switch body["type"] as? String {
        case "settings":
            return replyHandler(tuning().scriptValue, nil)
        case "event":
            CallAudioLog.write(message, what: body["what"] as? String ?? "?", detail: body["detail"] as? String ?? "")
            return replyHandler(nil, nil)
        case "stats":
            // Only the main frame's numbers, so an embedded frame can't fake them.
            guard message.frameInfo.isMainFrame else { return replyHandler(nil, nil) }
            func num(_ k: String) -> Double? { (body[k] as? NSNumber)?.doubleValue.nilIfNaN }
            CallAudioLog.stats(message, body)
            stats(CallAudioStats(micDb: num("levelDb") ?? -120, gainDb: num("gainDb"), echoRemovedDb: num("erle"),
                                 delayMs: num("delayMs"), echoLeakLikelihood: num("residual"),
                                 engine: body["engine"] as? String ?? "none", hasReference: (num("references") ?? 0) > 0))
            return replyHandler(nil, nil)
        case "apm":
            break
        default:
            return replyHandler(nil, "unknown request")
        }
        if Self.apmBase64 == nil {
            Self.apmBase64 = Bundle.module.url(forResource: "call-audio-apm", withExtension: "wasm")
                .flatMap { try? Data(contentsOf: $0) }?.base64EncodedString()
        }
        replyHandler(Self.apmBase64 ?? nil, nil)
    }
}
/// ~/Library/Logs/Browsa/call-audio.log: one line per call audio event (took over the mic, engine
/// loaded, call audio found, fell back) and a stats line every 10 s, so a call that went wrong can
/// be explained afterwards. Private windows aren't logged. Kept under 1 MB.
@MainActor
enum CallAudioLog {
    private static var lastStats = Date.distantPast
    private static let url = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Logs/Browsa/call-audio.log")
    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()

    static func write(_ message: WKScriptMessage, what: String, detail: String) {
        guard message.webView?.configuration.websiteDataStore.isPersistent ?? false else { return }
        let host = message.frameInfo.securityOrigin.host
        let frame = message.frameInfo.isMainFrame ? "" : " (frame)"
        append("\(stamp.string(from: Date())) \(host)\(frame) \(what) \(detail)\n")
    }

    static func stats(_ message: WKScriptMessage, _ body: [String: Any]) {
        guard Date().timeIntervalSince(lastStats) >= 10 else { return }
        lastStats = Date()
        func f(_ k: String) -> String {
            guard let n = (body[k] as? NSNumber)?.doubleValue, n.isFinite else { return "-" }
            return String(format: "%.2f", n)
        }
        write(message, what: "stats", detail: "mic=\(f("levelDb"))dB gain=\(f("gainDb"))dB erle=\(f("erle"))dB delay=\(f("delayMs"))ms "
              + "residual=\(f("residual")) engine=\(body["engine"] as? String ?? "-") references=\(f("references"))")
    }

    private static func append(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 1_000_000 {
            try? fm.removeItem(at: url.deletingPathExtension().appendingPathExtension("old.log"))
            try? fm.moveItem(at: url, to: url.deletingPathExtension().appendingPathExtension("old.log"))
        }
        guard let data = line.data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

private extension Double {
    var nilIfNaN: Double? { isNaN || isInfinite ? nil : self }
}
#endif

/// tools/audio-bench: `BROWSA_AUDIO_BENCH=1` lets its page at http://localhost use the mic and play sound
/// with nobody there to click. Never in the daily-driver build (com.orriginal.browsa).
public enum AudioBench {
    public static let isEnabled: Bool = ProcessInfo.processInfo.environment["BROWSA_AUDIO_BENCH"] == "1"
        && Bundle.main.bundleIdentifier != "com.orriginal.browsa"
    /// Seconds between scripted tab switches during a bench call (BROWSA_AUDIO_BENCH_TAB_SWITCH), or nil.
    public static var tabSwitchSeconds: Double? {
        guard isEnabled, let s = ProcessInfo.processInfo.environment["BROWSA_AUDIO_BENCH_TAB_SWITCH"], let v = Double(s), v >= 2 else { return nil }
        return v
    }
    /// A page to open at launch (the bench's URL).
    public static var launchURL: URL? {
        guard isEnabled, let s = ProcessInfo.processInfo.environment["BROWSA_AUDIO_BENCH_URL"], let url = URL(string: s),
              ["localhost", "127.0.0.1"].contains(url.host ?? "") else { return nil }
        return url
    }
}
