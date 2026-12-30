#if os(iOS)
import Foundation
import Observation
import WebKit
import Suggest

/// The single source of truth shared by the folded and unfolded layouts. Folding the phone swaps
/// the layout view only, so tabs and their web views survive untouched.
@MainActor @Observable
public final class BrowserState {
    public var spaces: [Space]
    public var selectedSpaceID: UUID
    public var favorites: [Favorite]
    public var archive: [BrowserTab] = []
    /// Saved sites, newest first.
    public var saved: [SavedSite] = []

    // Transient UI state
    public var isNewTabSheetPresented = false
    /// When the sheet is opened from the address pill to edit the current URL rather than for a new tab.
    public var newTabSheetEditsCurrentTab = false
    public var isTabSwitcherPresented = false
    public var isSettingsPresented = false
    /// Direction of the last swipe between tabs, for push transitions (nil = not a swipe).
    public var lastTabSwipeForward: Bool?
    public var isArchivePresented = false
    public var isDownloadsPresented = false
    public var isSavedPresented = false
    /// The dialog, permission or login request on screen now (one at a time).
    public internal(set) var activePrompt: WebPrompt?
    /// Short confirmation shown at the top of the screen ("Opened in background").
    public var toast: String?
    /// Set by the app from the posture. Drives desktop vs mobile sites, for the open page too.
    public var isUnfolded = false {
        didSet {
            guard isUnfolded != oldValue, let tab = currentTab else { return }
            pool.existingSession(for: tab.id)?.matchSiteModeToScreen()
        }
    }
    @ObservationIgnored var promptQueue: [(WebPrompt, CheckedContinuation<WebPromptResponse, Never>)] = []
    @ObservationIgnored var promptLog: [UUID: [Date]] = [:]
    @ObservationIgnored var toastTask: Task<Void, Never>?
    /// Tabs closed this session, newest last, with where each sat, for Cmd-Shift-T (`RecentlyClosed`).
    var closedTabs = RecentlyClosed()
    /// Tabs closed this session, newest last. In memory only, never private tabs.
    public var recentlyClosed: [BrowserTab] { closedTabs.tabs }
    /// What this one window shows and showed before in each Space, and where new tabs go
    /// (`TabSelection`, shared with the package tests). Closing a link's tab goes back to its opener.
    @ObservationIgnored var selection = TabSelection()
    /// iOS doesn't show Live Folders yet; it leaves them as the Mac set them.
    static let showsLiveFolders = false
    /// Small pictures of each tab's page for the tab grid, taken as you leave a tab.
    /// Saved to disk except for private tabs; a tab without one shows its icon.
    public var thumbnails: [UUID: UIImage] = [:]
    /// Filter list download/compile state, for Settings.
    public internal(set) var filterStatus = FilterStatus()
    @ObservationIgnored var blockingTask: Task<Void, Never>?
    @ObservationIgnored var lastCookieToastURL: String?
    /// The article shown in Reader, when it's open.
    public var readerArticle: ReaderArticle?
    /// Live downloads and finished files, newest first.
    public let downloads = DownloadManager()

    public var settings = BrowserSettings() {
        didSet {
            guard settings != oldValue else { return }
            if settings.searchEngine != oldValue.searchEngine || settings.remoteSuggestions != oldValue.remoteSuggestions {
                suggest = makeSuggestEngine()
            }
            if settings.blockContent != oldValue.blockContent || settings.filterGroups != oldValue.filterGroups
                || settings.declineCookieBanners != oldValue.declineCookieBanners
                || settings.blockingDisabledHosts != oldValue.blockingDisabledHosts {
                applyContentBlocking()
            }
            if settings.adaptiveDarkMode != oldValue.adaptiveDarkMode {
                applyAdaptiveDarkMode()
            }
            if settings.hidesEmptyPrivateSpace != oldValue.hidesEmptyPrivateSpace { fitPrivateSpace() }
            scheduleSave()
        }
    }
    public var searchEngine: SearchEngine { settings.searchEngine }
    /// The system is in Dark Mode. Set by the app from its window's appearance; Adaptive Dark Mode
    /// only repaints pages while it's true.
    public var systemIsDark = false {
        didSet { if systemIsDark != oldValue { applyAdaptiveDarkMode() } }
    }

