import AppKit
import Observation
import BrowserCore
import BrowserEngine
import WebKitEngine
import Suggest
import SwiftUI
import SyncWiring

/// One Browsa window: which space and tab it shows, and the transient UI around them.
/// Spaces, tabs, favourites and settings live in the shared `Library`.
@MainActor @Observable
final class Browser {
    let library: Library
    /// Stable for the window's life, for extensions.
    let id = UUID()
    /// Names the window across launches (SwiftUI restores it with the window), so each window
    /// gets its own Today tabs back. Saved on those tabs as `BrowserTab.windowKey`.
    let windowKey: UUID
    /// Opened just now rather than restored from the last launch, so it takes its size from the
    /// window in use (see `WindowSizing`).
    let isNewWindow: Bool
    var selectedSpaceID: UUID
    /// The tab this window shows in each space it has visited. Two windows never show the same tab, unless
    /// windows share tabs (`Library.windowsShareTabs`), where the page is in one and the other says so.
    private var tabSelection: [UUID: UUID] = [:]
    /// The tab each space showed before the current one, so closing a popup or link tab can go back to its opener.
    @ObservationIgnored private var previousSelection: [UUID: UUID] = [:]
    /// The tab shown before a change to the selection started, while it runs (see `changingShownTab`).
    @ObservationIgnored private var tabBeforeChange: BrowserTab?
    /// A walk through recently used tabs with ⌃Tab, from the first press until Control is let go.
    @ObservationIgnored private var recentCycle: RecentCycle?
    @ObservationIgnored private var controlMonitor: Any?
    @ObservationIgnored private var spaceBeforeChange: UUID?
    @ObservationIgnored private var shownChangeDepth = 0
    /// The AppKit window, for focusing and for matching key events to this browser.
    @ObservationIgnored weak var nsWindow: NSWindow?
    let screenCorners = ScreenCorners()
    /// The window's own traffic lights, hidden while the sidebar shows its copies, and shown in the
    /// title bar that drops down in full screen.
    @ObservationIgnored var titleBarButtons: [NSButton] = []
    /// Listens for the window closing (see `BrowserWindow.configure`); removed when it closes.
    @ObservationIgnored var closeObserver: NSObjectProtocol?

    // MARK: Transient UI state

    /// The floating command bar, when it's open.
    var commandBar: CommandBarMode?
    @ObservationIgnored private var applyingLayoutDockState = false
    /// Sidebar docked beside the page. Off, it slides over the page when the pointer reaches the edge.
    /// Side-toolbar layouts share the saved docked choice; Only tab bar always keeps the column closed.
    var isSidebarDocked: Bool {
        didSet {
            // Applying a layout changes this window, not the preference a user chose with the toggle.
            guard !applyingLayoutDockState else { return }
            if showsTopTabBar { Preferences.topBarSidebarDocked = isSidebarDocked }
            else { Preferences.sidebarDocked = isSidebarDocked }
        }
    }
    /// The undocked sidebar is showing over the page.
    var isSidebarPeeking = false
    /// Browsa slid the sidebar out itself, to show something in it, and will slide it back. Until
    /// then it stays out wherever the pointer is.
    var isSidebarPeekHeld = false
    /// The floating address bar is out. The rest of the time only its handle shows, near the top of the page.
    var floatingBarOpen = false
    /// Its handle shows: the pointer is near the top of the page.
    var floatingHandleShown = false
    /// How far the page has gone up or down, so a trackpad's jitter doesn't bring the bar out or send it away.
    @ObservationIgnored private var floatingScroll = ScrollReveal()
    /// The window is in macOS full screen, where the traffic lights also drop down with the menu bar
    /// and minimise is greyed out.
    var isFullScreen = false
    /// True while the sidebar docks or hides. The page keeps one size meanwhile and resizes once.
    private(set) var isSidebarMoving = false
    var sidebarWidth: CGFloat { didSet { Preferences.sidebarWidth = sidebarWidth } }
    /// The actual column width while a divider is tracked, so SwiftUI controls follow the drag live.
    /// Kept through the drag-end commit and width animation so geometry never jumps to a stale
    /// resting value; unlike `sidebarWidth`, this transient value is never persisted.
    var liveSidebarWidth: CGFloat? = nil
    /// A tab is being dragged from this window's sidebar: the sidebar lets it out over the page.
    var isDraggingTab = false
    /// Tabs picked together in the sidebar with ⌘ or ⇧ (`TabPicking`). Empty, or two and more.
    var pickedTabs: Set<UUID> = []
    /// Tidy Tabs is working.
    var isTidyingTabs = false
    @ObservationIgnored var pickAnchor: UUID?
    /// The place among the panes a dragged tab would open in, from the left, while it's held over the page.
    var splitDrop: Int?
    /// Where windows show their tabs. The library validates the address/density combinations.
    var tabLayout: TabLayout {
        get { library.tabLayout }
        set { library.tabLayout = newValue }
    }
    /// Comfortable rows or the compact icon rail.
    var tabDensity: TabDensity {
        get { library.tabDensity }
        set { library.tabDensity = newValue }
    }
    /// Address and navigation placement, independent of the tab strip.
    var addressBarPlacement: AddressBarPlacement {
        get { library.addressBarPlacement }
        set { library.addressBarPlacement = newValue }
    }
    /// Hovering a tab shows a preview of its page.
    var tabHoverPreviews: Bool {
        get { library.tabHoverPreviews }
        set { library.tabHoverPreviews = newValue }
    }
    /// Liquid Glass master switch; individual renderers ask for their own element below.
    var liquidGlass: Bool {
        get { library.liquidGlass }
        set { library.liquidGlass = newValue }
    }
    func liquidGlass(for element: LiquidGlassElement) -> Bool {
        library.liquidGlassConfiguration.isEnabled(element)
    }
    /// On a PROLED MacBook: rounder page corners in the screen's bottom corners (`ScreenCorners`).
    var proledBottomCorners: Bool {
        get { library.proledBottomCorners }
        set { library.proledBottomCorners = newValue }
    }
    /// A capsule floating over the page carries the address instead of the sidebar's own pill.
    var floatingAddressBar: Bool {
        get { library.floatingAddressBar }
        set { library.floatingAddressBar = newValue }
    }
    /// The floating address bar's handle only shows while the pointer is near the top of the page.
    var addressBarAutoHide: Bool {
        get { library.addressBarAutoHide }
        set { library.addressBarAutoHide = newValue }
    }
    /// Floating is valid for an expanded sidebar or top tabs; the library coerces other combinations.
    var usesFloatingAddressBar: Bool { addressBarPlacement == .floating }
    var showsTopTabBar: Bool { tabLayout == .top }
    /// Sidebar layouts with a top address use CompactTopBar. Top tabs fold their optional address
    /// row into TopTabBar instead, so the two window-level bars never stack.
    var showsTopControlsBar: Bool { tabLayout == .sidebar && addressBarPlacement == .top }
    /// The layout rendered while a divider drag crosses the density threshold. Logical
    /// preferences remain untouched until release; all chrome and sidebar views read this same
    /// preview so they cannot change ownership in different frames.
    private var sidebarPreviewLayout: LayoutPreferences?
    /// Called on every frame of a drag, mostly with what it already is.
    func setSidebarPreviewLayout(_ layout: LayoutPreferences?) {
        if sidebarPreviewLayout != layout { sidebarPreviewLayout = layout }
    }
    /// One equatable value drives every layout-owned view through the same SwiftUI transaction.
    var displayedLayout: LayoutPreferences {
        sidebarPreviewLayout ?? LayoutPreferences(
            tabLayout: tabLayout,
            tabDensity: tabDensity,
            addressBarPlacement: addressBarPlacement
        )
    }
    var displayedTabDensity: TabDensity { displayedLayout.tabDensity }
    var displayedTabLayout: TabLayout { displayedLayout.tabLayout }
    var displayedAddressBarPlacement: AddressBarPlacement { displayedLayout.addressBarPlacement }
    var displayedShowsTopTabBar: Bool { displayedTabLayout == .top }
    var displayedShowsTopControlsBar: Bool {
        displayedTabLayout == .sidebar && displayedAddressBarPlacement == .top
    }
    var displayedUsesFloatingAddressBar: Bool { displayedAddressBarPlacement == .floating }
    var displayedUsesIntegratedAddressBar: Bool { displayedAddressBarPlacement == .integrated }
    /// The page carries the address and navigation, one way or the other, so the sidebar doesn't.
    var displayedAddressIsOnPage: Bool { displayedUsesFloatingAddressBar || displayedUsesIntegratedAddressBar }
    /// The sidebar column's width: the live drag/animation width when present, then the rail in
    /// compact mode or the saved comfortable width at rest.
    var effectiveSidebarWidth: CGFloat {
        if let liveSidebarWidth { return liveSidebarWidth }
        return displayedTabDensity == .compact ? TabDensity.compactRailWidth : sidebarWidth
    }
    /// Find on page, when the find bar is open.
    var find: FindState?
    /// The page find last searched, so its marks can be cleared after a tab switch.
    @ObservationIgnored weak var findPage: (any EnginePage)?
    /// Bumped to put the cursor in the find field.
    var findFocusRequest: UUID?
    var toast: String?
    /// True while the page is dimmed for dragging out an area to capture (View › Capture › Capture Area).
    var isSelectingCaptureArea = false
    /// What the capture overlay is choosing: a dragged rectangle or an element of the page.
    var captureSelection: CaptureSelection = .area
    /// True while a capture is being taken, so a second one can't start scrolling the page under the first.
    @ObservationIgnored var isCapturing = false
    /// Buttons on the toast, e.g. "Keep in Personal" after Space Routing moved a tab.
    var toastActions: [ToastAction] = []
    /// A link opened for a quick look over the page (Option-click), not yet a tab.
    var glance: GlanceSession?
    var activePrompt: Prompt?
    /// Reader, when it's showing over the current tab.
    var reader: ReaderSession?
    var isArchivePresented = false
    /// The pinned folder being named in this window's sidebar, after New Folder.
    var renamingFolderID: UUID?
    /// The split whose popover is open.
    var stylingSplit: SplitStyling?
    /// A page to show in the Library (a plugin, pack or extension id), from a browsa://library/… link.
    var libraryTarget: String?
    /// Bumped with each request, so asking for the same page twice still opens it.
    var libraryRequest = 0
    /// The plugin or pack a sheet is asking about, so its switch can wait for the answer.
    var addingToLibrary: String?
    /// When and which way the space last changed, so tab lists cascade in from that side.
    private(set) var lastSpaceSwitch: SpaceSwitch?
    /// How each space was last left. Its tabs can still be sliding out when the next switch goes the other way.
    private(set) var spaceExits: [UUID: SpaceSwitch] = [:]
    /// The right-hand panel each space last showed. It pushes the page over, never covers it.
    private var panels: [UUID: String] = [:]
    /// Counts changes of `panel`, after each one. SwiftUI hears of a change just before it's stored. When
    /// that comes from outside its own events (an agent's task, say) it can redraw the window right then, with
    /// the old value, and leave the panel shut. This tells it again.
    private var panelChanges = 0
    var panelWidth: CGFloat { didSet { Preferences.panelWidth = panelWidth } }
    /// The first-launch intro's current phase, while it plays.
    var intro: IntroPhase?
    @ObservationIgnored var introTask: Task<Void, Never>?
    /// The page card's view, so the intro can settle exactly onto it.
    @ObservationIgnored weak var pageCardView: NSView?

    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var sidebarMoveTask: Task<Void, Never>?
    @ObservationIgnored var promptQueue: [(Prompt, CheckedContinuation<EngineDialogResponse, Never>)] = []
    @ObservationIgnored private var spaceBeforePrivate: UUID?
    @ObservationIgnored var lastCookieToastURL: URL?
    /// The puzzle piece in the address bar, so a Boost suggestion can fly into it. The sidebar and the page
    /// are separate hosting views, so positions are compared in window coordinates, through AppKit.
    @ObservationIgnored weak var siteIconView: NSView?
    /// Bumped to make the puzzle piece pulse once, showing where something went.
    var siteIconPulse = 0

