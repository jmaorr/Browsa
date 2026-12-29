import AppKit
import Observation
import BrowserCore
import BrowserEngine
import Suggest
import Extensibility
import SyncWiring
import os

private let windowLog = Logger(subsystem: "com.orriginal.browsa", category: "windows")

/// Everything the windows share: spaces, tabs, favourites, settings, live pages and downloads.
/// Each window is a `Browser` looking into it with its own space and tab.
///
/// Engine-neutral: pages come from `engine`, and nothing here knows it's WebKit.
@MainActor @Observable
final class Library {
    var spaces: [Space]
    /// Shared across spaces, like Arc's favourites row.
    var favorites: [Favorite]
    var archive: [BrowserTab] = []
    /// Tabs shown side by side (Split View). Mac only, so kept apart from the state the iPhone shares.
    let splits = SplitStore()
    var settings = BrowserSettings() {
        didSet {
            guard settings != oldValue else { return }
            if settings.searchEngine != oldValue.searchEngine || settings.remoteSuggestions != oldValue.remoteSuggestions {
                suggest = makeSuggestEngine()
            }
            if settings.blockContent != oldValue.blockContent || settings.filterGroups != oldValue.filterGroups
                || settings.declineCookieBanners != oldValue.declineCookieBanners
                || settings.blockingDisabledHosts != oldValue.blockingDisabledHosts {
                applyBlocking()
            }
            if settings.sitePermissions != oldValue.sitePermissions { shareNotificationPermissions() }
            scheduleSave()
        }
    }
    /// Sends the Global Privacy Control signal (`navigator.globalPrivacyControl`) to every site.
    var globalPrivacyControl: Bool { didSet { Preferences.globalPrivacyControl = globalPrivacyControl; applyBlocking() } }
    /// Private windows always block known trackers and clean links, whatever the other switches say.
    var protectsPrivateWindows: Bool { didSet { Preferences.protectsPrivateWindows = protectsPrivateWindows; applyBlocking() } }
    /// Ask before a page loads unencrypted. See UnencryptedSites.
    var asksBeforeHTTP: Bool { didSet { Preferences.asksBeforeHTTP = asksBeforeHTTP } }
    /// Settings › Accessibility.
    var pageAccessibility: PageAccessibility {
        didSet {
            Preferences.pageAccessibility = pageAccessibility
            (engine as? PageAccessibilityConfigurable)?.pageAccessibility = pageAccessibility
        }
    }
    var defaultZoom: Double {
        didSet {
            Preferences.defaultZoom = defaultZoom
            for controller in controllers.values { controller.applySavedZoom() }
        }
    }
    /// Sites you chose to open unencrypted, until Browsa quits (or the private space closes).
    @ObservationIgnored var unencryptedSites: Set<String> = []
    @ObservationIgnored var privateUnencryptedSites: Set<String> = []
    /// Who looks up sites' addresses over an encrypted connection. Nil: the Mac does, as set in System Settings.
    var lookupService: LookupService? {
        didSet {
            Preferences.lookupService = lookupService
            (engine as? LookupConfigurable)?.lookupService = lookupService
        }
    }
    /// Forget history, cookies and site data when Browsa quits.
    var clearDataOnQuit: Bool { didSet { Preferences.clearDataOnQuit = clearDataOnQuit } }
    /// Settings › Tabs › "Share tabs across windows". Off, each window keeps its own Today tabs.
    /// On, every window lists them all, and a tab picked in two windows shows its page in the one that
    /// picked it last (see `window(showing:)`).
    var windowsShareTabs: Bool {
        didSet {
            guard windowsShareTabs != oldValue else { return }
            Preferences.windowsShareTabs = windowsShareTabs
            pageClaims = [:]
            if !windowsShareTabs { for w in windows { w.tabsStoppedBeingShared() } }
        }
    }
    /// Tab placement, address placement, and sidebar density are independent preferences. The
    /// old four-layout enum remains as a command/presets compatibility API below.
    @ObservationIgnored private var applyingLayout = false
    var tabLayout: TabLayout { didSet { updateLayout() } }
    var tabDensity: TabDensity { didSet { updateLayout() } }
    var addressBarPlacement: AddressBarPlacement { didSet { updateLayout() } }

    var toolbarLayout: ToolbarLayout {
        get {
            if tabLayout == .top { return .tabBarOnly }
            if tabDensity == .compact { return .collapsed }
            return addressBarPlacement == .top ? .multiple : .single
        }
        set {
            updateLayout {
                switch newValue {
                case .single:
                    tabLayout = .sidebar
                    tabDensity = .comfortable
                    if addressBarPlacement != .floating, addressBarPlacement != .integrated { addressBarPlacement = .sidebar }
                case .multiple:
                    tabLayout = .sidebar
                    tabDensity = .comfortable
                    addressBarPlacement = .top
                case .collapsed:
                    tabLayout = .sidebar
                    tabDensity = .compact
                    addressBarPlacement = .top
                case .tabBarOnly:
                    tabLayout = .top
                    tabDensity = .comfortable
                    addressBarPlacement = .tabBar
                }
            }
        }
    }

    /// Resting the pointer on a tab shows a preview. Compact and top tabs default to on until the
    /// reader chooses an explicit override in Settings › Appearance.
    var tabHoverPreviews: Bool {
        didSet {
            guard !applyingLayout else { return }
            LayoutPreferences.setTabHoverPreviews(tabHoverPreviews, in: .standard)
        }
    }

    /// Apply a complete layout without validating intermediate density/address combinations.
    /// Divider snaps use this to restore the exact layout that preceded the compact rail.
    func applyLayoutPreferences(_ layout: LayoutPreferences) {
        updateLayout {
            tabLayout = layout.tabLayout
            tabDensity = layout.tabDensity
            addressBarPlacement = layout.addressBarPlacement
        }
    }