    /// When and which way the space last changed, so tab lists can cascade in from that side.
    public struct SpaceSwitch: Equatable, Sendable {
        public let at: Date
        public let forward: Bool
    }
    public private(set) var lastSpaceSwitch: SpaceSwitch?
    /// The tab gallery is over the page, so the page's colour shouldn't surround it.
    public var tabGridCoversPage = false
    /// The tab a gallery zoom is growing into, before it becomes the current tab. Its colour
    /// surrounds the page during the zoom, so the colour beside the page doesn't change on landing.
    public var tabGridLandingTab: BrowserTab?
    /// The gallery's zoom picture is over the page, so the address bar waits to come in with the page.
    public var tabGridHidesAddressBar = false
    /// The gallery is on screen, until it has fully gone. A site's own layout waits for it.
    public var tabGridIsOnScreen = false

    public let history: HistoryStore
    @ObservationIgnored let pool = WebViewPool()
    @ObservationIgnored public private(set) var suggest: SuggestEngine!
    @ObservationIgnored private let snapshotURL: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored let thumbnailStore: ThumbnailStore?
    /// "Visit Anyway" answers given in private tabs, like `settings.certificateExceptions`. Never saved, and
    /// dropped when the last private tab closes.
    @ObservationIgnored var privateCertificateExceptions: [String: String] = [:]
    /// Layouts picked for sites in private tabs, like `settings.siteFullWidth`. Never saved, and dropped with
    /// the private tabs.
    var privateSiteFullWidth: [String: Bool] = [:]
    /// Camera, microphone and motion answers given in a private tab: gone when the private tabs close, and never saved.
    @ObservationIgnored var privateSitePermissions: [String: [String: Bool]] = [:]
    /// The space you were in before going into Private, to go back to when it closes.
    @ObservationIgnored var spaceBeforePrivate: UUID?

    // MARK: Browsa Sync hooks. All inert while Sync is off (nil, empty or false).

    /// True when `state.json` was there but couldn't be read, so this run started from the fresh fallback state.
    /// Browsa Sync then refuses to treat what's on screen as the real state (`SyncWiring`). Nothing else changes.
    @ObservationIgnored public private(set) var stateLoadFailed = false
    /// Called after `state.json` has been written (Browsa Sync looks for changes then). Nil with Sync off.
    @ObservationIgnored public var onSaved: (() -> Void)?
    /// Called when the user deliberately removes a lot at once (Clear Archive, Clear Tabs, deleting a Space), so
    /// Browsa Sync sends it rather than taking it for a damaged state. Nil with Sync off.
    @ObservationIgnored public var onIntendedBulkRemoval: (() -> Void)?
    /// Told when pages navigate, for Browsa Sync. Nil with Sync off.
    @ObservationIgnored public weak var pageObserver: (any PageActivityObserver)? {
        didSet {
            // Live pages watch for the user's touches only while Sync runs.
            guard (pageObserver == nil) != (oldValue == nil) else { return }
            for session in pool.allSessions { session.watchesTouches = pageObserver != nil }
        }
    }
    /// Tabs whose address came from another device while their page was alive: the page loads it the next time
    /// the tab is shown (`BrowserState+Sync.swift`). Their old page's state isn't saved over the cleared one.
    @ObservationIgnored public internal(set) var pendingRemoteLoads: [UUID: SnapshotMerge.Page] = [:]
    /// Those loads once started, until they commit: the old page's back and forward list isn't saved meanwhile.
    @ObservationIgnored var remoteLoads = RemoteLoadsInFlight()