    init(library: Library, windowKey: UUID = UUID(), isNewWindow: Bool = true) {
        self.library = library
        self.windowKey = windowKey
        self.isNewWindow = isNewWindow
        isSidebarDocked = library.tabLayout == .top ? false : Preferences.sidebarDocked
        sidebarWidth = max(Preferences.sidebarWidth, Sidebar.minimumWidth)
        panelWidth = Preferences.panelWidth
        let request = library.takeWindowRequest()
        let isFirst = library.windows.isEmpty
        let launch = library.regularSpaces.first { $0.id == library.launchSpaceID } ?? library.regularSpaces[0]
        let nearby = library.activeWindow.map { $0.currentSpace }.flatMap { $0.isPrivate ? nil : $0 }
        selectedSpaceID = (isFirst ? launch : nearby ?? launch).id
        library.register(self)

        switch request {
        case .tab(let tab):
            if let space = library.space(containing: tab) {
                library.window(showing: tab)?.moveOff(tab, in: space)
                if !tab.isPinned, tab.favoriteID == nil { tab.windowKey = windowKey }
                select(tab)
            }
        case .externalLink(let url):
            resolveSelection(in: currentSpace)
            openExternal(url)
        case .url(let url):
            newTab(url: url)
        case .reopened(let closed):
            for id in closed.tabIDs.reversed() {
                guard let tab = library.archive.first(where: { $0.id == id }) else { continue }
                let home = library.regularSpaces.first { $0.id == closed.homes[id] } ?? library.regularSpaces[0]
                library.takeFromArchive(tab, into: home, for: self)
                // Back in its folder, which comes back with the first of its tabs.
                if let folder = closed.folderOf[id], let look = closed.folders[home.id]?.first(where: { $0.id == folder }) {
                    if !home.isTodayFolder(folder) { home.todayFolders.append(look) }
                    tab.todayFolderID = folder
                }
            }
            for split in closed.splits { library.splits.restore(split) }
            if let space = library.regularSpaces.first(where: { $0.id == closed.spaceID }) { selectedSpaceID = space.id }
            if let tab = currentSpace.today.first(where: { $0.id == closed.selected }) { select(tab) } else { resolveSelection(in: currentSpace) }
        case .privateTab:
            newTab(url: nil, isPrivate: true)
            commandBar = .editCurrent
        case nil:
            if isFirst {
                // The first window picks up where Browsa left off. The very first launch says hello.
                resolveSelection(in: currentSpace)
                let env = ProcessInfo.processInfo.environment
                if env["BROWSA_WELCOME"] == "1" || (!Preferences.hasSeenWelcome && env["BROWSA_SNAPSHOT"] == nil) {
                    openWelcome(playingIntro: true)
                }
            } else {
                commandBar = .newTab
            }
        }
    }

    // MARK: Shared state, as this window sees it

    var spaces: [Space] { library.spaces }
    var regularSpaces: [Space] { library.regularSpaces }
    var privateSpace: Space? { library.privateSpace }
    /// The current Space's: the ones every Space shows, and its own.
    var favorites: [Favorite] { FavoriteRules.shown(library.favorites, in: currentSpace.id, of: library.spaces) }
    var sortedFavorites: [Favorite] { FavoriteRules.sorted(favorites) }
    var archive: [BrowserTab] { library.archive }
    var settings: BrowserSettings {
        get { library.settings }
        set { library.settings = newValue }
    }
    var downloads: [EngineDownload] { library.downloads }
    var filterStatus: FilterStatus { library.filterStatus }
    var recentlyClosed: [BrowserTab] { library.recentlyClosed }
    var engine: any BrowserEngine { library.engine }
    var history: HistoryStore { library.history }
    var suggest: SuggestEngine { library.suggest }

    func space(containing tab: BrowserTab) -> Space? { library.space(containing: tab) }
    func controller(for tab: BrowserTab) -> TabController { library.controller(for: tab) }

    /// Lets a page go while keeping its tab and saved back/forward state. Opening the tab makes
    /// `Library.controller(for:)` restore the page. `Library.offload` rechecks the safety rules and
    /// moves pinned or favourite tabs off screen first, so another caller cannot unload a busy page.
    func offload(_ tab: BrowserTab) {
        guard library.offload(tab) else {
            // The menu's enabled state can be stale; never fail silently after a recheck refuses.
            let status = library.offloadStatus(for: tab)
            showToast(status == .ready ? String(localized: "This tab couldn’t be offloaded.") : status.offloadHelp)
            return
        }
        PerformanceMonitor.shared.resolved([tab.id])
        showToast(String(localized: "Tab offloaded. It reloads when you open it."))
    }

    // MARK: Floating address bar

    func setFloatingBar(open: Bool) {
        floatingScroll.reset()
        guard floatingBarOpen != open else { return }
        withAnimation(open ? Motion.bouncy : Motion.snappy) { floatingBarOpen = open }
    }

    func showFloatingHandle(_ shown: Bool) {
        guard floatingHandleShown != shown else { return }
        withAnimation(shown ? Motion.bouncy : Motion.snappy) { floatingHandleShown = shown }
    }