    private func updateLayout(_ changes: () -> Void = {}) {
        guard !applyingLayout else { return }
        applyingLayout = true
        defer { applyingLayout = false }
        changes()
        let valid = LayoutPreferences(tabLayout: tabLayout, tabDensity: tabDensity,
                                      addressBarPlacement: addressBarPlacement).validated()
        tabLayout = valid.tabLayout
        tabDensity = valid.tabDensity
        addressBarPlacement = valid.addressBarPlacement
        if LayoutPreferences.tabHoverPreviewsOverride(in: .standard) == nil {
            tabHoverPreviews = LayoutPreferences.tabHoverPreviews(in: .standard,
                                                                  tabLayout: valid.tabLayout,
                                                                  tabDensity: valid.tabDensity)
        }
        if LayoutPreferences.addressBarAutoHideOverride(in: .standard) == nil {
            addressBarAutoHide = LayoutPreferences.addressBarAutoHide(in: .standard,
                                                                      placement: valid.addressBarPlacement)
        }
        valid.store(in: .standard)
        ToolbarLayout.store(toolbarLayout, in: .standard)
        applyToolbarLayout()
    }
    /// Liquid Glass master switch and per-element configuration, shared by every window.
    var liquidGlassConfiguration: LiquidGlassConfiguration {
        didSet { Preferences.liquidGlassConfiguration = liquidGlassConfiguration }
    }
    /// The master switch. The selected element set is retained while this is off.
    var liquidGlass: Bool {
        get { liquidGlassConfiguration.isOn }
        set { setLiquidGlassMaster(newValue) }
    }
    func setLiquidGlassMaster(_ enabled: Bool) {
        liquidGlassConfiguration.setMaster(enabled)
    }
    func setLiquidGlass(_ element: LiquidGlassElement, enabled: Bool) {
        liquidGlassConfiguration.setElement(element, enabled: enabled)
    }
    /// Compatibility for older callers; rendering reads `addressBarPlacement` directly.
    var floatingAddressBar: Bool {
        get { addressBarPlacement == .floating }
        set {
            guard newValue != floatingAddressBar else { return }
            if newValue {
                addressBarPlacement = .floating
            } else {
                addressBarPlacement = tabLayout == .top ? .tabBar : (tabDensity == .compact ? .top : .sidebar)
            }
        }
    }
    /// Auto-hide defaults on for a floating bar until the reader chooses an explicit override.
    var addressBarAutoHide: Bool {
        didSet {
            guard !applyingLayout else { return }
            LayoutPreferences.setAddressBarAutoHide(addressBarAutoHide, in: .standard)
        }
    }
    /// Settings › Spaces › "Share pinned tabs across Spaces". On, every Space has the same pinned tabs
    /// and folders; each Space keeps its own copy of each pin, which uses that Space's profile (see `SharedPins`).
    var sharesPinnedTabs: Bool {
        didSet {
            guard sharesPinnedTabs != oldValue else { return }
            Preferences.sharesPinnedTabs = sharesPinnedTabs
            sharedPins = nil
            if sharesPinnedTabs { sharePinnedTabs() } else { forgetPinKeys() }
            scheduleSave()
        }
    }
    /// What every Space agreed on after the last `sharePinnedTabs()`, so the next one can tell which Space changed.
    var sharedPins: SharedPins.Shared?
    /// True while `sharePinnedTabs()` is changing Spaces, so the saves it sets off don't start it again.
    var isSharingPins = false
    /// While windows share tabs: the window (`Browser.id`) that last picked each tab, so it's the one with the page.
    private var pageClaims: [UUID: UUID] = [:]
    /// Inspect Element on every page.
    var developerTools: Bool {
        didSet { Preferences.developerTools = developerTools; engine.developerToolsEnabled = developerTools }
    }
    /// Safari web extensions installed on this Mac, run in every page.
    var useSafariExtensions: Bool {
        didSet { Preferences.useSafariExtensions = useSafariExtensions; reloadExtensions() }
    }
    /// Settings › Advanced. Live: pages in a call pick changes up within a second.
    var callAudio: CallAudioTuning {
        didSet { Preferences.callAudio = callAudio; (engine as? CallAudioConfigurable)?.callAudio = callAudio }
    }
    /// Boosts turned on (`Boost`), by id. Applies to open pages straight away.
    var boosts: Set<String> {
        didSet {
            guard boosts != oldValue else { return }
            Preferences.boosts = boosts
            applyBoostsSwitch()
            // Choosing one yourself answers its suggestion.
            boostHintsDone.formUnion(boosts.symmetricDifference(oldValue))
        }
    }
    /// Boosts whose suggestion has been answered (turned on, or closed).
    var boostHintsDone: Set<String> { didSet { Preferences.boostHintsDone = boostHintsDone } }
    /// The latest numbers from a page in a call, for the Audio settings readout.
    var callAudioStats: CallAudioStats?
    /// The extensions running now, for the toolbar.
    private(set) var extensions: [EngineExtension] = []
    /// Side panel pages extensions set at run time (chrome.sidePanel.setOptions), shown instead of the manifest's.
    var extensionPanelPages: [String: URL] = [:]
    /// Extension side panel pages on screen now, by extension (ExtensionPanelView), for runtime.getContexts.
    var shownExtensionPanels: [String: URL] = [:]
    /// Bumped when pins change or an extension updates its action, so the address pill redraws.
    var extensionPinsRevision = 0
    var extensionActionsRevision = 0
    /// Extensions added from the Chrome Web Store, Firefox Add-ons or a folder (Safari ones come from apps).
    let extensionCatalog: ExtensionCatalog
    @ObservationIgnored let extensionInstaller: ExtensionInstaller
    /// Notes pinned to pages, which agents read too.
    let margin: MarginStore
    /// Every tool that plugs into the window: the right panel, sidebar sections, command bar rows.
    let workbench = Workbench()
    /// Coding agents over MCP. Made after everything else, since it reaches back into the library.
    @ObservationIgnored private(set) var agents: AgentBridge!
    var downloads: [EngineDownload] = []
    /// Permission answers given in private tabs, by host. Kept in memory and dropped with the private space.
    @ObservationIgnored var privatePermissions: [String: [String: Bool]] = [:]
    /// "Visit Anyway" answers given in private tabs, like `settings.certificateExceptions`. Dropped with the private space.
    @ObservationIgnored var privateCertificateExceptions: [String: String] = [:]
    var filterStatus = FilterStatus()
    /// Tabs closed this session, newest last, with where each sat, for Shift-Cmd-T (`RecentlyClosed`,
    /// shared with iOS). Never private tabs.
    private(set) var closedTabs = RecentlyClosed()
    /// Windows closed since launch, the last one last; their tabs are in the archive.
    private(set) var closedWindows: [ClosedWindow] = []
    /// Whether the last thing closed was a window, so Reopen Closed Tab brings that back.
    private(set) var lastClosedIsWindow = false
    var recentlyClosed: [BrowserTab] { closedTabs.tabs }
    /// Where tabs opened from links go, and the run of links being opened (`TabPlacement`, shared
    /// with iOS). A run is forgotten once you move to another tab, as in Chrome and Firefox.
    @ObservationIgnored private var placement = TabPlacement()
    /// Sign-in and other sized popups, each in a small window of its own.
    @ObservationIgnored private var popupWindows: [PopupWindow] = []
    /// Little windows that are open (`LittleWindow`). They belong to no Space and aren't saved.
    @ObservationIgnored var littleWindows: [LittleWindow] = []
    /// The open windows, most recently active first.
    private(set) var windows: [Browser] = []
    /// Live folders checking their source right now, by folder id.
    var liveRefreshing: Set<UUID> = []
    /// When each live folder last checked, for checks that changed nothing: kept in memory so a quiet check
    /// doesn't save the library and redraw the sidebar every two minutes.
    @ObservationIgnored var liveChecked: [UUID: Date] = [:]
    /// Pinned tabs a live folder filled in that haven't been opened yet: they show a dot.
    var liveUnread: Set<UUID> = []
    @ObservationIgnored var liveTask: Task<Void, Never>?
    /// The periodic check that unloads idle tabs' pages (`startTabUnloader`).
    @ObservationIgnored private var unloadLoop: Task<Void, Never>?
    /// When each tab was last on screen or used by an agent. `lastActive` is only set when a tab is picked, so
    /// without this a page read for two hours would count as two hours idle the moment you left it.
    @ObservationIgnored private var lastInUse: [UUID: Date] = [:]
    /// The last github.com page each tab showed, to notice a pull request just opened from its compare page.
    @ObservationIgnored var lastGitHubPage: [UUID: String] = [:]
    @ObservationIgnored var lastGitLabPage: [UUID: String] = [:]
    @ObservationIgnored var gitHubAutoChecking = false
    @ObservationIgnored var gitHubAutoLastCheck: [UUID: Date] = [:]
    @ObservationIgnored var liveFocusObserver: (any NSObjectProtocol)?
    /// The feed each tab's page lists in its head, found when it loads (no requests). It's what
    /// makes "Follow in Sidebar" appear, only where there's something to follow.
    var pageFeeds: [UUID: PageFeed] = [:]
    /// The Library's Live Folders switch. Off, nothing checks and nothing is offered.
    var liveFoldersOn = UserDefaults.standard.bool(forKey: Library.liveFoldersKey) {
        didSet { UserDefaults.standard.set(liveFoldersOn, forKey: Library.liveFoldersKey) }
    }
    /// What the Pull Requests folders show. Saved; all three to start, as in Arc.
    /// Per space: the organisations its pull requests come from, and the ones turned off there.
    var gitHubOwners: [UUID: GitHubOwners] = Library.savedGitHubOwners() {
        didSet {
            guard gitHubOwners != oldValue, let data = try? JSONEncoder().encode(gitHubOwners) else { return }
            UserDefaults.standard.set(data, forKey: Library.gitHubOwnersKey)
        }
    }
    var gitHubFilters: Set<GitHubPulls.Filter> = Library.savedGitHubFilters() {
        didSet { UserDefaults.standard.set(gitHubFilters.map(\.rawValue), forKey: Library.gitHubFiltersKey) }
    }
    /// What the Merge Requests folders show. Saved; all three to start.
    var gitLabFilters: Set<GitLabMergeRequests.Filter> = Library.savedGitLabFilters() {
        didSet { UserDefaults.standard.set(gitLabFilters.map(\.rawValue), forKey: Library.gitLabFiltersKey) }
    }
    /// Open windows, oldest first. The oldest one lists Today tabs that no open window owns.
    private(set) var windowsByAge: [Browser] = []
    /// Set once quitting is under way, so the windows going away keep their tabs for next time.
    @ObservationIgnored var isTerminating = false

    let engine: any BrowserEngine
    /// Which engine a tab's page uses for a URL: `engine` (WebKit) unless something else is set up.
    /// The full Browsa build sets this for call tabs (Meet, Zoom, Teams run on Chromium).
    @ObservationIgnored var engineChooser: ((BrowserTab, URL?) -> any BrowserEngine)?
    /// Asked before a tab closes; false keeps it open (a call tab asks "Leave the call?").
    @ObservationIgnored var closeGuard: ((BrowserTab) -> Bool)?
    /// Bumped when a tab's page moves to another engine, so views show the new page.
    private(set) var pageSwaps = 0
    /// The call floating in its own window while you're on other tabs (`CallPiP`), and the calls you closed
    /// that window for (the capsule leads back to them instead).
    var pipTabID: UUID?
    var pipClosedFor: Set<UUID> = []
    /// Videos in picture in picture: popping out when you leave a tab, and back when you return (`VideoPiP`).
    var videoPiP: VideoPiP {
        if let made = madeVideoPiP { return made }
        let made = VideoPiP(library: self)
        madeVideoPiP = made
        return made
    }
    @ObservationIgnored private var madeVideoPiP: VideoPiP?
    /// The tab `close` or `offload` is taking off screen, so leaving it doesn't pop its video out.
    @ObservationIgnored private(set) var closingTabID: UUID?
    let history: HistoryStore
    @ObservationIgnored private(set) var suggest: SuggestEngine!
    /// Live pages, by tab. The least recently used are unloaded past `capacity`.
    @ObservationIgnored private(set) var controllers: [UUID: TabController] = [:]
    /// The profile each live page was made in. A tab that moves to a space with another profile
    /// gets a new page there.
    @ObservationIgnored private var controllerProfiles: [UUID: BrowsingProfile] = [:]
    @ObservationIgnored private var lru: [UUID] = []
    @ObservationIgnored private let capacity = 24
    @ObservationIgnored private let snapshotURL: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var blockingTask: Task<Void, Never>?
    /// Kept so state written by the iPhone format round-trips; the Mac doesn't show Saved yet.
    @ObservationIgnored private var savedSites: [SavedSite] = []
    /// Saved Sites, for Browsa Sync only (the Mac doesn't show them yet, but they sync).
    var syncSavedSites: [SavedSite] {
        get { savedSites }
        set { savedSites = newValue }
    }
    /// The space the first window opens on.
    @ObservationIgnored private(set) var launchSpaceID: UUID