    public init(history: HistoryStore = HistoryStore(fileURL: HistoryStore.defaultFileURL()),
                snapshotURL: URL? = BrowserState.defaultSnapshotURL(),
                thumbnailStore: ThumbnailStore? = ThumbnailStore()) {
        self.history = history
        self.snapshotURL = snapshotURL
        self.thumbnailStore = thumbnailStore
        if let snapshotURL, let data = try? Data(contentsOf: snapshotURL),
           let snap = try? JSONDecoder().decode(BrowserSnapshot.self, from: data), !snap.spaces.isEmpty {
            spaces = snap.spaces.map(Space.init)
            selectedSpaceID = snap.selectedSpaceID ?? snap.spaces[0].id
            favorites = snap.favorites
            archive = snap.archive.map(BrowserTab.init)
            saved = snap.saved ?? []
            if let s = snap.settings { settings = s }
        } else {
            let personal = Space(name: String(localized: "Personal"), symbol: "house.fill", colorIndex: 0)
            spaces = [personal, Space(name: String(localized: "Work"), symbol: "briefcase.fill", colorIndex: 1)]
            selectedSpaceID = personal.id
            favorites = []
            // A file that's there but didn't load is not a new install: keep a copy of it before the next save
            // writes over it, and note it (Sync reads the note; see StateFileRecovery).
            stateLoadFailed = snapshotURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if stateLoadFailed, let snapshotURL { StateFileRecovery.recordFailedLoad(of: snapshotURL) }
        }
        // A saved state with no ordinary Space would crash below; start a fresh one instead.
        SpaceRules.ensureRegularSpace(in: &spaces)
        if !spaces.contains(where: { $0.id == selectedSpaceID && !$0.isPrivate }) {
            selectedSpaceID = spaces.first { !$0.isPrivate }!.id
        }
        // Private is never saved, so each launch starts with an empty one (unless the user hides it).
        SpaceRules.fitPrivateSpace(in: &spaces, showsWhenEmpty: !settings.hidesEmptyPrivateSpace)
        suggest = makeSuggestEngine()
        applyContentBlocking()
        applyAdaptiveDarkMode()
        loadSavedThumbnails()
    }

    private func loadSavedThumbnails() {
        guard let thumbnailStore else { return }
        let ids = Set((spaces.flatMap(\.allTabs) + archive).map(\.id) + saved.map(\.id))
        Task {
            let saved = await Task.detached(priority: .utility) { thumbnailStore.loadAll(keeping: ids) }.value
            for (id, data) in saved where thumbnails[id] == nil {
                thumbnails[id] = UIImage(data: data)
            }
        }
    }


    public static func defaultSnapshotURL() -> URL {
        AppFolders.support.appending(path: "Browser/state.json")
    }

    // MARK: Selection

    public var currentSpace: Space {
        spaces.first { $0.id == selectedSpaceID } ?? spaces[0]
    }

    public var currentTab: BrowserTab? { currentSpace.selectedTab }

    // MARK: Private space

    /// Every space but Private. Settings, "New Tab in…" and saving only deal with these.
    public var regularSpaces: [Space] { spaces.filter { !$0.isPrivate } }

    /// Private browsing is a space of its own, always at the end of the list. When its last tab closes,
    /// everything its tabs stored goes. With "Hide Private when empty" on, the space goes too, and comes
    /// back with the next private tab.
    public var privateSpace: Space? { spaces.first { $0.isPrivate } }

    /// Where a tab that isn't private goes when Private is the current space.
    var regularTargetSpace: Space {
        currentSpace.isPrivate ? (regularSpaces.first { $0.id == spaceBeforePrivate } ?? regularSpaces[0]) : currentSpace
    }

    private func openPrivateSpace() -> Space {
        SpaceRules.fitPrivateSpace(in: &spaces, showsWhenEmpty: true)
        let space = privateSpace!
        matchSidebar(of: space)
        return space
    }