    /// The layout changed: back to the handle, without a move.
    func resetFloatingBar() {
        floatingBarOpen = false
        floatingHandleShown = false
        floatingScroll.reset()
    }

    /// The front page scrolled. Positive is down: a little way and you're reading, and the bar and its handle both
    /// leave. Scrolling back up brings the bar out, wherever on the page you are.
    func notePageScrolled(_ delta: CGFloat) {
        guard displayedUsesFloatingAddressBar else { return }
        switch floatingScroll.scrolled(by: Double(delta)) {
        case .show: openFloatingBarFromScroll()
        case .hide:
            setFloatingBar(open: false)
            showFloatingHandle(false)
        case nil: break
        }
    }

    /// The front page was scrolled to its top, or on past it: the bar comes out however short the way there was.
    func notePageReachedTop() {
        guard displayedUsesFloatingAddressBar else { return }
        openFloatingBarFromScroll()
    }

    /// Only for the person's own scrolling: a page that moves itself (a link to a heading, a chat) doesn't count.
    private func openFloatingBarFromScroll() {
        guard shownTabs.count < 2, commandBar == nil, UserScroll.isRecent else { return }
        setFloatingBar(open: true)
    }

    func isFavorite(_ url: URL) -> Bool { FavoriteRules.isFavorite(url, in: favorites) }
    func addFavorite(url: URL, title: String) {
        if !isFavorite(url), FavoriteRules.isFull(favorites) { return showToast(FavoriteRules.fullMessage) }
        library.addFavorite(url: url, title: title, in: currentSpace)
    }
    func removeFavorite(_ fav: Favorite) { library.removeFavorite(fav) }
    func moveFavorite(_ fav: Favorite, before target: Favorite?) { library.moveFavorite(fav, before: target) }
    /// Pinning or moving a tab in a split takes the whole split along.
    func togglePinned(_ tab: BrowserTab) {
        let split = rowTabs(tab)
        library.togglePinned(tab)
        keepSplitTogether(split, following: tab)
    }
    func move(_ tab: BrowserTab, to space: Space) {
        let split = rowTabs(tab)
        library.move(tab, to: space)
        keepSplitTogether(split, following: tab)
    }
    func move(_ tab: BrowserTab, before target: BrowserTab?, pinned: Bool) {
        let split = rowTabs(tab)
        library.move(tab, before: target, pinned: pinned, fallback: currentSpace)
        keepSplitTogether(split, following: tab)
    }
    func deleteSpace(_ space: Space) { library.deleteSpace(space) }
    func closePrivateSpace() { library.closePrivateSpace() }
    func forgetPermissions(for host: String) { library.forgetPermissions(for: host) }
    func updateFilters(force: Bool) async { await library.updateFilters(force: force) }
    func scheduleSave() { library.scheduleSave() }
    func saveNow() { library.saveNow() }

    // MARK: Selection

    var currentSpace: Space { spaces.first { $0.id == selectedSpaceID } ?? regularSpaces[0] }

    var currentTab: BrowserTab? {
        let space = currentSpace
        guard let id = tabSelection[space.id] else { return nil }
        return space.allTabs.first { $0.id == id && lists($0) }
    }

    /// Whether this window's sidebar lists a tab: pinned and favourite tabs in every window,
    /// Today tabs only in the window they belong to (see `Library.owner(of:)`), or in every window
    /// when windows share tabs.
    func lists(_ tab: BrowserTab) -> Bool {
        library.windowsShareTabs || tab.isPinned || tab.favoriteID != nil || library.owner(of: tab) === self
    }

    /// The other window a tab's page is in, when this window has the tab picked too (windows sharing tabs).
    func windowHolding(_ tab: BrowserTab) -> Browser? {
        guard library.windowsShareTabs, let other = library.window(showing: tab), other !== self else { return nil }
        return other
    }

    /// "Share tabs across windows" was turned off: a tab this window had picked that belongs to
    /// another window gives way to one of its own.
    func tabsStoppedBeingShared() {
        changingShownTab {
            for (spaceID, tabID) in tabSelection {
                guard let space = spaces.first(where: { $0.id == spaceID }),
                      let tab = space.allTabs.first(where: { $0.id == tabID }), !lists(tab) else { continue }
                tabSelection[spaceID] = nil
                resolveSelection(in: space)
            }
        }
    }

    /// This window's Today tabs in a space, without the ones favourite tiles hold.
    func listedToday(in space: Space) -> [BrowserTab] { space.listedToday.filter(lists) }

    /// The pinned section's lines in this window's sidebar: tabs and folders, with what closed
    /// folders hold hidden except the tab this window shows. `hiding` leaves out a dragged entry.
    /// A split shows once, as the row of whichever of its tabs comes first.
    func pinnedRows(in space: Space, hiding: UUID? = nil) -> [PinnedRow] {
        let rows = PinnedOutline.rows(space.pinnedTree, selected: selectedTabID(in: space), hiding: hiding)
        let shown = Set(collapsingSplits(space.pinned).map(\.id))
        return rows.filter { $0.isFolder || shown.contains($0.id) }
    }

    /// Pins `tab` at `place` among the pinned (into a folder too). The rest of its split follows,
    /// just after it in the same folder, so the split stays one row.
    func pin(_ tab: BrowserTab, in space: Space, at place: PinnedPlace) {
        let split = rowTabs(tab)
        library.pin(tab, in: space, at: place)
        var previous = tab
        for mate in split where mate.id != tab.id {
            guard let at = PinnedOutline.place(of: previous.id, in: space.pinnedTree) else { break }
            library.pin(mate, in: space, at: PinnedPlace(parent: at.parent, index: at.index + 1))
            previous = mate
        }
    }

    /// Today's lines in this window's sidebar: tabs, and folders with their tabs under them.
    func todayLines(in space: Space, hiding: UUID? = nil) -> [TodayLine] {
        let rows = collapsingSplits(listedToday(in: space))
        let picked = selectedTabID(in: space)
        let row = rows.first { rowTabs($0).contains { $0.id == picked } }
        return TodayOutline.lines(rows, all: space.today, folders: space.todayFolders, selected: row?.id, hiding: hiding)
    }

    /// Puts a tab in one of Today's folders, last, with the rest of its split.
    func put(_ tab: BrowserTab, inTodayFolder id: UUID, of space: Space) {
        guard !tab.isPrivate, space.isTodayFolder(id) else { return }
        for t in rowTabs(tab) { t.favoriteID = nil }
        let lines = todayLines(in: space, hiding: rowID(tab, in: space))
        place(tab, at: TodayOutline.end(of: id, in: lines), folder: id, lines: lines, in: space)
    }

    /// Takes a tab out of its folder in Today, to just below it, with the rest of its split.
    func takeOutOfFolder(_ tab: BrowserTab, in space: Space) {
        guard let id = tab.todayFolderID, space.isTodayFolder(id) else { return }
        let lines = todayLines(in: space, hiding: rowID(tab, in: space))
        place(tab, at: TodayOutline.end(of: id, in: lines), folder: nil, lines: lines, in: space)
    }

    /// Puts a tab in a slot among Today's lines, in a folder or in none (see `Space.placeToday`).
    func place(_ tab: BrowserTab, at index: Int, folder: UUID?, lines: [TodayLine], in space: Space) {
        space.placeToday(tab, row: rowTabs(tab), at: index, folder: folder, lines: lines, isListed: lists) { move($0, before: $1, pinned: false) }
        scheduleSave()
    }

    /// The tab whose id a tab's row in the sidebar goes by: a split's first.
    private func rowID(_ tab: BrowserTab, in space: Space) -> UUID {
        let row = Set(rowTabs(tab).map(\.id))
        return todayRows(in: space).first { row.contains($0.id) }?.id ?? tab.id
    }

    /// A new folder where `tab` is, pinned or not, holding it; without a tab, an empty one in Today.
    func newFolder(holding tab: BrowserTab? = nil) {
        if let tab, tab.isPinned { return newPinnedFolder(holding: tab) }
        let space = tab.flatMap(space(containing:)) ?? currentSpace
        guard let id = space.newTodayFolder(name: String(localized: "New Folder"), holding: tab.map(rowTabs) ?? []) else { return }
        renamingFolderID = id
        scheduleSave()
    }

    /// Two tabs, one dropped onto the other, in a new folder: pinned if the one underneath is, otherwise in Today.
    func newFolder(of first: BrowserTab, and second: BrowserTab, in space: Space) {
        guard !first.isPinned else { return newPinnedFolder(of: first, and: second, in: space) }
        guard !space.isPrivate, !first.isPrivate, !second.isPrivate, first.id != second.id,
              let id = space.newTodayFolder(name: Self.folderName([first, second]), holding: rowTabs(first)) else { return }
        put(second, inTodayFolder: id, of: space)
        nameNewFolder(id, in: space)
    }