    // MARK: Browsa Sync hooks. All inert while Sync is off (nil, empty or false). See Library+Sync.swift.

    /// True when `state.json` was there but couldn't be read, so this run started from the fresh fallback state.
    /// Browsa Sync then refuses to treat it as the real state. Nothing else changes.
    @ObservationIgnored private(set) var stateLoadFailed = false
    /// The sync coordinator while sync runs; nil otherwise.
    @ObservationIgnored weak var syncCoordinator: SyncCoordinator?
    /// Tabs whose address came from another device while their page was alive: the page loads it the next time
    /// the tab is shown, and its old page's state isn't saved over the cleared one.
    @ObservationIgnored var pendingRemoteLoads: [UUID: SnapshotMerge.Page] = [:]
    /// Tabs in a call that another device closed: kept open here, on this Mac only, so the call goes on.
    @ObservationIgnored var tabsKeptForCalls: Set<UUID> = []
    /// Remote loads started in live pages, until they commit: the old page's back and forward list isn't saved.
    @ObservationIgnored var remoteLoads = RemoteLoadsInFlight()
    /// False for a library that keeps nothing (the debug tours): Sync is never set up for one.
    var savesState: Bool { snapshotURL != nil }
    /// Where Browsa keeps this library's files. Nil when nothing is saved.
    var supportDirectory: URL? { snapshotURL?.deletingLastPathComponent() }

    /// - archivesAtLaunch: false when this Mac is signed in to Sync: archiving then waits until sync has caught up
    ///   (`SyncCoordinator.whenCaughtUp`), so it works from the account's last-active times.
    init(engine: any BrowserEngine,
         history: HistoryStore = HistoryStore(fileURL: HistoryStore.defaultFileURL()),
         snapshotURL: URL? = Library.defaultSnapshotURL(),
         archivesAtLaunch: Bool = true) {
        self.engine = engine
        self.history = history
        self.snapshotURL = snapshotURL
        globalPrivacyControl = Preferences.globalPrivacyControl
        protectsPrivateWindows = Preferences.protectsPrivateWindows
        asksBeforeHTTP = Preferences.asksBeforeHTTP
        pageAccessibility = Preferences.pageAccessibility
        defaultZoom = Preferences.defaultZoom
        (engine as? PageAccessibilityConfigurable)?.pageAccessibility = Preferences.pageAccessibility
        lookupService = Preferences.lookupService
        // Before any page is made, or the first ones would be looked up the old way.
        (engine as? LookupConfigurable)?.lookupService = Preferences.lookupService
        clearDataOnQuit = Preferences.clearDataOnQuit
        windowsShareTabs = Preferences.windowsShareTabs
        let layout = LayoutPreferences.stored(.standard)
        tabLayout = layout.tabLayout
        tabDensity = layout.tabDensity
        addressBarPlacement = layout.addressBarPlacement
        tabHoverPreviews = LayoutPreferences.tabHoverPreviews(in: .standard,
                                                              tabLayout: layout.tabLayout,
                                                              tabDensity: layout.tabDensity)
        addressBarAutoHide = LayoutPreferences.addressBarAutoHide(in: .standard,
                                                                  placement: layout.addressBarPlacement)
        liquidGlassConfiguration = Preferences.liquidGlassConfiguration
        sharesPinnedTabs = Preferences.sharesPinnedTabs
        developerTools = Preferences.developerTools
        unloadAfterMinutes = Preferences.unloadAfterMinutes
        useSafariExtensions = Preferences.useSafariExtensions
        callAudio = Preferences.callAudio
        boosts = Preferences.boosts
        boostHintsDone = Preferences.boostHintsDone
        let support = snapshotURL?.deletingLastPathComponent()
        extensionCatalog = ExtensionCatalog(fileURL: support?.appending(path: "extensions.json"))
        extensionInstaller = ExtensionInstaller(
            root: (support ?? FileManager.default.temporaryDirectory).appending(path: "Extensions"),
            fetch: Library.fetch, unzip: Library.unzip)
        margin = MarginStore(fileURL: support?.appending(path: "margin.json"))
        if let snapshotURL, let data = try? Data(contentsOf: snapshotURL),
           let snap = try? JSONDecoder().decode(BrowserSnapshot.self, from: data), !snap.spaces.isEmpty {
            spaces = snap.spaces.map(Space.init)
            launchSpaceID = snap.selectedSpaceID ?? snap.spaces[0].id
            favorites = snap.favorites
            archive = snap.archive.map(BrowserTab.init)
            savedSites = snap.saved ?? []
            if let s = snap.settings { settings = s }
        } else {
            let personal = Space(name: String(localized: "Personal"), symbol: "house.fill", colorIndex: 0)
            spaces = [personal, Space(name: String(localized: "Work"), symbol: "briefcase.fill", colorIndex: 1)]
            launchSpaceID = personal.id
            favorites = Self.starterFavorites
            // A file that's there but didn't load is not a new install: keep a copy of it before the next save
            // writes over it, and note it (Sync reads the note; see StateFileRecovery).
            stateLoadFailed = snapshotURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if stateLoadFailed, let snapshotURL { StateFileRecovery.recordFailedLoad(of: snapshotURL) }
        }
        // A saved state with no ordinary Space would crash every window; start a fresh one instead.
        if let made = SpaceRules.ensureRegularSpace(in: &spaces) { launchSpaceID = made.id }
        suggest = makeSuggestEngine()
        engine.developerToolsEnabled = developerTools
        if let calls = engine as? CallAudioConfigurable {
            calls.callAudio = callAudio
            calls.onCallAudioStats = { [weak self] in self?.callAudioStats = $0 }
        }
        BoostStore.shared.attach(engine: engine as? BoostsConfigurable)
        applyBoostsSwitch()
        applyBlocking()
        shareNotificationPermissions()
        if archivesAtLaunch { archiveStaleTabs() }
        engine.extensionHost = self
        reloadExtensions()
        agents = AgentBridge(library: self)
        BuiltInTools.register(in: workbench)
        PerformanceMonitor.shared.start(library: self)
        SpaceRouter.register(in: workbench, library: self)
        // Agents turned on in Settings, before their switch was only in the Library: the panel comes with them.
        if agents.isEnabled, !workbench.isEnabled("agents") { workbench.setEnabled("agents", true) }
        startTabUnloader()
        NotesUI.installPageMenu(library: self)
        startLiveFolders()
        ChatTasks.shared.start(library: self)
        SystemScreenshots.shared.start(library: self)
        sharePinnedTabs()
        #if !SPIKE
        // SpikeBrowsa sets mock servers instead. Radar only looks at this Mac's ports while it's on
        // (it's in the Agent Pack, off for new installs).
        if workbench.isEnabled("radar") { startRadar() }
        #endif
        workbench.onEnabledChange = { [weak self] id, on in
            if id == "boosts" { self?.applyBoostsSwitch() }
            #if !SPIKE
            guard id == "radar" else { return }
            if on { self?.startRadar() } else { RadarStore.shared.stopLive() }
            #endif
        }
    }

    /// The Library's Boosts switch: off, no Boost applies (ready-made or your own), and they all
    /// come back as they were when it's on again.
    func applyBoostsSwitch() {
        let on = workbench.isEnabled("boosts")
        (engine as? BoostsConfigurable)?.enabledBoosts = on ? boosts : []
        BoostStore.shared.paused = !on
    }

    #if !SPIKE
    private func startRadar() {
        RadarStore.shared.startLive(library: self, ownPorts: [Int(AgentBridge.port)])
    }
    #endif

    /// Starts every extension again, or only the ones named: the others keep running, unlocked vaults and all.
    func reloadExtensions(only ids: Set<String>? = nil) {
        if let ids { ids.forEach(engine.unloadExtension(id:)) } else { engine.unloadExtensions() }
        extensions = engine.extensions
        BuiltInTools.sync(extensions: extensions, in: workbench)
        guard engine.info.capabilities.contains(.webExtensions) else { return }
        let folders = extensionFolders()
        guard useSafariExtensions || !folders.isEmpty else { return }
        Task {
            // Extensions expect a browser window to exist when they start (chrome.windows.getCurrent).
            while windows.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            // What couldn't load is in the engine's log.
            _ = await engine.loadInstalledExtensions(folders: folders, includeApps: useSafariExtensions)
            extensions = engine.extensions
            BuiltInTools.sync(extensions: extensions, in: workbench)
        }
    }

    private static let starterFavorites: [Favorite] = [
        ("https://www.youtube.com", "YouTube"), ("https://github.com", "GitHub"),
        ("https://en.wikipedia.org", "Wikipedia"), ("https://www.apple.com", "Apple"),
    ].enumerated().map { i, f in Favorite(url: URL(string: f.0)!, title: f.1, order: i) }