    /// Going into an empty Private from another space keeps the sidebar as it was.
    private func matchSidebar(of space: Space) {
        guard space.allTabs.isEmpty, !currentSpace.isPrivate else { return }
        space.isSidebarOpen = currentSpace.isSidebarOpen
    }

    /// Closes every private tab and clears what they stored. You stay in Private, unless it hides when empty.
    public func closePrivateTabs() {
        guard let space = privateSpace else { return }
        for tab in space.allTabs {
            cancelPrompts(for: tab.id)
            thumbnails[tab.id] = nil
        }
        space.today = []
        space.pinned = []
        space.selectedTabID = nil
        pool.resetPrivateStore()
        privateCertificateExceptions = [:]
        privateSiteFullWidth = [:]
        privateSitePermissions = [:]
        fitPrivateSpace()
        scheduleSave()
    }

    /// Shows or hides the empty Private space, as Settings says. If you're in it when it goes, you're
    /// taken back to the space you came from.
    private func fitPrivateSpace() {
        if settings.hidesEmptyPrivateSpace, let space = privateSpace, space.allTabs.isEmpty {
            if currentSpace.isPrivate {
                lastSpaceSwitch = SpaceSwitch(at: .now, forward: false)
                selectedSpaceID = regularTargetSpace.id
            }
            spaceBeforePrivate = nil
        }
        SpaceRules.fitPrivateSpace(in: &spaces, showsWhenEmpty: !settings.hidesEmptyPrivateSpace)
    }

    public func session(for tab: BrowserTab) -> TabSession {
        if !pendingRemoteLoads.isEmpty, pendingRemoteLoads[tab.id] != nil { return sessionLoadingRemotePage(for: tab) }
        return pool.session(for: tab, browser: self)
    }

    public func select(_ tab: BrowserTab) {
        // Picture the page we're leaving while it's still on screen.
        if let leaving = currentTab, leaving.id != tab.id { captureThumbnail(of: leaving) }
        if let space = TabRules.space(containing: tab, in: spaces) {
            selectedSpaceID = space.id
            selection.show(tab, in: space)
        } else {
            selection.placement.selectionChanged(to: tab.id)
        }
        tab.lastActive = .now
        scheduleSave()
    }

    public func selectSpace(_ space: Space) {
        if space.isPrivate, !currentSpace.isPrivate {
            spaceBeforePrivate = selectedSpaceID
            matchSidebar(of: space)
        }
        if let from = spaces.firstIndex(where: { $0.id == selectedSpaceID }),
           let to = spaces.firstIndex(where: { $0.id == space.id }), from != to {
            lastSpaceSwitch = SpaceSwitch(at: .now, forward: to > from)
        }
        selectedSpaceID = space.id
        scheduleSave()
    }

    // MARK: New tab / navigation

    /// One tap on any plus button.
    public func presentNewTab() {
        newTabSheetEditsCurrentTab = false
        isNewTabSheetPresented = true
    }

    /// Tap on the address pill / field.
    public func presentAddressEditor() {
        newTabSheetEditsCurrentTab = currentTab != nil
        isNewTabSheetPresented = true
    }

    /// A new Today tab, selected. `asNewTab` is for tabs you ask for yourself (the plus button, Return in
    /// the new tab sheet): with "New tabs open below the current tab" they go just under the tab you're
    /// on, as on the Mac. Everything else goes to the top of Today.
    @discardableResult
    public func newTab(url: URL?, in space: Space? = nil, isPrivate: Bool = false,
                       source: Frecency.VisitSource = .typed, asNewTab: Bool = false) -> BrowserTab {
        // A tab opened while you're in Private is private too.
        let requested = space ?? currentSpace
        let wantsPrivate = isPrivate || requested.isPrivate
        if wantsPrivate, !currentSpace.isPrivate { spaceBeforePrivate = selectedSpaceID }
        let target = wantsPrivate ? openPrivateSpace() : requested
        let tab = BrowserTab(url: nil, isPrivate: wantsPrivate)
        let spot = selection.placement.newTabSpot(asNewTab: asNewTab, belowCurrent: settings.newTabsBelowCurrent,
                                                  privateRequested: isPrivate, target: target,
                                                  currentSpace: currentSpace, current: currentTab)
        selection.placement.place(tab, in: target, at: spot.index, opener: spot.opener)
        select(tab)
        if let url { session(for: tab).load(url, source: source) }
        return tab
    }