    /// One site's pages are named after it.
    static func folderName(_ tabs: [BrowserTab]) -> String {
        let hosts = Set(tabs.map { $0.url.map(URLNormalizer.displayHost) ?? "" })
        return hosts.count == 1 && hosts.first != "" ? hosts.first! : String(localized: "New Folder")
    }

    /// Closes what's in a folder, and the folder.
    func closeFolder(_ id: UUID, in space: Space) {
        let tabs = space.folder(id).map { PinnedOutline.tabIDs($0.children) } ?? []
        for tab in space.allTabs where tabs.contains(tab.id) { close(tab, removingPinned: true) }
        library.removePinnedFolder(id, in: space)
    }

    /// Starts a new pinned folder in the current space, holding `tab` if given, and names it.
    func newPinnedFolder(holding tab: BrowserTab? = nil) {
        let space = tab.flatMap(space(containing:)) ?? currentSpace
        guard !space.isPrivate, let id = library.newPinnedFolder(in: space, holding: tab) else { return }
        renamingFolderID = id
    }

    /// A new pinned folder holding two tabs, one dropped onto the other. It takes `first`'s place
    /// among the pinned, or the end of them if `first` was a Today tab (folders are pinned things).
    /// Splits come along whole. Two pages of one site name the folder; either way it's up for naming.
    func newPinnedFolder(of first: BrowserTab, and second: BrowserTab, in space: Space) {
        guard !space.isPrivate, !first.isPrivate, !second.isPrivate, first.id != second.id else { return }
        let name = Self.folderName([first, second])
        let place = first.isPinned ? PinnedOutline.place(of: first.id, in: space.pinnedTree) : nil
        guard let id = library.newPinnedFolder(in: space, at: place ?? PinnedPlace(parent: nil, index: .max), name: name) else { return }
        pin(first, in: space, at: PinnedPlace(parent: id, index: 0))
        pin(second, in: space, at: PinnedPlace(parent: id, index: .max))
        renamingFolderID = id
    }

    /// The feed the current page lists, when there's one to follow.
    var currentPageFeed: PageFeed? {
        guard library.liveFoldersOn, let tab = currentTab, !tab.isPrivate, !currentSpace.isPrivate else { return nil }
        return library.pageFeeds[tab.id]
    }

    /// "Follow in Sidebar": the current page's feed as a folder in this space.
    func followCurrentPage() {
        guard let feed = currentPageFeed else { return }
        library.follow(feed, in: currentSpace, toastIn: self)
    }

    /// Shows or hides this space's Pull Requests folder.
    func togglePullRequests() {
        let space = currentSpace
        guard !space.isPrivate else { return }
        library.liveFoldersOn = true
        if library.gitHubFolder(in: space) != nil {
            withAnimation(Motion.snappy) { library.setPullRequests(false, in: space) }
            showToast(String(localized: "Pull Requests removed from the sidebar"))
        } else {
            withAnimation(Motion.snappy) { library.setPullRequests(true, in: space) }
            showToast(String(localized: "Your pull requests are in the sidebar"), actions: [
                ToastAction(title: String(localized: "Undo")) { [weak self] in
                    withAnimation(Motion.snappy) { self?.library.setPullRequests(false, in: space) }
                },
            ])
        }
    }

    /// Shows or hides this space's Merge Requests folder.
    func toggleMergeRequests() {
        let space = currentSpace
        guard !space.isPrivate else { return }
        library.liveFoldersOn = true
        if library.gitLabFolder(in: space) != nil {
            withAnimation(Motion.snappy) { library.setMergeRequests(false, in: space) }
            showToast(String(localized: "Merge Requests removed from the sidebar"))
        } else {
            withAnimation(Motion.snappy) { library.setMergeRequests(true, in: space) }
            showToast(String(localized: "Your merge requests are in the sidebar"), actions: [
                ToastAction(title: String(localized: "Undo")) { [weak self] in
                    withAnimation(Motion.snappy) { self?.library.setMergeRequests(false, in: space) }
                },
            ])
        }
    }

    /// This window's Today tabs in a space, favourite tabs included.
    func today(in space: Space) -> [BrowserTab] { space.today.filter(lists) }

    var currentController: TabController? { currentTab.map(controller(for:)) }

    /// The tab this window shows (or last showed) in a space.
    func selectedTabID(in space: Space) -> UUID? { tabSelection[space.id] }