    static func defaultSnapshotURL() -> URL {
        AppFolders.support.appending(path: "Browser/state.json")
    }

    // MARK: Windows

    func register(_ window: Browser) {
        windows.removeAll { $0 === window }
        windows.insert(window, at: 0)
        if !windowsByAge.contains(where: { $0 === window }) { windowsByAge.append(window) }
    }

    func unregister(_ window: Browser) {
        // AppKit's close and SwiftUI's onDisappear both land here; the first one counts.
        guard windowsByAge.contains(where: { $0 === window }) else { return }
        noteInUse(window.shownTabIDs)
        windows.removeAll { $0 === window }
        windowsByAge.removeAll { $0 === window }
        if let observer = window.closeObserver { NotificationCenter.default.removeObserver(observer) }
        window.closeObserver = nil
        // Closing one of several windows archives its Today tabs, like Arc. The last window's tabs,
        // and every window's when quitting, stay put for the next window to pick up.
        // Not when windows share tabs: the tabs are still in the windows left open.
        if !windows.isEmpty, !isTerminating, !windowsShareTabs {
            closedWindows.append(contentsOf: closedWindow(window).map { [$0] } ?? [])
            closedWindows = closedWindows.suffix(10)
            lastClosedIsWindow = !closedWindows.isEmpty
            let count = archiveTabs(of: window)
            windowLog.debug("Closed a window: \(count) tabs to the archive")
        }
        scheduleSave()
    }

    /// The window that lists a Today tab: the one it belongs to, or the oldest window when that
    /// one isn't open (or the tab predates per-window tabs). Pinned and favourite tabs show in every window.
    func owner(of tab: BrowserTab) -> Browser? {
        if let key = tab.windowKey, let w = windowsByAge.first(where: { $0.windowKey == key }) { return w }
        return windowsByAge.first
    }

    /// Whether a tab belongs to another window that's open right now.
    func isOwnedElsewhere(_ tab: BrowserTab, than window: Browser) -> Bool {
        guard !windowsShareTabs, !tab.isPinned, tab.favoriteID == nil, let key = tab.windowKey, key != window.windowKey else { return false }
        return windowsByAge.contains { $0.windowKey == key }
    }

