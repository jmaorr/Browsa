import SwiftUI
import BrowserCore
import Suggest

/// Inner display. With the system's vertical bar beside the page there's room for a docked
/// sidebar; in portrait the system has no vertical bar, and the page gets the whole width.
/// An iPad has no vertical bar at all, so it goes by the shape of its window.
struct UnfoldedLayout: View {
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge
    @Environment(\.gutterIsOff) private var gutterIsOff
    @State private var isLandscape = false

    private var isWide: Bool {
        verticalBarEdge != nil || ((gutterIsOff || UIDevice.current.userInterfaceIdiom == .pad) && isLandscape)
    }

    var body: some View {
        Group {
            if isWide { UnfoldedWideLayout() } else { UnfoldedPortraitLayout() }
        }
        // The whole screen, keyboard included: without it, typing in portrait would look like landscape and swap
        // the layout under you.
        .background {
            Color.clear
                .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { isLandscape = $0 }
                .ignoresSafeArea()
        }
        // Rotating swaps layouts outright, for the same reason PostureReader does.
        .transaction(value: isWide) { t in
            t.animation = nil
            t.disablesAnimations = true
        }
    }
}

/// Inner display, wide: Arc-style collapsible sidebar + full-bleed web content.
/// The Duo's system vertical bar carries the same two groups as on the outer display (back,
/// forward and page menu up top; new tab and the sidebar button, in the tabs slot, at the bottom).
/// An iPad has no vertical bar, so they go in `NoGutterBar` at the bottom of the page.
struct UnfoldedWideLayout: View {
    @Environment(BrowserState.self) private var browser
    @Environment(\.duoToolbarVerticalEdge) private var verticalBarEdge
    @Environment(\.gutterIsOff) private var gutterIsOff

    /// Put the sidebar on the edge opposite the system vertical bar so they never stack.
    private var sidebarEdge: HorizontalEdge { verticalBarEdge == .leading ? .trailing : .leading }
    @AppStorage(SidebarWidth.key) private var chosenWidth = Double(SidebarWidth.standard)
    /// The width under your finger, while you drag the sidebar's edge.
    @State private var draggedWidth: CGFloat?
    @State private var layoutWidth: CGFloat = 0
    /// The status bar alone, for the page when the docked sidebar sits under the window's controls.
    @State private var statusInset: CGFloat = 0
    @State private var topInset: CGFloat = 0
    @State private var bottomInset: CGFloat = 0