    /// Shows a tab. If another window already shows it, that window comes forward instead, like Arc.
    /// When windows share tabs, the page comes to this window and the other one says where it went.
    func select(_ tab: BrowserTab) {
        if !library.windowsShareTabs, let other = library.window(showing: tab), other !== self {
            other.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        // Another window's Today tab opens over there.
        if library.isOwnedElsewhere(tab, than: self), let owner = library.owner(of: tab), owner !== self {
            owner.select(tab)
            owner.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        guard let space = space(containing: tab) else { return }
        // Zap points at the page you were on.
        if tab.id != currentTab?.id { ZapPicker.stop(in: nsWindow) }
        // A Today tab no open window owns becomes this window's.
        if !tab.isPinned, tab.favoriteID == nil, tab.windowKey != windowKey { tab.windowKey = windowKey }
        changingShownTab {
            if space.id != selectedSpaceID { selectSpace(space, resolving: false) }
            setSelection(tab, in: space)
        }
        library.claimPages(of: shownTabs, for: self)
        tab.lastActive = .now
        // A split's panes are all on screen together.
        for t in splitTabs ?? [] { t.lastActive = .now }
        dismissFind()
        reader = nil
        library.existingController(for: tab)?.recoverIfNeeded()
        scheduleSave()
    }

    func selectSpace(_ space: Space) { selectSpace(space, resolving: true) }

    private func selectSpace(_ space: Space, resolving: Bool) {
        guard space.id != selectedSpaceID else { return }
        if space.isPrivate, !currentSpace.isPrivate { spaceBeforePrivate = selectedSpaceID }
        if let from = spaces.firstIndex(where: { $0.id == selectedSpaceID }),
           let to = spaces.firstIndex(where: { $0.id == space.id }) {
            noteSwitch(to: space, forward: to > from)
        }
        changingShownTab {
            selectedSpaceID = space.id
            if resolving { resolveSelection(in: space) }
        }
        dismissFind()
        reader = nil
        toast = nil
        scheduleSave()
    }

    private func noteSwitch(to space: Space, forward: Bool) {
        let crossFades = SpacePalette.appearance(for: space)?.name != SpacePalette.appearance(for: currentSpace)?.name
        let change = SpaceSwitch(at: .now, forward: forward, crossFades: crossFades)
        lastSpaceSwitch = change
        spaceExits[selectedSpaceID] = change
    }

    /// First visit to a space in this window: show the tab the space last had, unless another window has it.
    private func resolveSelection(in space: Space) {
        guard tabSelection[space.id] == nil else { return }
        // The space's last tab if it's this window's, else this window's most recent one there.
        // When windows share tabs, any tab is this window's.
        let shared = library.windowsShareTabs
        let mine = { (t: BrowserTab) in shared || t.isPinned || t.favoriteID != nil || t.windowKey == self.windowKey }
        let candidates = [space.selectedTab].compactMap { $0 }.filter(mine)
            + today(in: space).filter { shared || $0.windowKey == windowKey }.sorted { $0.lastActive > $1.lastActive }
            + [space.selectedTab].compactMap { $0 }.filter(lists)
        guard let tab = candidates.first(where: { library.window(showing: $0) == nil }) else { return }
        tabSelection[space.id] = tab.id
    }

    /// Runs a change to what this window shows, then tells picture in picture which tab it left and which it
    /// came to, once, however many steps the change took.
    private func changingShownTab(_ change: () -> Void) {
        // The tabs being left were on screen until now, so their idle time starts here.
        if shownChangeDepth == 0 { library.noteInUse(shownTabIDs) }
        if shownChangeDepth == 0 { tabBeforeChange = currentTab; spaceBeforeChange = currentSpace.id }
        shownChangeDepth += 1
        change()
        shownChangeDepth -= 1
        guard shownChangeDepth == 0 else { return }
        let before = tabBeforeChange
        tabBeforeChange = nil
        let after = currentTab
        let changedSpace = spaceBeforeChange != currentSpace.id
        spaceBeforeChange = nil
        if before?.id != after?.id { library.videoPiP.shownTabChanged(from: before, to: after, changedSpace: changedSpace) }
    }

    private func setSelection(_ tab: BrowserTab?, in space: Space) {
        changingShownTab { applySelection(tab, in: space) }
    }

    private func applySelection(_ tab: BrowserTab?, in space: Space) {
        if let old = tabSelection[space.id], old != tab?.id { previousSelection[space.id] = old }
        tabSelection[space.id] = tab?.id
        library.selectionChanged(to: tab)
        // Remembered with the space, for the next launch.
        space.selectedTabID = tab?.id
        if let tab, let c = library.existingController(for: tab) { engine.pageDidBecomeActive(c.page) }
    }

    /// `tab` is going away from this window (closed, moved, or opened in another window).
    /// A tab you came to straight from the one that opened it (a sign-in popup, a link) goes back to
    /// that tab, like Chrome and Firefox. Otherwise Arc's rule: the tab below, then above.
    func moveOff(_ tab: BrowserTab, in space: Space) {
        guard tabSelection[space.id] == tab.id else { return }
        if selectedSpaceID == space.id { dismissFind(); reader = nil }
        // In a split, the pane beside it comes to the front, and the split stays on screen.
        if selectedSpaceID == space.id, let panes = splitTabs, let i = panes.firstIndex(where: { $0.id == tab.id }) {
            let rest = panes.filter { $0.id != tab.id }
            if let next = rest.indices.contains(i) ? rest[i] : rest.last {
                setSelection(next, in: space)
                return
            }
        }
        // The rule is `CloseRules.successor`, shared with iOS, given what this window knows: its own
        // Today list, the tab it showed before, and the tabs other windows are showing.
        // Leaving a pinned tab only unloads it, like Arc (the rule gives nil).
        let elsewhere = Set(library.windows.filter { $0 !== self }.flatMap { $0.shownTabIDs })
        let next = CloseRules.successor(of: tab, today: today(in: space), in: space,
                                        previousSelection: previousSelection[space.id],
                                        isAvailable: { !elsewhere.contains($0.id) }, isListed: lists)
        setSelection(next, in: space)
    }

    /// A tab this window showed was dragged into another space.
    func tabLeft(_ tab: BrowserTab, space: Space) {
        guard tabSelection[space.id] == tab.id else { return }
        let elsewhere = Set(library.windows.filter { $0 !== self }.flatMap { $0.shownTabIDs })
        setSelection(space.allTabs.first { !elsewhere.contains($0.id) && lists($0) }, in: space)
    }

    /// The space this window shows was deleted or closed.
    func leaveSpace() {
        let back = regularSpaces.first { $0.id == spaceBeforePrivate && $0.id != selectedSpaceID }
            ?? regularSpaces.first { $0.id != selectedSpaceID } ?? regularSpaces[0]
        noteSwitch(to: back, forward: false)
        changingShownTab {
            tabSelection[selectedSpaceID] = nil
            selectedSpaceID = back.id
            resolveSelection(in: back)
        }
        spaceBeforePrivate = nil
        dismissFind()
        reader = nil
    }

    // MARK: Browsa Sync

    /// What this window shows in each Space, and the Today list it shows there, taken just before a change from
    /// another device is applied, to pick successors from afterwards.
    func syncShownBefore() -> [UUID: (tab: BrowserTab, today: [BrowserTab])] {
        var shown: [UUID: (tab: BrowserTab, today: [BrowserTab])] = [:]
        for (spaceID, tabID) in tabSelection {
            guard let space = library.spaces.first(where: { $0.id == spaceID }),
                  let tab = space.allTabs.first(where: { $0.id == tabID }) else { continue }
            shown[spaceID] = (tab, today(in: space))
        }
        return shown
    }

    /// After a change from another device: Spaces that took the account's id (first join) keep their place in
    /// this window, a deleted Space is left, and a shown tab that went away (deleted, archived or moved to another
    /// Space) gives way to the next one by the usual close rule.
    func syncApplied(shownBefore: [UUID: (tab: BrowserTab, today: [BrowserTab])], remap: [UUID: UUID]) {
        for (old, new) in remap where old != new {
            if selectedSpaceID == old { selectedSpaceID = new }
            if let t = tabSelection.removeValue(forKey: old) { tabSelection[new] = t }
            if let t = previousSelection.removeValue(forKey: old) { previousSelection[new] = t }
            if let p = panels.removeValue(forKey: old), panels[new] == nil { panels[new] = p }
            if spaceBeforePrivate == old { spaceBeforePrivate = new }
        }
        if !library.spaces.contains(where: { $0.id == selectedSpaceID }) { leaveSpace() }
        let elsewhere = Set(library.windows.filter { $0 !== self }.flatMap { $0.shownTabIDs })
        for (oldID, entry) in shownBefore {
            let spaceID = remap[oldID] ?? oldID
            guard let space = library.spaces.first(where: { $0.id == spaceID }) else {
                tabSelection[spaceID] = nil
                continue
            }
            guard tabSelection[spaceID] == entry.tab.id,
                  !space.allTabs.contains(where: { $0.id == entry.tab.id }) else { continue }
            let present = Set(space.allTabs.map(\.id))
            let next = CloseRules.successor(of: entry.tab, today: entry.today, in: space,
                                            previousSelection: previousSelection[spaceID],
                                            isAvailable: { present.contains($0.id) && !elsewhere.contains($0.id) },
                                            isListed: lists)
            if selectedSpaceID == spaceID { dismissFind(); reader = nil }
            setSelection(next, in: space)
        }
    }

    /// Pinned then today: the order the sidebar shows and Cmd-1…9 count.
    var orderedTabs: [BrowserTab] { currentSpace.pinned + today(in: currentSpace) }

    func selectTab(number n: Int) {
        let tabs = orderedTabs
        guard !tabs.isEmpty else { return }
        let i = n >= 9 ? tabs.count - 1 : n - 1
        if tabs.indices.contains(i) { select(tabs[i]) }
    }

    func selectAdjacentTab(_ delta: Int) {
        let tabs = orderedTabs
        guard tabs.count > 1 else { return }
        guard let cur = currentTab, let i = tabs.firstIndex(where: { $0.id == cur.id }) else { select(tabs[0]); return }
        select(tabs[(i + delta + tabs.count) % tabs.count])
    }

    // MARK: ⌃Tab

    /// Settings › Tabs: ⌃Tab goes to recently used tabs, as in Arc and other browsers. Off: down the sidebar.
    nonisolated static let recentTabsKey = "controlTabRecentOrder"

    private struct RecentCycle {
        /// The space's tabs, most recently used first, as they were at the first press. The tab you were on is first.
        var order: [UUID]
        var index = 0
        /// When each was last used, to put back for the tabs only passed through.
        var stamps: [UUID: Date]
    }

    /// ⌃Tab and ⌃⇧Tab.
    func controlTab(_ delta: Int) {
        if UserDefaults.standard.object(forKey: Self.recentTabsKey) as? Bool ?? true {
            cycleRecentTab(delta)
        } else {
            selectAdjacentTab(delta)
        }
    }

    /// One press goes back to the tab you were on last. Holding Control and pressing Tab again walks
    /// further back; letting go of Control settles on the tab showing. Tabs passed on the way keep
    /// their place in the order, so the next ⌃Tab still comes back to where you started.
    private func cycleRecentTab(_ delta: Int) {
        // Control was let go while Browsa wasn't looking (another app came forward): that walk is over.
        if recentCycle != nil, !NSEvent.modifierFlags.contains(.control) { endRecentCycle() }
        if recentCycle == nil {
            var tabs = orderedTabs.sorted { $0.lastActive > $1.lastActive }
            guard tabs.count > 1 else { return }
            if let current = currentTab, let i = tabs.firstIndex(where: { $0.id == current.id }) {
                tabs.insert(tabs.remove(at: i), at: 0)
            }
            recentCycle = RecentCycle(order: tabs.map(\.id),
                                      stamps: Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0.lastActive) }))
            controlMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                if !event.modifierFlags.contains(.control) { self?.endRecentCycle() }
                return event
            }
        }
        guard var cycle = recentCycle else { return }
        let tabs = orderedTabs
        // Skip any tab closed since the walk began.
        for _ in cycle.order.indices {
            cycle.index = (cycle.index + delta + cycle.order.count) % cycle.order.count
            if let tab = tabs.first(where: { $0.id == cycle.order[cycle.index] }) {
                recentCycle = cycle
                select(tab)
                return
            }
        }
    }

    private func endRecentCycle() {
        if let controlMonitor { NSEvent.removeMonitor(controlMonitor) }
        controlMonitor = nil
        guard let cycle = recentCycle else { return }
        recentCycle = nil
        let landed = currentTab?.id
        for tab in orderedTabs where tab.id != landed {
            if let stamp = cycle.stamps[tab.id] { tab.lastActive = stamp }
        }
    }

    func selectAdjacentSpace(_ delta: Int) {
        let spaces = shownSpaces
        guard spaces.count > 1, let i = spaces.firstIndex(where: { $0.id == selectedSpaceID }) else { return }
        let j = i + delta
        guard spaces.indices.contains(j) else { return }
        selectSpace(spaces[j])
    }

    func selectSpace(number n: Int) {
        let spaces = shownSpaces
        if spaces.indices.contains(n - 1) { selectSpace(spaces[n - 1]) }
    }

    /// The spaces the switcher shows: the Agent space only while it's in use (or you're in it).
    var shownSpaces: [Space] {
        spaces.filter { $0.id == selectedSpaceID || library.agents.showsInSidebar($0) }
    }

    // MARK: Opening tabs

    /// `asNewTab` is for tabs you ask for yourself (⌘T): with "New tabs open: Below the current tab"
    /// they go just under the tab you're on, instead of the top of Today.
    @discardableResult
    func newTab(url: URL?, in space: Space? = nil, isPrivate: Bool = false,
                source: Frecency.VisitSource = .typed, select shouldSelect: Bool = true,
                asNewTab: Bool = false) -> BrowserTab {
        // Space Routing: a site with a rule opens in its Space, unless a Space was asked for or the tab is private.
        var target = space ?? currentSpace
        var routed: SpaceRouter.Match?
        if space == nil, !isPrivate, !currentSpace.isPrivate, let match = SpaceRouter.shared.match(for: url, in: regularSpaces),
           let home = regularSpaces.first(where: { $0.id == match.destination.spaceID }), home.id != currentSpace.id {
            target = home
            routed = match
        }
        let from = currentSpace
        let tab: BrowserTab
        // A Space Routing move is never "below the current tab": that tab is in another Space.
        let spot = library.newTabSpot(asNewTab: asNewTab && routed == nil, belowCurrent: settings.newTabsBelowCurrent,
                                      privateRequested: isPrivate, target: target, currentSpace: currentSpace,
                                      current: currentTab)
        if let opener = spot.opener {
            tab = library.insertTab(url: url, in: target, source: source, at: spot.index, opener: opener, for: self)
        } else {
            tab = library.insertTab(url: url, in: target, isPrivate: isPrivate, source: source, for: self)
        }
        if shouldSelect { select(tab) }
        if let routed { announceRoute(routed, to: target, tab: tab, from: from, quiet: shouldSelect) }
        return tab
    }

    /// Opens a fixed sidebar destination, reusing the most recently active tab on the same host
    /// in this privacy context instead of making a duplicate. New tabs use the normal routing rules.
    func openDestination(_ url: URL) {
        guard let host = Self.destinationHost(url) else {
            newTab(url: url, source: .bookmark)
            return
        }
        let existing = library.allTabs
            .filter { $0.isPrivate == currentSpace.isPrivate && Self.destinationHost($0.url) == host }
            .max { $0.lastActive < $1.lastActive }
        if let existing {
            select(existing)
        } else {
            newTab(url: url, source: .bookmark)
        }
    }

    private static func destinationHost(_ url: URL?) -> String? {
        guard var host = url?.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Says where a routed tab went. The first time a site moves, with a way to keep it where you were.
    private func announceRoute(_ match: SpaceRouter.Match, to space: Space, tab: BrowserTab, from: Space, quiet: Bool) {
        let first = SpaceRouter.shared.shouldAnnounce(match.pattern)
        guard first || !quiet else { return }
        guard first else { showToast(String(localized: "Opened in \(space.name)")); return }
        showToast(String(localized: "Opened \(match.pattern) in \(space.name)"), actions: [
            ToastAction(title: String(localized: "Keep in \(from.name)")) { [weak self] in
                guard let self else { return }
                SpaceRouter.shared.stop(match)
                self.move(tab, to: from)
                self.select(tab)
            },
        ])
    }

    /// A link from another app (when Browsa is the default browser).
    func openExternal(_ url: URL) {
        commandBar = nil
        let here = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        let usual = regularSpaces.first { $0.id == settings.externalLinksSpaceID } ?? here
        let target: Space = switch SpaceRouter.shared.match(for: url, in: regularSpaces)?.destination {
        case .space(let id): regularSpaces.first { $0.id == id } ?? usual
        case .currentSpace: here
        // A little window has been opened by now (`Library.openExternalInLittleWindow`).
        case .littleWindow, nil: usual
        }
        newTab(url: url, in: target, source: .link)
    }

    /// Favourites behave like Arc's: the tile holds its own tab, kept out of the Today list. One
    /// click goes back to that tab, or to a tab already showing the site, or opens one.
    /// Favourites belong to every Space, so they open where you are: Space Routing never moves them.
    /// The rule is `FavoriteRules.opening`, shared with iOS.
    func open(_ favorite: Favorite) {
        switch FavoriteRules.opening(favorite, in: currentSpace, isListed: lists) {
        case .select(let tab):
            select(tab)
        case .openNew:
            let tab = newTab(url: favorite.url, in: currentSpace, source: .bookmark)
            tab.favoriteID = favorite.id
            scheduleSave()
        }
    }

    /// The tab a click on this tile would open, so its menu acts on the same page.
    private func offloadTab(for favorite: Favorite) -> BrowserTab? {
        switch FavoriteRules.opening(favorite, in: currentSpace, isListed: lists) {
        case .select(let tab): return tab
        case .openNew: return nil
        }
    }

    func offloadStatus(for favorite: Favorite) -> TabOffloadStatus {
        guard let tab = offloadTab(for: favorite) else { return .alreadyOffloaded }
        return library.offloadStatus(for: tab)
    }

    func offload(_ favorite: Favorite) {
        guard let tab = offloadTab(for: favorite) else {
            showToast(TabOffloadStatus.alreadyOffloaded.offloadHelp)
            return
        }
        offload(tab)
    }

    /// Moves a Today tab to another open window, page and all, and goes there with it.
    func move(_ tab: BrowserTab, toWindow other: Browser) {
        guard other !== self, !tab.isPinned, tab.favoriteID == nil, let space = space(containing: tab) else { return }
        // It leaves any split it was in: a window shows its own tabs.
        library.splits.remove(tab.id)
        // Windows showing it move on first, while it's still in their list to measure from.
        for w in library.windows where w !== other && w.currentTab?.id == tab.id { w.moveOff(tab, in: space) }
        tab.windowKey = other.windowKey
        other.select(tab)
        other.nsWindow?.makeKeyAndOrderFront(nil)
        scheduleSave()
    }

    /// Moves a tab out into a window of its own.
    func openInNewWindow(_ tab: BrowserTab) {
        // It leaves any split it was in: a window shows its own tabs.
        library.splits.remove(tab.id)
        library.openWindow(.tab(tab))
    }

    // MARK: Closing

    func close(_ tab: BrowserTab, removingPinned: Bool = false) { library.close(tab, removingPinned: removingPinned) }

    /// The close button on a tab's row: a pinned tab only unloads, unless ⌘ is held.
    func closeFromRow(_ tab: BrowserTab) {
        if tab.isPinned, !CommandKey.shared.isDown { offload(tab) } else { close(tab, removingPinned: tab.isPinned) }
    }

    func closeOtherTabs(than keep: BrowserTab) {
        let kept = Set(rowTabs(keep).map(\.id))
        library.syncCoordinator?.userRemovesManyAtOnce()
        for t in listedToday(in: currentSpace) where !kept.contains(t.id) { close(t) }
        currentSpace.removeEmptyTodayFolders()
    }

    /// Clears Today in the current space, like Arc's "Clear" button.
    func clearToday() {
        let kept = shownTabIDs
        library.syncCoordinator?.userRemovesManyAtOnce()
        for t in listedToday(in: currentSpace) where !kept.contains(t.id) { close(t) }
        currentSpace.removeEmptyTodayFolders()
    }

    func reopenClosedTab() {
        if library.lastClosedIsWindow { return library.reopenClosedWindow() }
        guard let closed = library.popRecentlyClosed() else { return }
        // The same tab, id and all, with the tab that opened it forgotten.
        let tab = RecentlyClosed.revived(closed.tab)
        tab.lastActive = .now
        let target = currentSpace.isPrivate ? regularSpaces[0] : currentSpace
        tab.windowKey = windowKey
        // Back where it was, like Chrome and Firefox, when it closed in this space.
        target.today.insert(tab, at: RecentlyClosed.reopenIndex(for: closed.place, in: target))
        select(tab)
    }

    // MARK: Spaces

    func addSpace() {
        selectSpace(library.addSpace())
    }

    // MARK: Archive

    func restoreFromArchive(_ tab: BrowserTab) {
        library.takeFromArchive(tab, into: currentSpace.isPrivate ? regularSpaces[0] : currentSpace, for: self)
        select(tab)
    }

    // MARK: Sidebar

    /// Hold the page at its widest layout while AppKit animates a sidebar column.
    func beginSidebarMove() {
        sidebarMoveTask?.cancel()
        sidebarMoveTask = nil
        isSidebarMoving = true
    }

    /// Release the held page width after the column animation (or after a toggle's duration).
    func endSidebarMove(after delay: TimeInterval) {
        sidebarMoveTask?.cancel()
        sidebarMoveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(max(0, delay) * 1000)))
            guard !Task.isCancelled else { return }
            self?.isSidebarMoving = false
            self?.sidebarMoveTask = nil
        }
    }

    /// Call it without `withAnimation`: the split view animates the column itself, and the window's
    /// `.animation(value:)` covers the rest. `withAnimation` first flushes any pending SwiftUI update,
    /// and a change made during that flush was sometimes dropped, so ⌘S (or the button) did nothing.
    func toggleSidebar() {
        // Never dock a second tab strip beside TopTabBar. Asking for the sidebar from top tabs
        // switches to sidebar tabs; the library gives the address a valid sidebar placement.
        if showsTopTabBar {
            // This is an explicit Show Sidebar request, not a layout visit: honor it even when
            // the saved preference was a floating sidebar, and remember the new choice.
            Preferences.sidebarDocked = true
            tabLayout = .sidebar
            return
        }
        // The page holds its width while the sidebar moves, then resizes once (see PageHost).
        beginSidebarMove()
        endSidebarMove(after: Motion.dockDuration + 0.04)
        isSidebarDocked.toggle()
        isSidebarPeeking = false
    }

    /// Apply a layout's docked value without writing it back as a new user preference.
    func setLayoutDockState(_ docked: Bool) {
        applyingLayoutDockState = true
        defer { applyingLayoutDockState = false }
        isSidebarDocked = docked
    }

    /// The shared toolbar layout changed under this window: pick up its docked choice and close any
    /// peek. Call it without `withAnimation`, as `toggleSidebar` asks.
    func adoptLayoutDockState() {
        setLayoutDockState(showsTopTabBar ? false : Preferences.sidebarDocked)
        isSidebarPeeking = false
    }

    // MARK: Toast

    func showToast(_ text: String, actions: [ToastAction] = []) {
        toastTask?.cancel()
        toast = text
        toastActions = actions
        toastTask = Task { [weak self] in
            // Long enough to reach a button when there is one.
            try? await Task.sleep(for: .seconds(actions.isEmpty ? 1.8 : 6))
            guard !Task.isCancelled else { return }
            self?.toast = nil
            self?.toastActions = []
        }
    }

    func runToastAction(_ action: ToastAction) {
        toastTask?.cancel()
        toast = nil
        toastActions = []
        action.run()
    }

    // MARK: Blocking

    var blockingDisabledForCurrentSite: Bool { settings.blockingDisabled(for: currentTab?.url?.host()) }

    func toggleBlockingForCurrentSite() {
        guard let tab = currentTab, let host = tab.url?.host()?.lowercased() else { return }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if settings.blockingDisabled(for: host) {
            settings.blockingDisabledHosts = settings.blockingDisabledHosts.filter { host != $0 && !host.hasSuffix("." + $0) }
            showToast(String(localized: "Blockers on for \(site)"))
        } else {
            settings.blockingDisabledHosts.insert(site)
            showToast(String(localized: "Blockers off for \(site)"))
        }
        Task { @MainActor in
            await library.blockingApplied()
            controller(for: tab).page.reload()
        }
    }

    func clearWebsiteData() async {
        await library.clearWebsiteData()
        showToast(String(localized: "Website data cleared"))
    }
}