    private func closedWindow(_ window: Browser) -> ClosedWindow? {
        let tabs = spaces.filter { !$0.isPrivate }.flatMap { $0.today.filter { $0.favoriteID == nil && $0.windowKey == window.windowKey && $0.url != nil } }
        guard !tabs.isEmpty, let space = tabs.first(where: { $0.id == window.currentTab?.id }).flatMap(space(containing:)) ?? space(containing: tabs[0]) else { return nil }
        let homes = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, self.space(containing: $0)?.id ?? space.id) })
        let ids = Set(tabs.map(\.id))
        return ClosedWindow(tabIDs: tabs.map(\.id), homes: homes,
                            folders: Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0.todayFolders) }),
                            folderOf: Dictionary(uniqueKeysWithValues: tabs.compactMap { t in t.todayFolderID.map { (t.id, $0) } }),
                            splits: splits.groups.filter { $0.tabIDs.allSatisfy(ids.contains) },
                            spaceID: space.id, selected: window.currentTab?.id)
    }

    /// Opens the last closed window again, with the tabs that are still in the archive.
    func reopenClosedWindow() {
        guard let closed = closedWindows.popLast() else { return }
        lastClosedIsWindow = false
        openWindow(.reopened(closed))
    }

    /// Moves Today tabs to the archive.
    func archive(_ tabs: [BrowserTab]) {
        for tab in tabs where !tab.isPinned && !tab.isPrivate {
            guard let space = space(containing: tab) else { continue }
            for w in windows where w.currentTab?.id == tab.id { w.moveOff(tab, in: space) }
            space.today.removeAll { $0.id == tab.id }
            unload(tab.id)
            tab.todayFolderID = nil
            archive.insert(tab, at: 0)
        }
        archive = Array(archive.prefix(500))
        spaces.forEach { $0.removeEmptyTodayFolders() }
        syncCoordinator?.userRemovesManyAtOnce()
        scheduleSave()
    }

    /// A site keeps quiet until it's switched back on. Kept with the site's other answers.
    static let soundKey = "sound"
    func isMuted(_ tab: BrowserTab) -> Bool {
        tab.url?.host().map { sitePermissions(for: $0, isPrivate: tab.isPrivate)[Self.soundKey] == false } ?? false
    }
    func setMuted(_ muted: Bool, siteOf tab: BrowserTab) {
        guard let host = tab.url?.host() else { return }
        setSitePermission(Self.soundKey, muted ? false : nil, for: host, isPrivate: tab.isPrivate)
        for c in controllers.values where c.tab.url?.host() == host && c.tab.isPrivate == tab.isPrivate { c.page.isMuted = muted }
    }

    /// A closed window's Today tabs go to the archive (private ones just close).
    @discardableResult
    private func archiveTabs(of window: Browser) -> Int {
        var count = 0
        for space in spaces {
            let leaving = space.today.filter { $0.favoriteID == nil && $0.windowKey == window.windowKey }
            guard !leaving.isEmpty else { continue }
            for tab in leaving where tab.isPrivate { close(tab) }
            let kept = leaving.filter { !$0.isPrivate }
            space.today.removeAll { t in kept.contains { $0.id == t.id } }
            if let id = space.selectedTabID, kept.contains(where: { $0.id == id }) { space.selectedTabID = nil }
            // Folders only this window's tabs were in go with it. Others that were empty already stay.
            let left = Set(space.today.compactMap(\.todayFolderID)), theirs = Set(kept.compactMap(\.todayFolderID)).subtracting(left)
            if !theirs.isEmpty { space.todayFolders.removeAll { theirs.contains($0.id) } }
            for tab in kept {
                unload(tab.id)
                tab.windowKey = nil
                tab.todayFolderID = nil
            }
            archive.insert(contentsOf: kept.filter { $0.url != nil }, at: 0)
            count += kept.count
        }
        archive = Array(archive.prefix(500))
        return count
    }

    /// The window someone's using, for things that arrive from outside (links, downloads).
    var activeWindow: Browser? {
        windows.first { $0.nsWindow?.isKeyWindow == true } ?? windows.first
    }

    func markActive(_ window: Browser) {
        guard windows.first !== window else { return }
        register(window)
    }

    /// The window showing a tab's page right now, if any. A page is on screen in one window at most.
    ///
    /// While windows share tabs, two of them can have the same tab picked. The page is in the one that picked it
    /// last; the others show a note with a button to bring it over (`ShownElsewherePage`). When that window
    /// moves on, the page goes back to the longest-open window still on the tab.
    func window(showing tab: BrowserTab) -> Browser? {
        guard windowsShareTabs else { return windows.first { $0.shownTabIDs.contains(tab.id) } }
        let showing = windowsByAge.filter { $0.shownTabIDs.contains(tab.id) }
        if showing.count > 1, let claim = pageClaims[tab.id], let window = showing.first(where: { $0.id == claim }) {
            return window
        }
        return showing.first
    }

    /// While windows share tabs: `window` picked these tabs, so their pages show there from now on.
    func claimPages(of tabs: [BrowserTab], for window: Browser) {
        guard windowsShareTabs else { return }
        for tab in tabs where pageClaims[tab.id] != window.id { pageClaims[tab.id] = window.id }
    }

    /// Opens a window through SwiftUI. Set by the first window that appears.
    @ObservationIgnored var openWindowAction: (() -> Void)?
    /// Opens (or brings forward) the Settings window. Set by the first browser window.
    @ObservationIgnored var openSettingsAction: (() -> Void)?

    /// Opens Settings, on a given pane ("spaces", "privacy"…) if asked.
    func openSettings(pane: String? = nil) {
        if let pane { UserDefaults.standard.set(pane, forKey: "settingsTab") }
        openSettingsAction?()
        NSApp.activate()
    }
    @ObservationIgnored private var windowRequests: [WindowRequest] = []

    /// Opens a new window, showing `request` (or a new-tab command bar).
    func openWindow(_ request: WindowRequest? = nil) {
        if let request { windowRequests.append(request) }
        openWindowAction?()
    }

    /// What the window being made should show first.
    func takeWindowRequest() -> WindowRequest? {
        windowRequests.isEmpty ? nil : windowRequests.removeFirst()
    }

    /// A link from another app, in the window in use, or a new one when none is open.
    func openExternal(_ url: URL) {
        if let window = activeWindow {
            window.openExternal(url)
            NSApp.activate()
            window.nsWindow?.makeKeyAndOrderFront(nil)
        } else {
            openWindow(.externalLink(url))
        }
    }

    func window(for nsWindow: NSWindow?) -> Browser? {
        guard let nsWindow else { return nil }
        return windows.first { $0.nsWindow === nsWindow }
    }

    // MARK: Lookup

    var regularSpaces: [Space] { spaces.filter { !$0.isPrivate } }
    var privateSpace: Space? { spaces.first { $0.isPrivate } }
    var allTabs: [BrowserTab] { spaces.flatMap(\.allTabs) }

    func space(containing tab: BrowserTab) -> Space? {
        spaces.first { $0.allTabs.contains { $0.id == tab.id } }
    }

    func tab(id: UUID) -> BrowserTab? { allTabs.first { $0.id == id } }

    // MARK: Pages

    /// The live page for a tab, made (and restored) on first use.
    func controller(for tab: BrowserTab) -> TabController {
        _ = pageSwaps
        touch(tab.id)
        let profile = self.profile(for: tab)
        if let c = controllers[tab.id] {
            if controllerProfiles[tab.id] ?? profile == profile {
                // An address from another device arrived while it was out of sight: follow it now it's shown.
                if !pendingRemoteLoads.isEmpty, pendingRemoteLoads[tab.id] != nil {
                    Task { [weak self] in self?.loadPendingRemotePage(tab.id) }
                }
                return c
            }
            // Its space uses another profile now: keep the back/forward list, reload with that profile's logins.
            unload(tab.id)
            touch(tab.id)
        }
        // A page made now loads the tab's address itself, once the tab has taken one waiting from another device.
        if !pendingRemoteLoads.isEmpty, let page = pendingRemoteLoads.removeValue(forKey: tab.id) {
            tab.takePage(page)
            syncCoordinator?.remoteLoadStarted(tabID: tab.id)
        }
        let native = Welcome.isWelcome(tab.url) || BuiltInPage.isOne(tab.url)
        let pageEngine = native ? engine : engine(for: tab, url: tab.url)
        let c = TabController(tab: tab, library: self, engineID: pageEngine.info.id) { delegate in
            pageEngine.makePage(options: PageOptions(profile: profile,
                                                 // The welcome tab is native; its page starts blank.
                                                 url: Welcome.isWelcome(tab.url) || BuiltInPage.isOne(tab.url) ? nil : tab.url,
                                                 sessionState: tab.interactionState),
                            delegate: delegate)
        }
        controllers[tab.id] = c
        controllerProfiles[tab.id] = profile
        evictIfNeeded(keeping: tab.id)
        return c
    }

    func existingController(for tab: BrowserTab) -> TabController? { controllers[tab.id] }

    /// Whether the tab menu can let this page go. Every window's shown tabs count as on screen:
    /// even a window waiting for a shared page must not unexpectedly reload it. Pinned and favourite
    /// tabs can move off first; an ordinary visible tab would only load straight back.
    func offloadStatus(for tab: BrowserTab) -> TabOffloadStatus {
        let controller = controllers[tab.id]
        return TabOffloadRules.status(
            isLoaded: controller != nil,
            isOnScreen: windows.contains { $0.shownTabIDs.contains(tab.id) },
            isPictureInPicture: (controller?.page.state.media.isPictureInPicture ?? false) || tab.media.isPictureInPicture,
            usesDefaultEngine: controller.map { $0.engineID == engine.info.id } ?? false,
            isBusy: controller?.page.state.isBusy ?? false,
            allowsOnScreen: tab.isPinned || tab.favoriteID != nil)
    }

    /// Releases a page but keeps its tab and saved interaction state. Pinned and favourite tabs move
    /// off any showing window first. This is not a close: no recently-closed entry or sync deletion.
    @discardableResult
    func offload(_ tab: BrowserTab) -> Bool {
        guard offloadStatus(for: tab) == .ready else { return false }
        let space = space(containing: tab)
        let movesOff = tab.isPinned || tab.favoriteID != nil
        guard !movesOff || space != nil else { return false }
        for window in windows { window.cancelPrompts(for: tab.id) }
        if movesOff, let space {
            closingTabID = tab.id
            // A front split pane picks its successor before the offloaded tab leaves the split.
            for window in windows where window.currentTab?.id == tab.id { window.moveOff(tab, in: space) }
            closingTabID = nil
            splits.remove(tab.id)
        }
        unload(tab.id)
        scheduleSave()
        return true
    }

    func engine(for tab: BrowserTab, url: URL?) -> any BrowserEngine { engineChooser?(tab, url) ?? engine }

    /// Whether going to `url` means the tab's page has to move to another engine.
    func needsEngineSwap(_ controller: TabController, to url: URL) -> Bool {
        engine(for: controller.tab, url: url).info.id != controller.engineID
    }

    /// Moves a tab's page to the engine `url` belongs on, and loads `url` there. The old page goes.
    func swapEngine(of tab: BrowserTab, to url: URL, source: Frecency.VisitSource = .link) {
        let target = engine(for: tab, url: url)
        if let old = controllers[tab.id] {
            old.page.close()
            controllers[tab.id] = nil
            tab.call = nil
            tab.media = TabMedia()
        }
        tab.interactionState = nil
        let profile = self.profile(for: tab)
        let c = TabController(tab: tab, library: self, engineID: target.info.id) { delegate in
            target.makePage(options: PageOptions(profile: profile), delegate: delegate)
        }
        controllers[tab.id] = c
        controllerProfiles[tab.id] = profile
        touch(tab.id)
        c.load(url, source: source)
        pageSwaps += 1
    }

    private func adopt(_ controller: TabController) {
        controllers[controller.tab.id] = controller
        controllerProfiles[controller.tab.id] = profile(for: controller.tab)
        touch(controller.tab.id)
        evictIfNeeded(keeping: controller.tab.id)
    }

    private func touch(_ id: UUID) {
        lru.removeAll { $0 == id }
        lru.append(id)
    }

    /// Unloads the least recently used pages past `capacity`. Never one on screen, and never one
    /// that's busy: a call, music or a half-written message would be lost, so those stay loaded
    /// even if that means more than `capacity` live pages for a while.
    private func evictIfNeeded(keeping id: UUID) {
        let onScreen = Set(windows.flatMap { $0.shownTabIDs })
        // Never unloaded: pages on another engine (call tabs, on Chromium), which would end a call,
        // and busy pages (a call, playing audio, a half-written message).
        let evictable = { (t: UUID) in
            t != id && !onScreen.contains(t)
                && self.controllers[t]?.page.state.isBusy != true
                && self.controllers[t]?.engineID ?? self.engine.info.id == self.engine.info.id
        }
        while lru.count > capacity, let victim = lru.first(where: evictable) {
            unload(victim)
        }
    }

    /// Saves a page's back/forward list onto its tab and lets the page go.
    func unload(_ id: UUID) {
        if let c = controllers[id] {
            c.freeze()
            remoteLoads.ended(id)
            c.page.close()
            c.tab.call = nil
            c.tab.media = TabMedia()
        }
        controllers[id] = nil
        controllerProfiles[id] = nil
        lru.removeAll { $0 == id }
    }

    /// Settings › Tabs & Windows: how long a tab you haven't looked at keeps its page before the
    /// page is unloaded to free memory (`UnloadRules`, in minutes). Never (0) turns automatic
    /// unloading off. An hour to start, like the archive's 12 hours: long enough that a tab you
    /// left for lunch comes back as it was.
    var unloadAfterMinutes: Double {
        didSet {
            guard unloadAfterMinutes != oldValue else { return }
            Preferences.unloadAfterMinutes = unloadAfterMinutes
        }
    }

    /// Unloads the pages of tabs left alone for longer than `unloadAfterMinutes`. The back/forward list and scroll
    /// position stay on the tab, and the page loads again when you go back to it.
    func unloadIdleTabs(now: Date = .now) {
        // Kept up while unloading is off too, so turning it on doesn't unload what you've just read.
        lastInUse = lastInUse.filter { controllers[$0.key] != nil }
        noteInUse(Set(windows.flatMap { $0.shownTabIDs }), at: now)
        guard unloadAfterMinutes > UnloadRules.never else { return }
        let idle = controllers.values.map(\.tab).filter { tab in
            UnloadRules.isIdle(lastActive: max(tab.lastActive, lastInUse[tab.id] ?? .distantPast), now: now, afterMinutes: unloadAfterMinutes)
                && !staysLoaded(tab)
        }
        guard !idle.isEmpty else { return }
        for tab in idle {
            for window in windows { window.cancelPrompts(for: tab.id) }
            unload(tab.id)
        }
        scheduleSave()
    }

    /// Tabs whose page is there on purpose, or would lose something: pinned tabs and favourites, one an agent
    /// handed you, a site you let send notifications (they stop with its page), and whatever offloading by hand
    /// refuses too (on screen, in a call, playing, half-written).
    private func staysLoaded(_ tab: BrowserTab) -> Bool {
        tab.isPinned || tab.favoriteID != nil || agents.holds[tab.id] != nil
            || tab.url?.host().map { sitePermissions(for: $0, isPrivate: tab.isPrivate)[EnginePermission.notifications.rawValue] == true } == true
            || offloadStatus(for: tab) != .ready
    }

    /// On screen, or an agent is working in it.
    func noteInUse(_ ids: Set<UUID>, at now: Date = .now) {
        for id in ids { lastInUse[id] = now }
    }

    /// Looks for idle tabs once a minute. The first look comes a minute after launch, so pages
    /// restored at launch are never unloaded the moment they open, and while Browsa sleeps so
    /// does the check: the first look after waking catches up.
    private func startTabUnloader() {
        unloadLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                self.unloadIdleTabs()
            }
        }
    }

    // MARK: Opening tabs

    /// A new today tab at the top of a space, or at `index`. Opening into Private makes the Private space.
    /// With an `opener`, the tab remembers it (closing goes back there) and joins its run of links.
    @discardableResult
    func insertTab(url: URL?, in space: Space, isPrivate: Bool = false, source: Frecency.VisitSource = .typed,
                   at index: Int = 0, opener: BrowserTab? = nil, for window: Browser? = nil) -> BrowserTab {
        let wantsPrivate = isPrivate || space.isPrivate
        let target = wantsPrivate ? openPrivateSpace() : space
        let tab = BrowserTab(url: nil, isPrivate: wantsPrivate)
        tab.windowKey = (window ?? activeWindow)?.windowKey
        place(tab, in: target, at: index, opener: opener)
        if let url { controller(for: tab).load(url, source: source) }
        scheduleSave()
        return tab
    }

    private func place(_ tab: BrowserTab, in space: Space, at index: Int, opener: BrowserTab?) {
        placement.place(tab, in: space, at: index, opener: opener)
    }

    /// Where a tab opened from `opener` goes in Today (`TabPlacement.indexForChild`).
    func indexForChild(of opener: BrowserTab, in space: Space) -> Int {
        placement.indexForChild(of: opener, in: space)
    }

    /// Where a new tab goes (`TabPlacement.newTabSpot`, shared with iOS).
    func newTabSpot(asNewTab: Bool, belowCurrent: Bool, privateRequested: Bool, target: Space,
                    currentSpace: Space, current: BrowserTab?) -> (index: Int, opener: BrowserTab?) {
        placement.newTabSpot(asNewTab: asNewTab, belowCurrent: belowCurrent, privateRequested: privateRequested,
                             target: target, currentSpace: currentSpace, current: current)
    }

    /// A window moved to another tab: a run of links from the old one is over.
    func selectionChanged(to tab: BrowserTab?) {
        placement.selectionChanged(to: tab?.id)
        if let tab { markLiveItemRead(tab) }
    }

    /// Cmd-click on a link: a new today tab just under the one it came from.
    func openInNewTab(_ url: URL, from opener: BrowserTab, foreground: Bool) {
        let space = space(containing: opener) ?? regularSpaces[0]
        let window = window(showing: opener)
        let tab = insertTab(url: url, in: space, isPrivate: opener.isPrivate, source: .link,
                            at: indexForChild(of: opener, in: space), opener: opener,
                            for: window ?? owner(of: opener))
        if foreground { window?.select(tab) } else { window?.showToast(String(localized: "Opened in background")) }
    }

    /// A page opened a window. It becomes a tab right after its opener, in front.
    /// A window an extension's side panel opened (Raindrop's Sign in), as a tab at the top of the window in
    /// front. The page is kept, so window.opener still reaches the panel.
    func openPanelPopup(page: any EnginePage, url: URL?) -> TabController? {
        guard let window = activeWindow else { return nil }
        let tab = BrowserTab(url: url, isPrivate: window.currentSpace.isPrivate)
        tab.windowKey = window.windowKey
        window.currentSpace.today.insert(tab, at: 0)
        let c = TabController(tab: tab, library: self) { _ in page }
        adopt(c)
        window.select(tab)
        scheduleSave()
        return c
    }

    func openPopup(from opener: BrowserTab, page: any EnginePage, url: URL?) -> TabController {
        let space = space(containing: opener) ?? regularSpaces[0]
        let tab = BrowserTab(url: url, isPrivate: opener.isPrivate)
        let showing = window(showing: opener)
        let window = showing ?? activeWindow
        tab.windowKey = window?.windowKey
        place(tab, in: space, at: indexForChild(of: opener, in: space), opener: opener)
        let c = TabController(tab: tab, library: self) { _ in page }
        adopt(c)
        // An agent's tab nobody is watching doesn't take you away from yours.
        if showing != nil || !agents.isWorking(in: opener) { window?.select(tab) }
        scheduleSave()
        return c
    }

    /// A page asked for a sized window (a sign-in, usually). It gets a small window over its opener's,
    /// and the tab list doesn't change.
    func openPopupWindow(from opener: BrowserTab, page: any EnginePage, features: PopupFeatures) -> PopupWindow {
        let parent = (window(showing: opener) ?? activeWindow)?.nsWindow
        let popup = PopupWindow(page: page, opener: opener, library: self, features: features, over: parent)
        popupWindows.append(popup)
        return popup
    }

    /// A popup window closed: let it go, and bring back the tab that opened it.
    func popupWindowClosed(_ popup: PopupWindow) {
        popupWindows.removeAll { $0 === popup }
        guard let opener = tab(id: popup.openerID), let w = window(showing: opener) ?? owner(of: opener) else { return }
        w.select(opener)
        w.nsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Closing

    /// Closes a tab. A pinned tab is only unloaded (like Arc) unless `removingPinned` asks to
    /// take it out of the pinned section altogether.
    func close(_ tab: BrowserTab, removingPinned: Bool = false) {
        if let closeGuard, !closeGuard(tab) { return }
        for w in windows { w.cancelPrompts(for: tab.id) }
        let space = space(containing: tab)
        if RecentlyClosed.shouldRemember(tab) { controllers[tab.id]?.freeze() }
        closedTabs.remember(tab, in: space)
        lastClosedIsWindow = false
        guard let space else { return }
        // Windows showing it move on first, while it's still in the list to measure from.
        closingTabID = tab.id
        for w in windows where w.currentTab?.id == tab.id { w.moveOff(tab, in: space) }
        closingTabID = nil
        space.today.removeAll { $0.id == tab.id }
        if removingPinned, tab.isPinned {
            space.pinned.removeAll { $0.id == tab.id }
            tab.isPinned = false
        }
        if space.selectedTabID == tab.id { space.selectedTabID = nil }
        // Closing a pinned tab only unloads it, like Arc, unless it was asked to remove it.
        unload(tab.id)
        syncCoordinator?.tabClosed(tabID: tab.id)
        if let p = privateSpace, p.allTabs.isEmpty { closePrivateSpace() }
        scheduleSave()
    }

    /// The last closed tab, and where it sat in Today.
    func popRecentlyClosed() -> (tab: BrowserTab, place: ClosedPlace?)? {
        closedTabs.pop()
    }

    // MARK: Organising

    func togglePinned(_ tab: BrowserTab) {
        guard !tab.isPrivate, let space = space(containing: tab) else { return }
        // Unpinned, it joins the Today list of the window showing it. Worked out while it's still pinned,
        // so every window still lists it.
        let key = tab.isPinned ? (window(showing: tab) ?? activeWindow)?.windowKey : nil
        let unpinning = tab.isPinned
        TabRules.togglePinned(tab, in: space)
        if unpinning { tab.windowKey = key }
        scheduleSave()
    }

    /// Drag and drop in the sidebar: `tab` lands just before `target`, or at the end of the section in `fallback`.
    func move(_ tab: BrowserTab, before target: BrowserTab?, pinned: Bool, fallback: Space) {
        guard let from = space(containing: tab) else { return }
        let to = target.flatMap(space(containing:)) ?? fallback
        // While pins are shared, every Space already has this pin: it can't be pinned into another one.
        if sharesPinnedTabs, tab.isPinned, pinned, from.id != to.id, !to.isPrivate { return }
        guard TabRules.move(tab, before: target, pinned: pinned, from: from, to: to) else { return }
        // Dropped in Today: it joins the window it was dropped in.
        if !pinned { tab.windowKey = activeWindow?.windowKey ?? target?.windowKey }
        if from.id != to.id { for w in windows { w.tabLeft(tab, space: from) } }
        reloadIfProfileChanged(tab)
        scheduleSave()
    }

    func move(_ tab: BrowserTab, to space: Space) {
        guard let from = self.space(containing: tab), TabRules.canMove(tab, from: from, to: space) else { return }
        for w in windows where w.currentTab?.id == tab.id { w.moveOff(tab, in: from) }
        if tab.isPinned { tab.windowKey = activeWindow?.windowKey }
        TabRules.move(tab, from: from, to: space)
        reloadIfProfileChanged(tab)
        scheduleSave()
    }

    // MARK: Favourites

    // The rules are `FavoriteRules`, shared with iOS. History's bookmark flag is kept in step here.

    func isFavorite(_ url: URL) -> Bool { FavoriteRules.isFavorite(url, in: favorites) }

    /// Added from `space`: it shows only there when "New favourites" is set to that.
    func addFavorite(url: URL, title: String, in space: Space? = nil) {
        guard FavoriteRules.add(url: url, title: title, to: &favorites, in: space?.id,
                                onlyThere: space != nil && Preferences.keepsFavouritesToSpace) != nil else { return }
        Task { await history.setBookmarked(url, true) }
        scheduleSave()
    }

    /// Shows a favourite only in `space`, or with nil in every Space.
    func keepFavorite(_ fav: Favorite, to space: Space?) {
        FavoriteRules.keep(fav.id, to: space, in: &favorites, spaces: spaces)
        scheduleSave()
    }

    /// Its tabs go back to being ordinary Today tabs.
    func removeFavorite(_ fav: Favorite) {
        FavoriteRules.remove(fav, from: &favorites, tabs: allTabs)
        Task { await history.setBookmarked(fav.url, false) }
        scheduleSave()
    }

    func moveFavorite(_ fav: Favorite, before target: Favorite?) {
        FavoriteRules.move(fav, before: target, in: &favorites)
        scheduleSave()
    }

    var sortedFavorites: [Favorite] { FavoriteRules.sorted(favorites) }

    // MARK: Spaces

    @discardableResult
    func addSpace() -> Space {
        let space = SpaceRules.add(to: &spaces)
        scheduleSave()
        return space
    }

    /// Moves a space to where another one is, for dragging spaces into order in Settings. The Private space
    /// stays last.
    func moveSpace(_ id: UUID, to target: UUID) {
        guard SpaceRules.move(id, to: target, in: &spaces) else { return }
        scheduleSave()
    }

    /// Reorders the regular spaces (as listed in Settings), leaving the Private space where it is.
    func moveSpaces(fromOffsets source: IndexSet, toOffset destination: Int) {
        SpaceRules.move(fromOffsets: source, toOffset: destination, in: &spaces)
        scheduleSave()
    }

    func deleteSpace(_ space: Space) {
        if space.isPrivate { closePrivateSpace(); return }
        guard regularSpaces.count > 1, spaces.contains(where: { $0.id == space.id }) else { return }
        space.allTabs.forEach { unload($0.id) }
        syncCoordinator?.userRemovesManyAtOnce()
        SpaceRules.delete(space, from: &spaces, settings: &settings)
        favorites.removeAll { $0.spaceID == space.id }
        for w in windows where w.selectedSpaceID == space.id { w.leaveSpace() }
        scheduleSave()
    }

    // MARK: Site permissions

    /// A site's answers (camera, microphone, open in app…) as a tab sees them: a private tab's own answers
    /// on top of the saved ones.
    func sitePermissions(for host: String, isPrivate: Bool) -> [String: Bool] {
        let saved = settings.sitePermissions[host] ?? [:]
        guard isPrivate else { return saved }
        return saved.merging(privatePermissions[host] ?? [:]) { _, mine in mine }
    }

    /// Keeps (or with nil, forgets) one answer. One given in a private tab lasts until the private space
    /// closes and is never written to disk, so the site doesn't show up in Settings afterwards.
    func setSitePermission(_ key: String, _ value: Bool?, for host: String, isPrivate: Bool) {
        if isPrivate {
            var answers = privatePermissions[host] ?? [:]
            answers[key] = value
            privatePermissions[host] = answers.isEmpty ? nil : answers
        } else {
            var answers = settings.sitePermissions[host] ?? [:]
            answers[key] = value
            settings.sitePermissions[host] = answers.isEmpty ? nil : answers
        }
    }

    // MARK: Profiles

    /// The cookies and logins a tab's page uses: its space's profile, or private.
    func profile(for tab: BrowserTab) -> BrowsingProfile {
        if tab.isPrivate { return .ephemeral }
        return space(containing: tab).map(profile(for:)) ?? .standard
    }

    func profile(for space: Space) -> BrowsingProfile {
        if space.isPrivate { return .ephemeral }
        guard let id = space.profileID, settings.profiles.contains(where: { $0.id == id }) else { return .standard }
        return .persistent(id)
    }

    /// The profile's name, for Settings and the sidebar. Nil id is the default profile.
    func profileName(_ id: UUID?) -> String {
        id.flatMap { id in settings.profiles.first { $0.id == id }?.name } ?? String(localized: "Default")
    }

    /// A profile just added from Settings, whose name field should take focus with the name selected.
    /// Not saved.
    var renamingProfileID: UUID?

    @discardableResult
    func addProfile(named name: String? = nil) -> SpaceProfile {
        let profile = SpaceProfile(name: name ?? String(localized: "Profile \(settings.profiles.count + 2)"))
        settings.profiles.append(profile)
        scheduleSave()
        return profile
    }

    func renameProfile(_ id: UUID, to name: String) {
        guard let i = settings.profiles.firstIndex(where: { $0.id == id }) else { return }
        settings.profiles[i].name = name
        scheduleSave()
    }

    /// Moves a space to another profile. Its open pages reload signed in as that profile.
    func setProfile(_ id: UUID?, for space: Space) {
        guard !space.isPrivate, space.profileID != id else { return }
        space.profileID = id
        space.allTabs.forEach(reloadIfProfileChanged)
        scheduleSave()
    }

    /// Deletes a profile and everything it stored. Spaces that used it go back to the default profile.
    func deleteProfile(_ id: UUID) async {
        for space in regularSpaces where space.profileID == id { setProfile(nil, for: space) }
        for (tabID, profile) in controllerProfiles where profile == .persistent(id) { unload(tabID) }
        settings.profiles.removeAll { $0.id == id }
        scheduleSave()
        await engine.deleteProfile(id)
    }

    /// Spaces using a profile, for Settings. Nil id is the default profile.
    func spaces(using id: UUID?) -> [Space] {
        let known = Set(settings.profiles.map(\.id))
        return regularSpaces.filter { space in
            guard let own = space.profileID, known.contains(own) else { return id == nil }
            return own == id
        }
    }

    /// A tab whose space changed profile drops its page; windows showing it make a new one.
    func reloadIfProfileChanged(_ tab: BrowserTab) {
        guard let had = controllerProfiles[tab.id], had != profile(for: tab) else { return }
        unload(tab.id)
        pageSwaps += 1
    }

    func openPrivateSpace() -> Space {
        if let privateSpace { return privateSpace }
        let space = Space(name: String(localized: "Private"), symbol: "eye.slash", colorIndex: 0, isPrivate: true)
        spaces.append(space)
        return space
    }

    /// Closes every private tab, which removes the Private space and throws its cookies away.
    func closePrivateSpace() {
        guard let space = privateSpace else { return }
        for tab in space.allTabs {
            for w in windows { w.cancelPrompts(for: tab.id) }
            unload(tab.id)
        }
        for w in windows where w.selectedSpaceID == space.id { w.leaveSpace() }
        spaces.removeAll { $0.id == space.id }
        privatePermissions = [:]
        privateCertificateExceptions = [:]
        privateUnencryptedSites = []
        engine.resetEphemeralProfile()
        scheduleSave()
    }

    // MARK: Archive

    /// Today tabs left alone for longer than the setting go to the archive, like Arc.
    func archiveStaleTabs(now: Date = .now) {
        // `ArchiveRules`, shared with iOS. Tabs on screen in any window stay.
        let onScreen = Set(windows.flatMap { $0.shownTabIDs })
        let moved = ArchiveRules.archiveStale(in: spaces, archive: &archive, now: now,
                                              afterHours: settings.archiveAfterHours, keeping: onScreen)
        for t in moved { unload(t.id) }
        scheduleSave()
    }

    func takeFromArchive(_ tab: BrowserTab, into space: Space, for window: Browser? = nil) {
        archive.removeAll { $0.id == tab.id }
        tab.lastActive = .now
        tab.windowKey = (window ?? activeWindow)?.windowKey
        space.today.insert(tab, at: 0)
        scheduleSave()
    }

    func clearArchive() {
        archive.removeAll()
        syncCoordinator?.userRemovesManyAtOnce()
        scheduleSave()
    }

    // MARK: Blocking and privacy

    /// Tells the engine which sites may send notifications, so their pages know before they ask.
    func shareNotificationPermissions() {
        let key = EnginePermission.notifications.rawValue
        (engine as? WebNotificationsConfigurable)?.notificationPermissions = settings.sitePermissions.compactMapValues { $0[key] }
    }

    func applyBlocking() {
        let s = settings
        let config = BlockingConfiguration(isEnabled: s.blockContent, ruleGroups: Set(s.filterGroups.map(\.rawValue)),
                                           allowlist: s.blockingDisabledHosts, declineCookieBanners: s.declineCookieBanners,
                                           globalPrivacyControl: globalPrivacyControl, protectsPrivatePages: protectsPrivateWindows)
        blockingTask?.cancel()
        blockingTask = Task { [weak self] in
            guard let self else { return }
            await engine.applyBlocking(config)
            refreshFilterStatus()
            if s.blockContent, !filterStatus.isUpdating { await updateFilters(force: false) }
        }
    }

    /// Waits for blocking settings being applied right now.
    func blockingApplied() async { await blockingTask?.value }

    func updateFilters(force: Bool) async {
        guard !filterStatus.isUpdating else { return }
        filterStatus.isUpdating = true
        filterStatus.error = nil
        do {
            _ = try await engine.updateBlockingRules(force: force)
        } catch {
            filterStatus.error = String(localized: "Couldn't update filters. \(error.localizedDescription)")
        }
        filterStatus.isUpdating = false
        refreshFilterStatus()
    }

    private func refreshFilterStatus() {
        let meta = ContentBlocker.shared.metadata
        filterStatus.lastUpdated = meta.lastUpdated
        filterStatus.ruleCount = settings.filterGroups.reduce(0) { $0 + (meta.ruleCounts[$1.rawValue] ?? 0) }
    }

    func clearWebsiteData() async {
        await engine.clearWebsiteData(for: .standard)
        for profile in settings.profiles { await engine.clearWebsiteData(for: .persistent(profile.id)) }
        for w in windows where w.currentTab?.isPrivate == false { w.currentController?.page.reload() }
    }

    /// - bySettings: the Settings button, which Sync passes on to the other devices. Clearing on quit isn't:
    ///   that is this Mac's own habit, and would wipe every device's history at each quit.
    func clearHistory(bySettings: Bool = false) async {
        // With Sync running, clearing on quit leaves the shared archive alone (`HistoryClearing`).
        let plan = HistoryClearing.plan(fromSettings: bySettings, syncRunning: syncCoordinator != nil)
        await history.clearAll()
        // Clearing on quit is for leaving nothing behind; the button in Settings is about pages visited.
        if !bySettings { ChatHistory.shared.deleteAll() }
        if plan.tellOtherDevices { syncCoordinator?.historyCleared() }
        if plan.clearArchive { archive.removeAll() }
        if plan.markBulkDelete { syncCoordinator?.userRemovesManyAtOnce() }
        closedTabs.removeAll()
        closedWindows = []
        scheduleSave()
    }

    func forgetPermissions(for host: String) {
        settings.sitePermissions[host] = nil
    }

    // MARK: Suggestions

    private func makeSuggestEngine() -> SuggestEngine {
        SuggestEngine(
            history: history,
            favorites: { [weak self] in await MainActor.run { self?.favorites ?? [] } },
            openTabs: { [weak self] in
                await MainActor.run {
                    guard let self else { return [] }
                    let window = self.activeWindow
                    let inPrivate = window?.currentSpace.isPrivate ?? false
                    return self.allTabs
                        .filter { $0.url != nil && $0.id != window?.currentTab?.id && (inPrivate || !$0.isPrivate) }
                        .sorted { $0.lastActive > $1.lastActive }
                        .map { OpenTabSnapshot(id: $0.id, url: $0.url!, title: $0.title) }
                }
            },
            searchEngine: settings.searchEngine,
            remoteSuggestionsEnabled: settings.remoteSuggestions,
            extraProviders: [
                CommandProvider(commands: { [weak self] in
                    await MainActor.run { self?.activeWindow?.availableCommands() ?? [] }
                }),
                ArchivedTabsProvider(tabs: { [weak self] in
                    await MainActor.run {
                        (self?.archive ?? []).compactMap { t in t.url.map { OpenTabSnapshot(id: t.id, url: $0, title: t.title) } }
                    }
                }),
            ])
    }

    // MARK: Persistence

    func scheduleSave() {
        // Every change to the Spaces comes through here, so this is where shared pins catch up.
        sharePinnedTabs()
        guard snapshotURL != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveInBackground()
        }
    }

    /// Saves and returns once it's on disk: for quitting. Everything else saves in the background.
    func saveNow() {
        write(notifying: true)
    }

    /// Writes one save at a time, in the order they were made.
    private nonisolated static let disk = DispatchQueue(label: "browsa.state", qos: .utility)

    /// Only collecting the state happens on the main thread. Turning it into a file took long enough with a few hundred
    /// tabs to drop frames, and this runs a second after almost every click.
    func saveInBackground() {
        guard let snapshotURL else { return }
        let snap = collect(freezing: true)
        Self.disk.async { [weak self] in
            guard Self.store(snap, at: snapshotURL) else { return }
            Task { @MainActor in self?.syncCoordinator?.localStateSaved() }
        }
        Task { await history.saveNow() }
    }

    private nonisolated static func store(_ snap: BrowserSnapshot, at url: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(snap) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }

    private func collect(freezing: Bool) -> BrowserSnapshot {
        pruneSplits()
        if freezing { for c in controllers.values { c.freeze() } }
        // Next launch opens on the space the active window shows (never Private).
        let snap = currentSnapshot()
        launchSpaceID = snap.selectedSpaceID ?? launchSpaceID
        return snap
    }

    /// Saves `state.json` now, cancelling the delayed save, and returns once it's on disk (true if written). For
    /// Browsa Sync, which saves its own state only after the app's. Doesn't tell sync: the change came from it.
    @discardableResult
    func saveImmediately() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        // Pages aren't asked for their back and forward lists: a change from another device didn't touch them.
        return write(notifying: false, freezing: false)
    }

    /// The state as it would be saved now, without saving it or asking pages for their back and forward lists.
    func currentSnapshot() -> BrowserSnapshot {
        let shown = activeWindow?.currentSpace
        let selected = shown.flatMap { $0.isPrivate ? nil : $0.id } ?? launchSpaceID
        return BrowserSnapshot(spaces: regularSpaces.map(\.record), selectedSpaceID: selected,
                               favorites: favorites, archive: archive.map(\.record), settings: settings,
                               saved: savedSites).withPendingPages(pendingRemoteLoads)
    }

    @discardableResult
    private func write(notifying: Bool, freezing: Bool = true) -> Bool {
        guard let snapshotURL else { return false }
        let snap = collect(freezing: freezing)
        // After any save still being written, so an older one can't land on top of this.
        let written = Self.disk.sync { Self.store(snap, at: snapshotURL) }
        Task { await history.saveNow() }
        if written, notifying { syncCoordinator?.localStateSaved() }
        return written
    }
}