    var body: some View {
        let space = browser.currentSpace
        let sidebarWidth = draggedWidth ?? fit(chosenWidth)
        NavigationStack {
            SidebarContainer(isDocked: space.isSidebarOpen, edge: sidebarEdge, width: sidebarWidth,
                             tint: SpacePalette.color(for: space),
                             pageFill: browser.currentTab?.pageBackground.map { Color(cgColor: $0) } ?? Color(.systemBackground)) {
                // Clears the status bar or an iPad window's controls.
                SidebarView(showsAddress: verticalBarEdge != nil).padding(.top, verticalBarEdge == nil ? topInset : 0)
            } content: {
                // One view for both layouts. In an `if` for each, the page was taken out and put back when a site
                // changed the layout, and went blank for a moment.
                WebContentView(topObscuredInset: pageTop, bottomObscuredInset: pageBottom)
            }
            .overlay(alignment: sidebarEdge == .leading ? .leading : .trailing) {
                if space.isSidebarOpen {
                    SidebarResizeHandle(isSidebarOpen: true, width: sidebarWidth, edge: sidebarEdge, fit: fit) { draggedWidth = $0 } onEnd: {
                        chosenWidth = $0
                        draggedWidth = nil
                    }
                    // Centred on the sidebar's margin, just short of the page.
                    .padding(sidebarEdge == .leading ? .leading : .trailing, sidebarWidth - SidebarResizeHandle.thickness / 2 - 6)
                    .transition(.opacity)
                }
            }
            // The keyboard goes over the page without resizing it. WebKit scrolls the field into view.
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .overlay(alignment: .bottom) {
                if verticalBarEdge == nil {
                    // Across the page, beside the sidebar when it's docked.
                    NoGutterBar(bottomInset: bottomInset) { toggleSidebar() }
                        .padding(.leading, space.isSidebarOpen ? sidebarWidth : 0)
                } else if !space.isSidebarOpen {
                    // The sidebar holds the address; with it hidden, the same capsule as the outer display.
                    BottomBar().frame(maxWidth: 480).hiddenWhileKeyboardIsUp().transition(.opacity)
                }
            }
            .toolbar { if verticalBarEdge != nil { verticalBar } }
            .toolbar(verticalBarEdge == nil ? .hidden : .automatic, for: .navigationBar)
            // The page's colour runs under the system's bars. Docked beside the Duo's vertical bar, the card runs on
            // under the bar, so the bar's buttons and status items still take the page's light or dark.
            .pageColoredSurroundings(browser.currentTab, isEnabled: !space.isSidebarOpen || verticalBarEdge != nil)
            .toolbarTitleDisplayMode(.inline)
            .duoVerticalBarPrefersOurItems()
            .duoVerticalBar(isOff: gutterIsOff)
            // "Show All Tabs" (⇧⌘\\) means the sidebar here, not the grid.
            .onChange(of: browser.isTabSwitcherPresented) { _, wanted in
                guard wanted else { return }
                browser.isTabSwitcherPresented = false
                toggleSidebar()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { layoutWidth = $0 }
        // Measured outside the stack, whose bar counts as safe area until it has finished hiding.
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { statusInset = $0 }
        .onGeometryChange(for: CGFloat.self) { BarMetrics.topCornerInset($0) } action: { topInset = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
        .background {
            // Hardware keyboard: Cmd-S toggles the sidebar, like Arc.
            Button("") { toggleSidebar() }.keyboardShortcut("s", modifiers: .command).hidden()
        }
    }

    private var pageTop: CGFloat {
        guard verticalBarEdge == nil else { return 0 }
        // Docked, the page already starts below the ring round it.
        let isDocked = browser.currentSpace.isSidebarOpen
        return DuoLayout.shared.pageTop(isDocked ? max(0, statusInset - SidebarContainer<EmptyView, EmptyView>.gap) : topInset)
    }

    private var pageBottom: CGFloat {
        verticalBarEdge != nil && browser.currentSpace.isSidebarOpen ? BarMetrics.dockedPageInset : BarMetrics.underCapsuleInset
    }

    /// At most half the window, so the page always has the other half.
    private func fit(_ width: CGFloat) -> CGFloat { SidebarWidth.fitted(width, in: layoutWidth, share: 0.5) }

    private func toggleSidebar() {
        let space = browser.currentSpace
        withAnimation(Motion.spring) { space.isSidebarOpen.toggle() }
        browser.scheduleSave()
    }

    /// Same vertical bar as the outer display, so the controls don't move when you fold:
    /// back, forward and the page menu at the top; new tab and tabs at the bottom. Here the
    /// tabs slot is the sidebar button, because the sidebar is the tab list. Tabs are always
    /// in the same place, whichever way the phone is.
    @ToolbarContentBuilder private var verticalBar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) { HistoryButton(forward: false) }.duoPinnedToVerticalBar()
        ToolbarItem(placement: .topBarTrailing) { HistoryButton(forward: true) }.duoPinnedToVerticalBar()
        ToolbarItem(placement: .topBarTrailing) { PageMenu() }.duoPinnedToVerticalBar()
        if browser.downloads.isIndicatorVisible {
            ToolbarItem(placement: .topBarTrailing) { DownloadProgressButton() }.duoPinnedToVerticalBar()
        }
        // Bottom-bar items land at the far end of the vertical bar.
        ToolbarItem(placement: .bottomBar) { NewTabButton() }
        .duoPinnedToVerticalBar()
        // Its own glass, apart from the plus.
        ToolbarSpacer(.fixed, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
            SidebarButton { toggleSidebar() }
                .sensoryFeedback(.selection, trigger: browser.currentSpace.isSidebarOpen)
        }.duoPinnedToVerticalBar()
    }
}

/// Shows or hides the sidebar, which is the tab list here. Hold it for your recent tabs.
struct SidebarButton: View {
    var action: () -> Void

    var body: some View {
        Menu {
            RecentTabsMenu()
        } label: {
            Label("Toggle Sidebar", systemImage: "sidebar.leading")
        } primaryAction: {
            action()
        }
    }
}

struct FavoriteToggle: View {
    @Environment(BrowserState.self) private var browser
    let url: URL
    let title: String

    var body: some View {
        let isFav = browser.isFavorite(url)
        Button(isFav ? "Remove Favourite" : "Add Favourite", systemImage: isFav ? "star.fill" : "star") {
            if isFav, let fav = browser.favorites.first(where: { URLNormalizer.key(for: $0.url) == URLNormalizer.key(for: url) }) {
                browser.removeFavorite(fav)
            } else {
                browser.addFavorite(url: url, title: title)
            }
        }
        .sensoryFeedback(.success, trigger: isFav)
    }
}