// MARK: - Small types

enum CommandBarMode: Equatable {
    /// Cmd-T: opens what you pick in a new tab.
    case newTab
    /// Cmd-L or a click on the address: replaces the current page.
    case editCurrent
    /// Cmd-K: tools and commands first, the web only as a fallback.
    case commands
}

struct SpaceSwitch: Equatable {
    let at: Date
    let forward: Bool
    /// The window goes between light and dark with it, which cross-fades everything in it.
    var crossFades = false
}

struct FindState: Equatable {
    var text = ""
    var found: Bool?
    /// "3 of 12", when the engine can count.
    var matches: FindMatches?
}

/// What a new window should show first.
enum WindowRequest {
    case tab(BrowserTab)
    case url(URL)
    /// A link from another app, when no window was open for it.
    case externalLink(URL)
    case privateTab
    /// A window that was closed, with its tabs.
    case reopened(ClosedWindow)
}

/// Preferences that aren't part of the synced browser state.
enum Preferences {
    private static var d: UserDefaults { .standard }

    /// Set once the welcome tab has opened, so the intro plays on first launch only.
    static var hasSeenWelcome: Bool {
        get { d.bool(forKey: "hasSeenWelcome") }
        set { d.set(newValue, forKey: "hasSeenWelcome") }
    }