// MARK: - Extensions

/// Windows and tabs as extensions see them: each window's current space, its live tabs in order.
extension Library: EngineExtensionHost {
    var extensionWindows: [EngineWindowInfo] {
        let focused = activeWindow
        let ordered = focused.map { f in [f] + windows.filter { $0 !== f } } ?? windows
        return ordered.map { w in
            let space = w.currentSpace
            return EngineWindowInfo(id: w.id,
                                    pages: space.allTabs.filter(w.lists).compactMap { existingController(for: $0)?.page },
                                    activePage: w.currentTab.flatMap { existingController(for: $0)?.page },
                                    isFocused: w === focused, isPrivate: space.isPrivate,
                                    frame: w.nsWindow?.frame ?? .zero)
        }
    }

    /// 1Password's app refused Browsa or accepted it (OnePasswordCard).
    func extensionAppAnswered(extensionID: String, app: String, trusted: Bool) {
        guard extensionID == OnePasswordSetup.catalogID else { return }
        OnePasswordSetup.shared.heard(trusted: trusted)
    }

    /// An extension asks for something it wasn't added with. What it gets is listed as on the add sheet; permissions
    /// that need no mention there need no question here.
    func allowExtension(id: String, name: String, permissions: Set<String>, sites: Set<String>) async -> Bool {
        var lines = ExtensionManifest.summary(permissions: permissions, sites: sites)
        guard !lines.isEmpty || !sites.isEmpty else { return true }
        // Addresses with no name of their own (a pattern for part of a site) are shown as they are.
        if lines.isEmpty { lines = [.init(symbol: "globe", text: String(localized: "Read and change pages on these sites"), sites: sites.sorted())] }
        let icon = extensions.first { $0.id == id }?.icon.map { NSImage(cgImage: $0, size: .zero) }
        return await AskSheet.ask(in: activeWindow?.nsWindow) { AllowMoreSheet(name: name, icon: icon, lines: lines, answer: $0) }
    }

