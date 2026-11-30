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
    /// Set by the app from the posture. Drives desktop vs mobile sites.
    public var isUnfolded = false
    @ObservationIgnored var promptQueue: [(WebPrompt, CheckedContinuation<WebPromptResponse, Never>)] = []
    @ObservationIgnored var promptLog: [UUID: [Date]] = [:]
    @ObservationIgnored var toastTask: Task<Void, Never>?
    /// Tabs closed this session, newest last, with where each sat, for Cmd-Shift-T (`RecentlyClosed`).
    var closedTabs = RecentlyClosed()
    /// Tabs closed this session, newest last. In memory only, never private tabs.
    public var recentlyClosed: [BrowserTab] { closedTabs.tabs }
    /// Where new tabs go, and the run of links being opened from one tab (`TabPlacement`).
    @ObservationIgnored var placement = TabPlacement()
    /// The tab each Space showed before the current one, so closing a link's tab can go back to its opener.
    @ObservationIgnored var previousSelection: [UUID: UUID] = [:]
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
            scheduleSave()
        }
    }
    public var searchEngine: SearchEngine { settings.searchEngine }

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
    /// A pinned folder just made from a row's "New Folder", waiting for its name. Its row asks for one.
    public var renamingPinnedFolderID: UUID?

    public let history: HistoryStore
    @ObservationIgnored let pool = WebViewPool()
    @ObservationIgnored public private(set) var suggest: SuggestEngine!
    @ObservationIgnored private let snapshotURL: URL?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored let thumbnailStore: ThumbnailStore?
    /// The space you were in before going into Private, to go back to when it closes.
    @ObservationIgnored var spaceBeforePrivate: UUID?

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
            let personal = Space(name: "Personal", symbol: "house.fill", colorIndex: 0)
            spaces = [personal, Space(name: "Work", symbol: "briefcase.fill", colorIndex: 1)]
            selectedSpaceID = personal.id
            favorites = []
        }
        // A saved state with no ordinary Space would crash below; start a fresh one instead.
        SpaceRules.ensureRegularSpace(in: &spaces)
        if !spaces.contains(where: { $0.id == selectedSpaceID && !$0.isPrivate }) {
            selectedSpaceID = spaces.first { !$0.isPrivate }!.id
        }
        suggest = makeSuggestEngine()
        applyContentBlocking()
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

    /// Private browsing is a space of its own, at the end of the list. It appears with the first
    /// private tab and goes away, with everything its tabs stored, when the last one closes.
    public var privateSpace: Space? { spaces.first { $0.isPrivate } }

    /// Where a tab that isn't private goes when Private is the current space.
    var regularTargetSpace: Space {
        currentSpace.isPrivate ? (regularSpaces.first { $0.id == spaceBeforePrivate } ?? regularSpaces[0]) : currentSpace
    }

    private func openPrivateSpace() -> Space {
        if let privateSpace { return privateSpace }
        let space = Space(name: "Private", symbol: "eye.slash", colorIndex: 0,
                          isSidebarOpen: currentSpace.isSidebarOpen, isPrivate: true)
        spaces.append(space)
        return space
    }

    /// Closes every private tab, which removes the Private space and clears its cookies.
    public func closePrivateSpace() {
        guard let space = privateSpace else { return }
        for tab in space.allTabs {
            cancelPrompts(for: tab.id)
            thumbnails[tab.id] = nil
        }
        let wasCurrent = selectedSpaceID == space.id
        if wasCurrent, let back = regularSpaces.first(where: { $0.id == spaceBeforePrivate }) ?? regularSpaces.first {
            lastSpaceSwitch = SpaceSwitch(at: .now, forward: false)
            selectedSpaceID = back.id
        }
        spaces.removeAll { $0.id == space.id }
        pool.resetPrivateStore()
        spaceBeforePrivate = nil
        scheduleSave()
    }

    public func session(for tab: BrowserTab) -> TabSession {
        pool.session(for: tab, browser: self)
    }

    public func select(_ tab: BrowserTab) {
        // Picture the page we're leaving while it's still on screen.
        if let leaving = currentTab, leaving.id != tab.id { captureThumbnail(of: leaving) }
        if let space = spaces.first(where: { $0.allTabs.contains { $0.id == tab.id } }) {
            selectedSpaceID = space.id
            if let old = space.selectedTabID, old != tab.id { previousSelection[space.id] = old }
            space.selectedTabID = tab.id
        }
        placement.selectionChanged(to: tab.id)
        tab.lastActive = .now
        scheduleSave()
    }

    public func selectSpace(_ space: Space) {
        if space.isPrivate, !currentSpace.isPrivate { spaceBeforePrivate = selectedSpaceID }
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
        var spot: (index: Int, opener: BrowserTab?) = (0, nil)
        if asNewTab, !isPrivate, target.id == currentSpace.id {
            spot = placement.newTabSpot(in: target, current: currentTab, belowCurrent: settings.newTabsBelowCurrent)
        }
        placement.place(tab, in: target, at: spot.index, opener: spot.opener)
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
        let space = TabRules.space(containing: tab, in: spaces)
        if RecentlyClosed.shouldRemember(tab) { pool.existingSession(for: tab.id)?.freeze() }
        closedTabs.remember(tab, in: space)
        if let space {
            if space.selectedTabID == tab.id {
                let next = CloseRules.successor(of: tab, today: space.today, in: space,
                                                previousSelection: previousSelection[space.id])
                previousSelection[space.id] = tab.id
                space.selectedTabID = next?.id
                placement.selectionChanged(to: next?.id)
            }
            space.today.removeAll { $0.id == tab.id }
        }
        pool.remove(tab.id)
        thumbnails[tab.id] = nil
        if let p = privateSpace, p.allTabs.isEmpty { closePrivateSpace() }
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
    /// It goes back where it was in Today, as a new tab carrying the old one's page and history.
    public func reopenClosedTab() {
        guard let closed = closedTabs.pop() else { return }
        let tab = RecentlyClosed.revived(closed.tab)
        tab.lastActive = .now
        let target = regularTargetSpace
        target.today.insert(tab, at: RecentlyClosed.reopenIndex(for: closed.place, in: target))
        select(tab)
    }

    /// Pinned then today, the order the sidebar and the tab strip show.
    public var orderedTabs: [BrowserTab] { currentSpace.pinned + currentSpace.today }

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
        guard let snapshotURL else { return }
        pool.freezeAll()
        // Private is never saved. Next launch opens in the space you came to it from.
        let selected = currentSpace.isPrivate ? (spaceBeforePrivate ?? regularSpaces.first?.id) : selectedSpaceID
        let snap = BrowserSnapshot(spaces: regularSpaces.map(\.record), selectedSpaceID: selected,
                                   favorites: favorites, archive: archive.map(\.record), settings: settings,
                                   saved: saved)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? FileManager.default.createDirectory(at: snapshotURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: snapshotURL, options: .atomic)
        Task { await history.saveNow() }
    }
}
#endif