    /// Extension ids pinned to the address pill; nil until the user first pins or unpins one.
    static var pinnedExtensions: Set<String>? {
        get { (d.array(forKey: "pinnedExtensions") as? [String]).map(Set.init) }
        set { d.set(newValue.map { Array($0).sorted() }, forKey: "pinnedExtensions") }
    }

    /// Boosts turned on, by id (`Boost`). Stored under the old Site Styles key so choices made in 1.2.1 carry over.
    static var boosts: Set<String> {
        get { Set(d.stringArray(forKey: "siteStyles") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "siteStyles") }
    }

    /// Boosts whose suggestion has been shown and answered, so it doesn't come back.
    static var boostHintsDone: Set<String> {
        get { Set(d.stringArray(forKey: "siteStyleHintsDone") ?? []) }
        set { d.set(Array(newValue).sorted(), forKey: "siteStyleHintsDone") }
    }

    /// The Settings tab to show next, so other places can open Settings on a given tab.
    static var settingsTab: String {
        get { d.string(forKey: "settingsTab") ?? "general" }
        set { d.set(newValue, forKey: "settingsTab") }
    }

    /// Notes: the comment tool stays on after each note, for a run of them.
    static var notesStayInCommentMode: Bool {
        get { d.bool(forKey: "notesStayInCommentMode") }
        set { d.set(newValue, forKey: "notesStayInCommentMode") }
    }

    static var panelWidth: CGFloat {
        get { (d.object(forKey: "panelWidth") as? Double).map { CGFloat($0) } ?? 320 }
        set { d.set(Double(newValue), forKey: "panelWidth") }
    }

    static var sidebarDocked: Bool {
        get { d.object(forKey: "sidebarDocked") as? Bool ?? true }
        set { d.set(newValue, forKey: "sidebarDocked") }
    }

    /// Legacy top-bar dock flag, read when migrating older preferences. The unified Only tab bar
    /// layout never docks a sidebar, so this is not an independent rendering choice anymore.
    static var topBarSidebarDocked: Bool {
        get { d.object(forKey: "topBarSidebarDocked") as? Bool ?? false }
        set { d.set(newValue, forKey: "topBarSidebarDocked") }
    }

    static var sidebarWidth: CGFloat {
        get { (d.object(forKey: "sidebarWidth") as? Double).map { CGFloat($0) } ?? 260 }
        set { d.set(Double(newValue), forKey: "sidebarWidth") }
    }

    /// The master switch plus the independently selected elements and their last configuration.
    static var liquidGlassConfiguration: LiquidGlassConfiguration {
        get { LiquidGlassConfiguration.stored(d) }
        set { newValue.store(in: d) }
    }

    /// On by default. Settings shows it only on a PROLED MacBook.
    static var proledBottomCorners: Bool {
        get { d.object(forKey: "proledBottomCorners") as? Bool ?? true }
        set { d.set(newValue, forKey: "proledBottomCorners") }
    }

    /// On by default: asking sites not to sell or share your data costs nothing.
    static var globalPrivacyControl: Bool {
        get { d.object(forKey: "globalPrivacyControl") as? Bool ?? true }
        set { d.set(newValue, forKey: "globalPrivacyControl") }
    }

    /// On by default. Sites on your own network are never asked about.
    static var asksBeforeHTTP: Bool {
        get { d.object(forKey: "asksBeforeHTTP") as? Bool ?? true }
        set { d.set(newValue, forKey: "asksBeforeHTTP") }
    }