    /// Handles a tapped suggestion, favourite or Return in the new-tab sheet.
    public func perform(_ action: SuggestionAction, source: Frecency.VisitSource = .typed) {
        let reuseCurrent = newTabSheetEditsCurrentTab
        isNewTabSheetPresented = false
        switch action {
        case .switchToTab(let id, _):
            if let tab = spaces.flatMap(\.allTabs).first(where: { $0.id == id }) { select(tab) }
        case .open(let url):
            navigate(to: url, reuseCurrent: reuseCurrent, source: source)
        case .openAddress(let url):
            navigate(to: url, reuseCurrent: reuseCurrent, source: .address)
        case .search(let q):
            navigate(to: searchEngine.searchURL(for: q), reuseCurrent: reuseCurrent, source: source)
        case .command(let id):
            run(command: id)
        }
    }

    // MARK: Tab management

    /// Closes a Today tab, or unloads a pinned one (like Arc). If it was showing, the next tab follows
    /// the Mac's rule (`CloseRules`): back to its opener if you came straight from it, else the tab
    /// below, then above, then the last pinned tab.
    public func close(_ tab: BrowserTab) {
        cancelPrompts(for: tab.id)
        if RecentlyClosed.shouldRemember(tab) { pool.existingSession(for: tab.id)?.freeze() }
        OneWindowRules.close(tab, in: spaces, selection: &selection, closed: &closedTabs)
        pool.remove(tab.id)
        pendingRemoteLoads[tab.id] = nil
        pageObserver?.tabClosed(tabID: tab.id)
        thumbnails[tab.id] = nil
        if tab.isPrivate, privateSpace?.allTabs.isEmpty == true { closePrivateTabs() }
        if let thumbnailStore {
            let id = tab.id
            Task.detached(priority: .utility) { thumbnailStore.remove(id) }
        }
        scheduleSave()
    }

    /// Moves a tab within Today, for drag-to-reorder in the tab grid.
    public func moveTab(_ tab: BrowserTab, before target: BrowserTab) {
        TabRules.moveToday(tab, before: target, in: currentSpace)
        scheduleSave()
    }