    /// chrome.sidePanel.open, or a toolbar click on an extension that asked for its panel instead.
    func showExtensionPanel(extensionID: String, url: URL?) -> Bool {
        let id = "ext:" + extensionID
        if let url {
            extensionPanelPages[extensionID] = url
            // An extension with no panel in its manifest (Claude) gets its panel tool now.
            if workbench.tool(id) == nil, let ext = extensions.first(where: { $0.id == extensionID }) {
                BuiltInTools.registerPanel(for: ext, in: workbench)
            }
        }
        guard workbench.tool(id) != nil, let window = activeWindow else { return false }
        window.showPanel(id)
        return true
    }

    func openExtensionPanels(extensionID: String) -> [URL] {
        shownExtensionPanels[extensionID].map { [$0] } ?? []
    }

    func focusExtensionWindow(_ id: UUID) {
        windows.first { $0.id == id }?.nsWindow?.makeKeyAndOrderFront(nil)
    }

    func openExtensionTab(url: URL?, windowID: UUID?, active: Bool) -> (any EnginePage)? {
        guard let window = windows.first(where: { $0.id == windowID }) ?? activeWindow else { return nil }
        // The page is made with its URL, so an extension page gets the web view setup it needs.
        let tab = BrowserTab(url: url, isPrivate: window.currentSpace.isPrivate)
        tab.windowKey = window.windowKey
        window.currentSpace.today.insert(tab, at: 0)
        let page = controller(for: tab).page
        if active { window.select(tab) }
        scheduleSave()
        return page
    }

    func activateExtensionTab(_ page: any EnginePage) {
        guard let tab = tab(showing: page) else { return }
        (window(showing: tab) ?? activeWindow)?.select(tab)
    }

    func closeExtensionTab(_ page: any EnginePage) {
        guard let tab = tab(showing: page) else { return }
        (window(showing: tab) ?? activeWindow)?.close(tab)
    }

    private func tab(showing page: any EnginePage) -> BrowserTab? {
        controllers.values.first { $0.page === page }?.tab
    }
}