    /// Off by default: the service you pick sees which sites you look up.
    static var lookupService: LookupService? {
        get { d.string(forKey: "lookupService").flatMap(LookupService.init) }
        set { d.set(newValue?.rawValue, forKey: "lookupService") }
    }

    static var protectsPrivateWindows: Bool {
        get { d.object(forKey: "protectsPrivateWindows") as? Bool ?? true }
        set { d.set(newValue, forKey: "protectsPrivateWindows") }
    }

    static var windowsShareTabs: Bool {
        get { d.bool(forKey: "windowsShareTabs") }
        set { d.set(newValue, forKey: "windowsShareTabs") }
    }
    /// Settings › Tabs & Windows: how long a tab you haven't looked at keeps its page before the
    /// page is unloaded to free memory, in minutes (`UnloadRules`); 0 is never. An hour to start.
    static var unloadAfterMinutes: Double {
        get { UnloadRules.stored(d) }
        set { UnloadRules.store(newValue, in: d) }
    }
    static var sharesPinnedTabs: Bool {
        get { d.bool(forKey: "sharesPinnedTabs") }
        set { d.set(newValue, forKey: "sharesPinnedTabs") }
    }
    /// A favourite you add shows only in the Space you added it in, rather than in all of them.
    static var keepsFavouritesToSpace: Bool {
        get { d.bool(forKey: "keepsFavouritesToSpace") }
        set { d.set(newValue, forKey: "keepsFavouritesToSpace") }
    }
    static var clearDataOnQuit: Bool {
        get { d.bool(forKey: "clearDataOnQuit") }
        set { d.set(newValue, forKey: "clearDataOnQuit") }
    }

    /// Safari web extensions installed on this Mac (1Password for Safari and the like). On in Debug builds.
    /// Experimental and off: most Safari extensions are companions to a Mac app, and that link
    /// doesn't work in Browsa. Settings › Engine has the switch.
    static var useSafariExtensions: Bool {
        get {
            // Everyone starts again with it off, once, including people who had it on.
            if !d.bool(forKey: "safariExtensionsReset1") {
                d.set(true, forKey: "safariExtensionsReset1")
                d.set(false, forKey: "useSafariExtensions")
            }
            return d.bool(forKey: "useSafariExtensions")
        }
        set { d.set(newValue, forKey: "useSafariExtensions") }
    }

    /// Settings › Advanced: how Browsa processes the mic on calls.
    static var callAudio: CallAudioTuning {
        get {
            var t = (d.data(forKey: "callAudio")).flatMap { try? JSONDecoder().decode(CallAudioTuning.self, from: $0) } ?? CallAudioTuning()
            // The spike's old switch: `defaults write <bundle id> callAudioProcessing -bool NO`.
            if d.data(forKey: "callAudio") == nil, d.object(forKey: "callAudioProcessing") as? Bool == false { t.processing = .system }
            // tools/audio-bench picks the in-page processing per run (test builds only).
            if AudioBench.isEnabled, let v = ProcessInfo.processInfo.environment["BROWSA_AUDIO_BENCH_CALL_AUDIO"], let p = CallAudioTuning.Processing(rawValue: v) { t.processing = p }
            // The in-page script is retired from Settings: calls get the Browsa Audio Engine (inside WebKit) or Apple's
            // processing. Only the test bench can still pick it.
            if !(AudioBench.isEnabled && ProcessInfo.processInfo.environment["BROWSA_AUDIO_BENCH_CALL_AUDIO"] != nil) { t.processing = .system }
            return t
        }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "callAudio") }
    }

    /// Inspect Element in the page's context menu. On in Debug builds.
    static var developerTools: Bool {
        get {
            #if DEBUG
            d.object(forKey: "developerTools") as? Bool ?? true
            #else
            d.bool(forKey: "developerTools")
            #endif
        }
        set { d.set(newValue, forKey: "developerTools") }
    }

    /// Reader text size, shared by every article.
    static var readerScale: Double {
        get { d.object(forKey: "readerScale") as? Double ?? 1 }
        set { d.set(newValue, forKey: "readerScale") }
    }

    // MARK: Accessibility

    /// The zoom of sites you haven't zoomed yourself.
    static var defaultZoom: Double {
        get { d.object(forKey: "defaultZoom") as? Double ?? 1 }
        set { d.set(newValue, forKey: "defaultZoom") }
    }

    /// Less motion in Browsa, on top of what macOS asks for.
    static var reducesMotion: Bool { d.bool(forKey: "reducesMotion") }

    static var pageAccessibility: PageAccessibility {
        get {
            PageAccessibility(smallestText: d.integer(forKey: "smallestText"), underlinesLinks: d.bool(forKey: "underlinesLinks"),
                              outlinesFocus: d.bool(forKey: "outlinesFocus"), tabReachesLinks: d.bool(forKey: "tabReachesLinks"),
                              reducesMotion: reducesMotion)
        }
        set {
            d.set(newValue.smallestText, forKey: "smallestText")
            d.set(newValue.underlinesLinks, forKey: "underlinesLinks")
            d.set(newValue.outlinesFocus, forKey: "outlinesFocus")
            d.set(newValue.tabReachesLinks, forKey: "tabReachesLinks")
            d.set(newValue.reducesMotion, forKey: "reducesMotion")
        }
    }

    /// Page zoom per site, like Safari remembers it.
    static func zoom(for host: String) -> Double {
        (d.dictionary(forKey: "siteZoom")?[host] as? Double) ?? defaultZoom
    }

    static func setZoom(_ zoom: Double, for host: String) {
        var all = d.dictionary(forKey: "siteZoom") ?? [:]
        all[host] = abs(zoom - defaultZoom) < 0.01 ? nil : zoom
        d.set(all, forKey: "siteZoom")
    }
}

// MARK: - Right panel

extension Browser {
    /// The tool showing in the right-hand panel, by `Tool.id`, for this space.
    var panel: String? {
        get {
            _ = panelChanges
            return panels[selectedSpaceID]
        }
        set {
            panels[selectedSpaceID] = newValue
            panelChanges &+= 1
            if let newValue { Preferences.lastPanelTool = newValue }
        }
    }

    /// ⌥⌘S: shows the tool this window last had (Notes the first time), or hides the panel.
    func togglePanel() {
        withAnimation(Motion.dock) {
            // The last tool may have been turned off since.
            let tools = library.workbench.panelTools
            panel = panel == nil ? (tools.first { $0.id == Preferences.lastPanelTool } ?? tools.first)?.id ?? "downloads" : nil
        }
    }

    /// Opens a tool in the panel, or hides the panel if that tool is already showing.
    func showPanel(_ id: String, toggles: Bool = false) {
        withAnimation(Motion.dock) { panel = toggles && panel == id ? nil : id }
    }

    /// Radar is off on new installs; asking for it here is also consent to turn it on.
    func openRadar() {
        if !library.workbench.isEnabled("radar") { library.workbench.setEnabled("radar", true) }
        showPanel("radar")
    }

    /// A horizontal two-finger swipe in the panel moves through the visible tools in rail order.
    func selectAdjacentPanelTool(_ delta: Int) {
        guard let id = Workbench.adjacentPanelToolID(in: library.workbench.panelTools, currentID: panel, delta: delta) else { return }
        showPanel(id)
    }

    /// Sets the panel a space opens with, without touching the space on screen.
    func setPanel(_ id: String, for space: Space, ifUnset: Bool) {
        if ifUnset, panels[space.id] != nil { return }
        panels[space.id] = id
    }

    /// An agent is waiting on you: bring up the Agents panel here, without taking the keyboard.
    func showAgentsPanel() {
        if panel != "agents" { showPanel("agents") }
    }
}

extension TabOffloadStatus {
    var offloadHelp: String {
        switch self {
        case .ready:
            return String(localized: "Frees this tab’s CPU and memory. It stays in the sidebar and reloads when you open it.")
        case .alreadyOffloaded:
            return String(localized: "There’s no loaded page to offload.")
        case .onScreen:
            return "Switch to another tab first; an on-screen tab would load straight back."
        case .pictureInPicture:
            return String(localized: "Bring this tab’s video back before offloading it.")
        case .otherEngine:
            return String(localized: "This tab uses another engine and stays loaded.")
        case .busy:
            return String(localized: "This tab is in a call, playing audio, or has unsaved input.")
        }
    }
}

extension Preferences {
    static var lastPanelTool: String {
        get { UserDefaults.standard.string(forKey: "lastPanelTool") ?? "notes" }
        set { UserDefaults.standard.set(newValue, forKey: "lastPanelTool") }
    }
}

/// A button on a toast.
struct ToastAction: Identifiable {
    let id = UUID()
    let title: String
    let run: @MainActor () -> Void
}