    /// Reorders the Today list as shown (without favourite tabs), for a list's drag to reorder.
    public func moveListedToday(in space: Space, fromOffsets source: IndexSet, toOffset destination: Int) {
        TabRules.moveListedToday(in: space, fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    /// Snapshots a tab's page if its web view is on screen. Synchronous, so it can run just
    /// before the view is swapped out.
    public func captureThumbnail(of tab: BrowserTab) {
        guard tab.url != nil, let image = pool.existingSession(for: tab.id)?.renderThumbnail() else { return }
        thumbnails[tab.id] = image
        guard !tab.isPrivate, let thumbnailStore, let data = image.jpegData(compressionQuality: 0.7) else { return }
        let id = tab.id
        Task.detached(priority: .utility) { thumbnailStore.save(data, for: id) }
    }

    /// Cmd-Shift-T: bring back the last closed tab, with its back/forward history.
    /// It goes back where it was in Today, as the same tab.
    public func reopenClosedTab() {
        guard let tab = OneWindowRules.reopen(into: regularTargetSpace, closed: &closedTabs, now: .now) else { return }
        select(tab)
    }

    /// Pinned then today, the order the sidebar and the tab strip show.
    /// Tabs in Live Folders, which iOS doesn't show, are left out, so a swipe or a shortcut can't land on one.
    public var orderedTabs: [BrowserTab] { currentSpace.shownTabs(showingLive: Self.showsLiveFolders) }

    /// Cmd-1...8 pick that tab; Cmd-9 always picks the last one (as in Safari).
    public func selectTab(number n: Int) {
        let tabs = orderedTabs
        guard !tabs.isEmpty else { return }
        let i = n >= 9 ? tabs.count - 1 : n - 1
        guard tabs.indices.contains(i) else { return }
        select(tabs[i])
    }

    /// Ctrl-Tab / Ctrl-Shift-Tab. Wraps around.
    public func selectAdjacentTab(_ delta: Int) {
        let tabs = orderedTabs
        guard tabs.count > 1, let cur = currentTab, let i = tabs.firstIndex(where: { $0.id == cur.id }) else { return }
        lastTabSwipeForward = delta > 0
        select(tabs[(i + delta + tabs.count) % tabs.count])
    }

    // MARK: Suggest wiring

    private func makeSuggestEngine() -> SuggestEngine {
        // The engine runs off the main actor; give it snapshots, never live model objects.
        SuggestEngine(
            history: history,
            favorites: { [weak self] in
                await MainActor.run { self?.favorites ?? [] }
            },
            openTabs: { [weak self] in
                await MainActor.run {
                    guard let self else { return [] }
                    let inPrivate = self.currentSpace.isPrivate
                    return self.spaces.flatMap(\.allTabs)
                        // Private tabs only come up while you're in Private.
                        .filter { $0.url != nil && $0.id != self.currentTab?.id && (inPrivate || !$0.isPrivate) }
                        .sorted { $0.lastActive > $1.lastActive }
                        .map { OpenTabSnapshot(id: $0.id, url: $0.url!, title: $0.title) }
                }
            },
            searchEngine: settings.searchEngine,
            remoteSuggestionsEnabled: settings.remoteSuggestions,
            extraProviders: [
                CommandProvider(commands: { [weak self] in
                    await MainActor.run { self?.availableCommands() ?? [] }
                }),
                ArchivedTabsProvider(tabs: { [weak self] in
                    await MainActor.run {
                        (self?.archive ?? []).compactMap { t in
                            t.url.map { OpenTabSnapshot(id: t.id, url: $0, title: t.title) }
                        }
                    }
                }),
            ])
    }

    // MARK: Persistence

    public func scheduleSave() {
        guard snapshotURL != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    public func saveNow() {
        write(notifying: true)
    }

    /// Saves `state.json` now, cancelling the delayed save, and returns once it is on disk (true if it was
    /// written). For Browsa Sync, which must have the app's state saved before it saves its own. Doesn't call
    /// `onSaved`: the change came from sync.
    @discardableResult
    public func saveImmediately() -> Bool {
        saveTask?.cancel()
        saveTask = nil
        // Pages aren't asked for their back and forward lists: a change from another device didn't touch them.
        return write(notifying: false, freezing: false)
    }

    /// The state as it would be saved now, without saving it (and without asking pages for their back and
    /// forward lists).
    public func currentSnapshot() -> BrowserSnapshot {
        // Private is never saved. Next launch opens in the space you came to it from.
        let selected = currentSpace.isPrivate ? (spaceBeforePrivate ?? regularSpaces.first?.id) : selectedSpaceID
        return BrowserSnapshot(spaces: regularSpaces.map(\.record), selectedSpaceID: selected,
                               favorites: favorites, archive: archive.map(\.record), settings: settings,
                               saved: saved).withPendingPages(pendingRemoteLoads)
    }

    @discardableResult
    private func write(notifying: Bool, freezing: Bool = true) -> Bool {
        guard let snapshotURL else { return false }
        if freezing { pool.freezeAll() }
        guard let data = try? JSONEncoder().encode(currentSnapshot()) else { return false }
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let written = (try? data.write(to: snapshotURL, options: .atomic)) != nil
        Task { await history.saveNow() }
        if written, notifying { onSaved?() }
        return written
    }
}
#endif
