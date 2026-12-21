import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine
import Suggest

extension Browser {
    /// Matches the visible trailing gap to the leading inset in a docked full Single or Multiple sidebar.
    /// The split divider occupies PageCard.inset beyond the sidebar column; undocked sidebars keep
    /// symmetric padding, and the compact rail keeps its own geometry.
    func sidebarTrailingInset(leading: CGFloat) -> CGFloat {
        guard displayedTabLayout == .sidebar,
              isSidebarDocked,
              displayedTabDensity != .compact else { return leading }
        return max(0, leading - PageCard.inset)
    }
}

/// Arc-style sidebar: navigation, address, favourites, then the current space's pinned and today
/// tabs, and the space switcher at the bottom.
struct Sidebar: View {
    @Environment(Browser.self) private var browser
    /// Floating over the page (undocked), rather than beside it.
    var isFloating = false
    @State private var dragging = SidebarDragging()
    /// Only active while a compact space switch is moving; resting badges keep their overhang.
    @State private var spaceSwitchClip = false
    @State private var hasPresentedSpace = false

    var body: some View {
        Group {
            // Compact mode's sidebar is the narrow icon rail, docked or peeking: with the rail
            // hidden, the left edge slides the same rail back out over the page, never the full
            // sidebar (which read as compact mode breaking).
            if browser.displayedTabDensity == .compact {
                CompactSidebarRail()
                    // The split view's divider (PageCard.inset wide) paints in the rail's colour
                    // just right of the rail's column, so the strip you see is wider than the
                    // column; a leading pad of the same width centres the icons in the visible
                    // strip, with equal room on both sides. Floating over the page there is no
                    // divider, so no pad.
                    .padding(.leading, isFloating ? 0 : PageCard.inset)
                    // A stable modifier, not a conditional view: changing its parameter must not
                    // reset the old list's removal transition or an active drag.
                    .clipShape(SpaceSwitchColumnClip(active: spaceSwitchClip && !Motion.reduced))
                    .transition(.identity)
            } else {
                fullSidebar
                    .transition(.identity)
            }
        }
        // The same layout value and timing as the window chrome and page. Explicit identity
        // transitions keep the outgoing rail/full sidebar from crossfading over its replacement.
        .animation(Motion.dock, value: browser.displayedLayout)
        .background { SpaceSwipeArea { browser.selectAdjacentSpace($0) } }
        .overlay(alignment: .topLeading) { LiftedTabRow() }
        // Inside the named space (before the coordinateSpace modifier), so the frame resolves in it.
        .onGeometryChange(for: CGSize.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)).size } action: { dragging.containerSize = $0 }
        .coordinateSpace(.named(SidebarDragging.coordinateSpace))
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { dragging.originInWindow = $0 }
        .environment(dragging)
        .task(id: browser.selectedSpaceID) {
            // The first presentation is not a switch and must not clip the resting rail.
            if !hasPresentedSpace {
                hasPresentedSpace = true
                return
            }
            guard browser.displayedTabDensity == .compact, !Motion.reduced else {
                spaceSwitchClip = false
                return
            }
            // Cover Motion.spring plus the capped 8×35ms cascade delay. Keying by space ID
            // cancels the previous timer, so rapid switches cannot clear the new clip early.
            spaceSwitchClip = true
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            spaceSwitchClip = false
        }
        .onDisappear {
            spaceSwitchClip = false
            hasPresentedSpace = false
        }
        #if SPIKE
        .onAppear { SidebarDragging.latest = dragging }
        #endif
    }

    /// The full sidebar: navigation, address, favourites, the space's tabs, tools.
    private var fullSidebar: some View {
        VStack(spacing: 10) {
            // Multiple puts navigation, window buttons and the address in CompactTopBar. Do not
            // duplicate them in the full sidebar below it; Single keeps the original top row.
            if !browser.displayedShowsTopControlsBar {
                topRow
                    .introArrival(0)
                    .transition(.identity)
            }
            // With the floating address bar on, the capsule over the page carries the address
            // (and the top row's back/forward/reload move into it), so the pill steps aside.
            if !browser.displayedUsesFloatingAddressBar && !browser.displayedShowsTopControlsBar {
                AddressPill()
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                    .introArrival(1)
                    .transition(.identity)
            }
            FavoritesGrid()
                .padding(.leading, 10)
                .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                // The window-level bar sits directly above this column in Multiple. Give the
                // first visible icon row twice the page card's top inset; Single keeps its own rows.
                .padding(.top, browser.displayedShowsTopControlsBar && !browser.sortedFavorites.isEmpty ? PageCard.inset * 2 : 0)
                .introArrival(2)
            SpaceTabs()
                .introArrival(3)
            // Keep the agent/tool/card/footer cluster compact. The flexible tab list above absorbs the
            // difference, so this tightens only the bottom controls, not the favourites/tab rhythm.
            VStack(spacing: 6) {
                AgentDrivingPill()
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                ToolSections()
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                    .introArrival(4)
                NowPlaying()
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                SidebarCardSlot()
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                bottomRow
                    .padding(.leading, 10)
                    .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
                    .padding(.bottom, 8)
                    .introArrival(5)
            }
        }
        // Keep the full layout at a stable readable width while the split column reveals it.
        // This prevents the grid and native top row from being squeezed through zero during a
        // density change; the column wrapper clips the overflow as its live width grows.
        .frame(width: max(browser.effectiveSidebarWidth, Sidebar.minimumWidth), alignment: .leading)
    }

    /// As narrow as the sidebar goes: the top row's own width (window buttons, five 28 pt buttons, spacing and
    /// 12 pt edges). Any narrower and the row overflows, which shoved the window buttons off their spot.
    static let minimumWidth: CGFloat = 12 + WindowButtons.width + 5 * 28 + 6 * 2 + 12

    /// Room for the traffic lights and the sidebar button on the left; back, forward and reload at
    /// the right edge, like Arc.
    private var topRow: some View {
        HStack(spacing: 2) {
            // The window's buttons are part of the sidebar, so they come and go with it, docked or
            // floating. In full screen they're here too, as well as dropping down with the menu bar.
            // Under Only tab bar's window-level bar, though, the bar carries them — so this row
            // leaves them out rather than showing a second set.
            if !browser.displayedShowsTopTabBar {
                WindowButtons(isFullScreen: browser.isFullScreen)
                    .frame(width: WindowButtons.width, height: 28)
            }
            SidebarIconButton(symbol: "sidebar.left", help: Shortcuts.shared.help(browser.isSidebarDocked ? "Hide Sidebar" : "Keep Sidebar Open", .sidebar)) {
                browser.toggleSidebar()
            }
            // With the floating address bar on, these live in the capsule over the page instead —
            // never two sets of the same buttons.
            if !browser.displayedUsesFloatingAddressBar {
                Group {
                    Spacer(minLength: 0)
                    SidebarIconButton(symbol: "chevron.left", help: Shortcuts.shared.help("Back", .back), enabled: browser.currentTab?.canGoBack == true) { browser.goBack() }
                    SidebarIconButton(symbol: "chevron.right", help: Shortcuts.shared.help("Forward", .forward), enabled: browser.currentTab?.canGoForward == true) { browser.goForward() }
                    if browser.currentTab?.isLoading == true {
                        SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help("Stop", .stop)) { browser.stopLoading() }
                    } else {
                        SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help("Reload", .reload), enabled: browser.currentTab?.url != nil) { browser.reload() }
                    }
                }
                .transition(.identity)
            }
        }
        // If it's ever squeezed, the window buttons stay put and the far end gives way.
        .frame(maxWidth: .infinity, alignment: .leading)
        // A little more room from the window's top and side edges than a title bar gives, like
        // other Mac apps with a sidebar. Floating, the card's 6 pt inset makes up part of it, so the
        // buttons sit in the same place docked or floating.
        .padding(.horizontal, isFloating ? 6 : 12)
        .frame(height: 28)
        .padding(.top, isFloating ? 1 : 7)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    private var bottomRow: some View {
        HStack(spacing: 4) {
            DownloadsButton()
            Spacer(minLength: 0)
            SpaceSwitcher()
            Spacer(minLength: 0)
            SidebarToolsMenu()
        }
        .frame(height: 30)
    }
}

/// Clips only while a compact space switch is moving. The inactive path is deliberately huge:
/// it leaves the rail's frame, resting badge overhang, and hit-testing untouched.
private struct SpaceSwitchColumnClip: Shape {
    let active: Bool

    func path(in rect: CGRect) -> Path {
        guard active else {
            return Path(CGRect(x: rect.minX - 10_000, y: rect.minY - 10_000,
                               width: rect.width + 20_000, height: rect.height + 20_000))
        }
        return Path(rect)
    }
}

/// Compact mode's sidebar: a narrow icon rail below the window-level controls bar, which carries
/// the window's traffic lights. Favicons stack vertically (pinned, then Today), with New Tab at
/// the top and spaces, downloads and tools at the bottom. A tab's title and address live in the
/// tooltip and hover preview; right-click still gives the full tab menu, and dragging rearranges
/// the list exactly as in the full sidebar. A pinned folder opens the full sidebar on click. Dragging
/// the expanded sidebar past its minimum width snaps to this rail; Settings chooses expanded rows
/// again. While hidden, the left edge peeks the same rail back over the page.
struct CompactSidebarRail: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    private var space: Space { browser.currentSpace }
    @State private var scroll = ScrollPosition()
    @State private var listFrame: CGRect = .zero
    @State private var offset: CGFloat = 0
    @State private var maxOffset: CGFloat = 0

    /// One entry per row the rail shows, in the order the shared drag targeting counts them.
    /// The id is computed where the slot is built (on the main actor): BrowserTab is @MainActor,
    /// so its id can't be read from this enum's own getter.
    private enum RailSlot: Identifiable {
        case tab(id: String, tab: BrowserTab, collapsed: Bool)
        case folder(id: String, row: PinnedRow)
        case gap

        var id: String {
            switch self {
            case .tab(let id, _, _), .folder(let id, _): return id
            case .gap: return "gap"
            }
        }
    }

    private var todayTabs: [BrowserTab] { browser.todayRows(in: space) }

    /// The pinned rows as laid out while a drag is under way: the lifted icon folded away and a
    /// sunken gap where it would land, counted among the other rows exactly as the full sidebar
    /// does, so a drop commits to the same place the gap shows.
    private var pinnedSlots: [RailSlot] {
        let tabs = Dictionary(space.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func slot(_ row: PinnedRow, collapsed: Bool = false) -> RailSlot? {
            if row.isFolder { return .folder(id: "folder-\(row.id)", row: row) }
            return tabs[row.id].map { .tab(id: "tab-\($0.id)", tab: $0, collapsed: collapsed) }
        }
        let lifted = dragging.liftedID
        var slots = browser.pinnedRows(in: space, hiding: lifted).compactMap { slot($0) }
        if case .pinned(let i, _)? = dragging.target {
            slots.insert(.gap, at: min(i, slots.count))
        }
        let all = browser.pinnedRows(in: space)
        if let lifted, let i = all.firstIndex(where: { $0.id == lifted }), let s = slot(all[i], collapsed: true) {
            slots.insert(s, at: min(i, slots.count))
        }
        return slots
    }

    private func todaySlots(_ tabs: [BrowserTab]) -> [RailSlot] {
        var slots = tabs.filter { !dragging.isLifted($0.id) }.map { RailSlot.tab(id: "tab-\($0.id)", tab: $0, collapsed: false) }
        if let target = dragging.target, target.isToday {
            slots.insert(.gap, at: min(target.index, slots.count))
        }
        if let i = tabs.firstIndex(where: { dragging.isLifted($0.id) }) {
            slots.insert(.tab(id: "tab-\(tabs[i].id)", tab: tabs[i], collapsed: true), at: min(i, slots.count))
        }
        return slots
    }

    /// New rail icons come in from the rail's width away, as the old list leaves by the same
    /// amount, so a space switch reads as one sideways slide rather than a snap.
    private var slideDistance: CGFloat { listFrame.width > 0 ? listFrame.width : TabDensity.compactRailWidth }

    var body: some View {
        let pinned = pinnedSlots
        let today = todaySlots(todayTabs)
        VStack(spacing: 4) {
            // With no pinned tabs the New Tab button is the pin-drop zone (above its middle a
            // drop pins, below it joins Today), so the list keeps no dead space under the +.
            railButton("plus", help: Shortcuts.shared.help("New Tab", .newTab)) { browser.showCommandBar(.newTab) }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    if space.pinned.isEmpty { dragging.newTabFrame = $0 }
                }
            ZStack {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(Array(pinned.enumerated()), id: \.element.id) { i, slot in
                            railSlot(slot)
                                .spaceCascade(index: i, distance: slideDistance, spaceSwitch: browser.lastSpaceSwitch)
                        }
                        // The section break does the New Tab row's job in drag targeting: above its
                        // middle a drop pins, below it joins Today. Only present when there are
                        // pinned tabs — with none, the + button above is the zone instead.
                        if !space.pinned.isEmpty {
                            Divider()
                                .opacity(todayTabs.isEmpty ? 0 : 1)
                                .padding(.vertical, 2)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                                    dragging.newTabFrame = $0
                                }
                        }
                        ForEach(Array(today.enumerated()), id: \.element.id) { i, slot in
                            railSlot(slot)
                                .spaceCascade(index: i + pinned.count + 1, distance: slideDistance, spaceSwitch: browser.lastSpaceSwitch)
                        }
                    }
                    .padding(.top, 8).padding(.bottom, 4)
                    // Horizontal room for the hover close badge, which overhangs the tile's
                    // top-right corner: the scroll view shrink-wraps its content's width, so the
                    // padding widens its frame symmetrically and the rows stay centred where they
                    // were, while the badge's overhang lands inside the frame instead of being
                    // clipped at the row's edge.
                    .padding(.horizontal, 8)
                }
                .scrollPosition($scroll)
                .onScrollGeometryChange(for: [CGFloat].self) { g in
                    [g.contentOffset.y, max(0, g.contentSize.height - g.containerSize.height)]
                } action: { _, v in offset = v[0]; maxOffset = v[1] }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    listFrame = $0
                    // Rows compare their own tops against this to tuck the hover badge flush when
                    // the scroll clip would otherwise slice it.
                    dragging.railListTop = $0.minY
                }
                .id(space.id)
                .transition(.spaceListChange)
            }
            // However the space changes (a swipe, a key, a click), the old rail slides out as the
            // new one slides in. Swipes and keys change it outside any animation, so the old list
            // used to vanish.
            .animation(Motion.spring, value: space.id)
            // Keep the list flexible so a long space scrolls instead of pushing the bottom controls
            // out of the rail, while a short space leaves the controls at the bottom.
            .frame(maxHeight: .infinity)
            // A scroll-frame safety clip contains a mistimed switch; the compact branch adds the
            // column clip only while movement is under way.
            .clipped()
            // Net-zero vertical padding stays outside the clip so the first row's hover close
            // badge keeps the top overhang room this strip was added to protect.
            .padding(.top, -4).padding(.bottom, 4)
            // Dragging near the top or bottom edge scrolls the rail, so any slot can be reached.
            .task(id: dragging.lift != nil) {
                guard dragging.lift != nil else { return }
                while !Task.isCancelled {
                    let speed = dragging.autoscrollSpeed(in: listFrame)
                    if speed != 0, maxOffset > 0 {
                        let next = min(max(offset + speed, 0), maxOffset)
                        if next != offset {
                            scroll.scrollTo(y: next)
                            dragging.retarget?()
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            Spacer(minLength: 0)
            // The full sidebar's bottom row, in rail form: spaces to switch between (and drop tabs
            // onto), downloads, and the tools menu. Nothing the full sidebar carries is missing.
            // Give the distinct bottom task groups more air without changing the space icons' internal rhythm.
            VStack(spacing: 8) {
                RailSpaceSwitcher()
                DownloadsButton()
                SidebarToolsMenu(size: 26)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 14)
        // Cap the rail's artwork at the column width so icons don't stretch across the temporary
        // empty column while the column animates wider. At rest the column is exactly this width,
        // so the cap is inert; the leading pad in Sidebar.body then matches the divider's width,
        // giving equal room on both sides of the visible strip.
        .frame(maxWidth: TabDensity.compactRailWidth, maxHeight: .infinity)
        .onAppear {
            // Frames the full sidebar reported for rows and the favourites grid don't exist in
            // the rail; drop them so drag targeting counts only what shows. The rail's own space
            // dots report their frames, and the full sidebar reports its own afresh on layout.
            let visible = Set(browser.pinnedRows(in: space).map(\.id)).union(todayTabs.map(\.id))
            dragging.rowFrames = dragging.rowFrames.filter { visible.contains($0.key) }
            dragging.favouritesFrame = .zero
            dragging.tileFrames = [:]
        }
    }

    @ViewBuilder private func railSlot(_ slot: RailSlot) -> some View {
        switch slot {
        case .tab(_, let tab, let collapsed):
            DraggableRailRow(tab: tab, space: space, collapsed: collapsed)
        case .folder(_, let row):
            folderIcon(row)
        case .gap:
            gap()
        }
    }

    /// A pinned folder's icon in the rail. Dropping a dragged icon on it files the tab inside,
    /// as dropping on the folder's line does in the full sidebar; clicking opens the full sidebar,
    /// where the folder's rename, collapse and live-feed controls live.
    private func folderIcon(_ row: PinnedRow) -> some View {
        let folder = PinnedOutline.folder(row.id, in: space.pinnedTree)
        return Image(systemName: "folder")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 26)
            .contentShape(.rect)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                dragging.rowFrames[row.id] = $0
            }
            .onTapGesture { browser.tabDensity = .comfortable }
            .help(folder.map { "\($0.name) — click for the full sidebar" } ?? "Folder")
    }

    /// The sunken slot a drag opens where the icon would land; the lifted row glides into it.
    private func gap() -> some View {
        SunkenSlot(cornerRadius: 9, active: true)
            .frame(width: browser.displayedTabDensity.rowHeight, height: browser.displayedTabDensity.rowHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                dragging.gapFrame = $0
                // The first pin lands where the full sidebar's drop zone stands in for it.
                if browser.pinnedRows(in: space, hiding: dragging.liftedID).isEmpty {
                    dragging.pinZoneFrame = $0
                }
            }
    }

    @State private var plusHovering = false

    private func railButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .background(plusHovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { plusHovering = $0 }
        .help(help)
    }

}

/// A rail icon that can be picked up and dragged around the list: the same gesture, frame
/// reporting and fold-away as the full sidebar's rows, so the shared drag session targets and
/// commits exactly as it does there.
private struct DraggableRailRow: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    let tab: BrowserTab
    let space: Space
    /// Being dragged: folded to nothing, but kept so its gesture lives on.
    let collapsed: Bool
    @GestureState private var held = false

    var body: some View {
        let row = CompactTabRow(tab: tab, selected: browser.rowTabs(tab).contains { $0.id == browser.selectedTabID(in: space) })
            .frame(width: TabDensity.compactRailWidth - 8)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                if !collapsed { dragging.rowFrames[tab.id] = $0 }
            }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragging.coordinateSpace))
                .updating($held) { _, held, _ in held = true }
                .onChanged { dragging.changed(tab, $0, in: space, browser: browser) }
                .onEnded { _ in dragging.ended(tab, in: space, browser: browser) })
            // A drag the system cancels (no onEnded) still puts the tab down.
            .onChange(of: held) { _, now in
                if !now, dragging.isLifted(tab.id) { dragging.ended(tab, in: space, browser: browser) }
            }
            .frame(height: collapsed ? 0 : nil, alignment: .top)
            .opacity(collapsed ? 0 : 1)
        // Only the folded-away row is clipped: a live row lets its hover close button cross the
        // tile's top edge into the gap above.
        Group {
            if collapsed { row.clipped() } else {
                // Hit-testing clips at every ancestor's frame (see CompactTabRow's body), so the
                // live row's frame is expanded by the badge's overhang on the top and trailing
                // edges too; the negative padding hands the room back to the layout, leaving the
                // rail's pitch, the tile's position and the reported drag frames unchanged.
                row
                    .frame(width: TabDensity.compactRailWidth - 8 + CompactTabRow.badgeOverhang,
                           height: TabDensity.compact.rowHeight + CompactTabRow.badgeOverhang,
                           alignment: .bottomLeading)
                    .padding(.top, -CompactTabRow.badgeOverhang)
                    .padding(.trailing, -CompactTabRow.badgeOverhang)
            }
        }
        // Cancels the stack's spacing, so the folded row takes no room at all.
        .padding(.bottom, collapsed ? -6 : 0)
    }
}

/// Small borderless icon button for the sidebar's top and bottom rows.
struct SidebarIconButton: View {
    let symbol: String
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .background(hovering && enabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .secondary : .quaternary)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
    }
}

// MARK: - Extensions

/// A button per extension with a toolbar action. Clicking runs the action; a popup opens under the button.
// MARK: - Address

/// Copy Link with the same compact hover tile as the adjacent extensions menu.
struct CopyLinkButton: View {
    @Environment(Browser.self) private var browser
    @State private var hovering = false

    var body: some View {
        Button { browser.copyCurrentLink() } label: {
            Image(systemName: "link")
                .font(.system(size: 13))
                .frame(width: 24, height: 24)
                .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(Shortcuts.shared.help("Copy Link", .copyLink))
    }
}

/// The current page's address. Clicking it opens the command bar to edit it (Cmd-L). The favicon opens
/// the site menu and pinned extensions sit at the right end. Callers can place the extensions menu
/// beside the pill instead of inside it when they want only the address itself to carry the glass.
struct AddressPill: View {
    @Environment(Browser.self) private var browser
    /// In a split pane's glass panel: a more solid fill, and Copy Link always showing.
    var inPanel = false
    /// Keep the menu inside for the sidebar and panel; the compact top bar places it alongside.
    var showsExtensionsMenu = true
    /// Internal trailing space; the compact top bar gives its trailing Copy Link more room.
    var trailingInset: CGFloat = 4
    @State private var hovering = false

    var body: some View {
        let tab = browser.currentTab
        let zoom = browser.currentZoom
        let isWelcome = Welcome.isWelcome(tab?.url) || LibraryPage.isLibrary(tab?.url)
        HStack(spacing: 8) {
            SiteMenu()
            let devServer = RadarStore.shared.server(for: tab?.url)
            if let devServer, devServer.isWorktree {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10)).foregroundStyle(.secondary)
                    .help(Text(verbatim: "Worktree of \(devServer.project), on localhost:\(devServer.port)"))
            }
            Text(Self.title(for: tab))
                .lineLimit(1)
                .help(devServer.map { Text(verbatim: "\($0.details) · localhost:\($0.port)") } ?? Text(verbatim: ""))
                .foregroundStyle(tab?.url == nil ? .secondary : .primary)
            Spacer(minLength: 0)
            if hovering || inPanel, tab?.url != nil, !isWelcome {
                CopyLinkButton()
                    .transition(.opacity)
            }
            if abs(zoom - 1) > 0.01 {
                Button("\(Int((zoom * 100).rounded()))%") { browser.zoom(0) }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("Actual Size (⌘0)")
            }
            ForEach(browser.library.pinnedExtensions) { ext in
                PinnedExtensionIcon(ext: ext, pillHovered: hovering)
            }
            if showsExtensionsMenu {
                ExtensionsMenu()
            }
        }
        .font(.system(size: 13))
        .padding(.leading, 10)
        // Match the 4pt vertical margin around the 24pt hover tiles unless a caller needs more trailing room.
        .padding(.trailing, trailingInset)
        .frame(height: 32)
        .background {
            if inPanel {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PaneControls.solidFill)
            } else if !browser.liquidGlass(for: .addressBar) {
                // With Liquid Glass on, the glass modifier below draws the pill instead of the fill.
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(hovering ? 0.09 : 0.06))
            }
        }
        .liquidGlass(browser.liquidGlass(for: .addressBar) && !inPanel, in: .rect(cornerRadius: 9, style: .continuous))
        // Keep the view present after loading ends so its eased final sweep and fade can finish.
        .overlay(alignment: .bottom) {
            ProgressLine(isLoading: tab?.isLoading == true, progress: tab?.estimatedProgress ?? 0,
                         beamHeight: 32, insideField: true)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onTapGesture { browser.showCommandBar(.editCurrent) }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(Shortcuts.shared.help("Search or enter address", .openLocation))
    }
}

extension AddressPill {
    /// The address text for a tab, shared by the inline pill and the floating bar.
    @MainActor static func title(for tab: BrowserTab?) -> String {
        if LibraryPage.isLibrary(tab?.url) { return "Library" }
        if Welcome.isWelcome(tab?.url) { return "Welcome to Browsa" }
        let devServer = RadarStore.shared.server(for: tab?.url)
        return devServer?.shortName ?? tab?.url.map(URLNormalizer.displayHost) ?? "Search or enter address"
    }
}

/// A view an extension's popup can be anchored to, for SwiftUI controls that have no NSView of their own.
@MainActor final class PopupAnchor {
    weak var view: NSView?
}

struct AnchorView: NSViewRepresentable {
    let anchor: PopupAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
}

extension Browser {
    /// Runs an extension's toolbar action on the current page; its popup opens at `anchor`.
    func runExtension(_ ext: EngineExtension, anchor: NSView?) {
        engine.performAction(extensionID: ext.id, for: currentController?.page, anchor: anchor)
    }
}

/// The site's favicon, as a button: this site's settings, then what each extension can do here. The menu is
/// AppKit's, popped up at the icon (a SwiftUI Menu draws its label image at full size).
struct SiteMenu: View {
    @Environment(Browser.self) private var browser
    @State private var anchor = PopupAnchor()

    var body: some View {
        let tab = browser.currentTab
        let page = tab.flatMap { browser.library.existingController(for: $0)?.page }
        let connection = ConnectionStatus(tab: tab, page: page)
        Button(action: showMenu) {
            HStack(spacing: 6) {
                if connection != .none { ConnectionStatusIcon(status: connection) }
                SiteIconSwap(trigger: browser.siteIconPulse) {
                    if tab?.isPrivate == true {
                        Image(systemName: "eye.slash").foregroundStyle(.secondary)
                    } else if let url = tab?.url, url.scheme == "http" || url.scheme == "https" {
                        FaviconView(url: url, size: 16)
                    } else {
                        Image(systemName: "globe").foregroundStyle(.secondary)
                    }
                }
                .frame(width: 16, height: 16)
            }
            .frame(height: 16)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(AnchorView(anchor: anchor))
        .background(SiteIconAnchor(browser: browser))
        .help(connection == .none ? "Site settings and extensions" : "\(connection.title) — site settings and certificate details")
    }

    private func showMenu() {
        guard let view = anchor.view else { return }
        let actions = MenuActions()
        let rowDelegate = SiteMenuRowDelegate()
        let menu = NSMenu()
        menu.delegate = rowDelegate
        let page = browser.currentController?.page
        let connection = ConnectionStatus(tab: browser.currentTab, page: page)
        if let url = browser.currentTab?.url, let host = url.host() {
            menu.addItem(.sectionHeader(title: URLNormalizer.displayHost(url)))
            if connection != .none {
                menu.addItem(.sectionHeader(title: connection.title))
                let details = actions.item("Certificate Details…") {
                    guard let tab = browser.currentTab,
                          let page = browser.library.existingController(for: tab)?.page,
                          let chain = page.state.certificateChain else {
                        browser.showToast("Certificate details aren’t available for this page")
                        return
                    }
                    CertificatePanelPresenter.show(chain: chain, in: browser)
                }
                details.image = NSImage(systemSymbolName: connection.symbol, accessibilityDescription: nil)
                details.isEnabled = page?.state.certificateChain != nil
                details.toolTip = details.isEnabled
                    ? "Show this site’s certificate chain and trust details."
                    : connection.detail
                menu.addItem(details)
                menu.addItem(.separator())
            }
            let zoom = NSMenuItem(title: "Zoom", action: nil, keyEquivalent: "")
            zoom.badge = NSMenuItemBadge(string: "\(Int((browser.currentZoom * 100).rounded()))%")
            zoom.view = SiteMenuBadgeRow(title: zoom.title, badge: zoom.badge?.stringValue ?? "")
            let zoomMenu = NSMenu()
            zoomMenu.addItem(actions.item("Zoom In") { browser.zoom(1) })
            zoomMenu.addItem(actions.item("Zoom Out") { browser.zoom(-1) })
            zoomMenu.addItem(actions.item("Actual Size") { browser.zoom(0) })
            zoom.submenu = zoomMenu
            menu.addItem(zoom)
            let reader = actions.item(browser.isReaderShowing ? "Hide Reader" : "Reader") { browser.toggleReader() }
            reader.keyEquivalent = "r"
            reader.keyEquivalentModifierMask = [.command, .shift]
            menu.addItem(reader)
            // The same three as View › Capture; each opens the picture in the capture editor.
            let capture = NSMenuItem(title: "Capture", action: nil, keyEquivalent: "")
            capture.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
            let captureMenu = NSMenu()
            captureMenu.addItem(actions.item("Capture Area") { browser.captureArea() })
            captureMenu.addItem(actions.item("Capture Visible Page") { browser.captureVisiblePage() })
            captureMenu.addItem(actions.item("Capture Full Page") { browser.captureFullPage() })
            capture.submenu = captureMenu
            menu.addItem(capture)
            // The one switch for this site's blockers: on YouTube it also turns the ad skipper off, since its
            // scripts skip the "don't block" sites.
            if browser.settings.blockContent {
                let item = actions.item("Block Ads and Trackers") { browser.toggleBlockingForCurrentSite() }
                item.state = browser.blockingDisabledForCurrentSite ? .off : .on
                item.toolTip = host == "youtube.com" || host.hasSuffix(".youtube.com")
                    ? "Blocks and skips YouTube ads. Turn it off here if videos misbehave."
                    : "Turn it off here if this site doesn't work properly."
                menu.addItem(item)
            }
            let media = NSMenuItem(title: "Camera and Microphone", action: nil, keyEquivalent: "")
            let current = mediaPermission(host)
            media.badge = NSMenuItemBadge(string: current == nil ? "Ask" : current! ? "Allow" : "Block")
            media.view = SiteMenuBadgeRow(title: media.title, badge: media.badge?.stringValue ?? "")
            let mediaMenu = NSMenu()
            for (title, value) in [("Ask", Bool?.none), ("Allow", Bool?.some(true)), ("Block", Bool?.some(false))] {
                let item = actions.item(title) { setMediaPermission(host, value) }
                item.state = current == value ? .on : .off
                mediaMenu.addItem(item)
            }
            media.submenu = mediaMenu
            menu.addItem(media)
            // Apps this site has opened or been stopped from opening: Ask, Always Open or Don't Open, like camera and mic.
            let isPrivate = browser.currentTab?.isPrivate == true
            for (scheme, saved) in TabController.openAppAnswers(browser.library.sitePermissions(for: host, isPrivate: isPrivate)).sorted(by: { $0.key < $1.key }) {
                let app = TabController.appName(forScheme: scheme)
                let openItem = NSMenuItem(title: "Open in \(app)", action: nil, keyEquivalent: "")
                openItem.badge = NSMenuItemBadge(string: saved ? "Always" : "Don't Open")
                openItem.view = SiteMenuBadgeRow(title: openItem.title, badge: openItem.badge?.stringValue ?? "")
                let openMenu = NSMenu()
                for (title, value) in [("Ask", Bool?.none), ("Always Open", Bool?.some(true)), ("Don't Open", Bool?.some(false))] {
                    let item = actions.item(title) {
                        TabController.setOpenAppAnswer(value, in: browser.library, host: host, scheme: scheme, isPrivate: isPrivate)
                    }
                    item.state = saved == value ? .on : .off
                    openMenu.addItem(item)
                }
                openItem.submenu = openMenu
                menu.addItem(openItem)
            }
            // Only where the page lists a feed: following it puts its new posts in the sidebar.
            if let feed = browser.currentPageFeed {
                let following = browser.library.feedFolder(feed.url, in: browser.currentSpace) != nil
                let item = actions.item(following ? "Following in Sidebar" : "Follow in Sidebar") { browser.followCurrentPage() }
                item.image = NSImage(systemSymbolName: "dot.radiowaves.up.forward", accessibilityDescription: nil)
                item.state = following ? .on : .off
                item.toolTip = "New posts from \(feed.name) appear in a folder in your sidebar."
                menu.addItem(item)
            }
            if browser.library.workbench.isEnabled("boosts"), browser.currentTab?.isPrivate != true, SiteBoost.key(for: url) != nil {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: "Boosts"))
                for style in Boost.available(for: url) {
                    let on = browser.library.boosts.contains(style.id)
                    let item = actions.item(style.name) { browser.setBoost(style, on: !on) }
                    item.state = on ? .on : .off
                    item.image = NSImage(systemSymbolName: "paintbrush.fill", accessibilityDescription: nil)
                    item.toolTip = style.summary
                    menu.addItem(item)
                }
                let own = BoostStore.shared.boost(for: url)
                if let own {
                    let item = actions.item("My Boost") {
                        BoostStore.shared.setOn(own.id, !own.isOn)
                        var updated = own
                        updated.isOn.toggle()
                        if let page { Task { await BoostStore.shared.preview(updated, on: page) } }
                    }
                    item.state = own.isOn ? .on : .off
                    item.image = NSImage(systemSymbolName: "paintbrush.pointed.fill", accessibilityDescription: nil)
                    item.toolTip = own.summary
                    menu.addItem(item)
                }
                let edit = actions.item(own == nil ? "Boost This Site…" : "Edit Boost…") { browser.showPanel("boosts") }
                edit.image = NSImage(systemSymbolName: "paintbrush.pointed", accessibilityDescription: nil)
                menu.addItem(edit)
                let zap = actions.item("Zap Something…") { ZapPicker.zapOnCurrentPage(in: browser) }
                zap.image = NSImage(systemSymbolName: "scope", accessibilityDescription: nil)
                menu.addItem(zap)
            }
        }
        let exts = browser.library.actionExtensions
        if !exts.isEmpty {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            for ext in exts {
                let state = browser.library.actionState(ext, for: page)
                let item = actions.item(title(ext, state)) { browser.runExtension(ext, anchor: view) }
                item.image = extensionImage(ext, state)
                item.isEnabled = state?.isEnabled != false
                menu.addItem(item)
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 6 : -6), in: view)
        withExtendedLifetime(actions) {}
        withExtendedLifetime(rowDelegate) {}
    }

    /// "Fill with 1Password" for a password manager, the extension's name otherwise, with its badge.
    private func title(_ ext: EngineExtension, _ state: EngineActionState?) -> String {
        let managers = ["1password", "bitwarden", "lastpass", "dashlane", "proton pass", "keeper", "nordpass", "roboform", "enpass"]
        let name = state?.label.isEmpty == false ? state!.label : ext.name
        let base = managers.contains { ext.name.lowercased().contains($0) } ? "Fill with \(name)" : name
        guard let badge = state?.badgeText, !badge.isEmpty else { return base }
        return Int(badge) != nil ? "\(base): \(badge) blocked" : "\(base) (\(badge))"
    }

    /// Saved answers for camera and microphone on this site: nil means Browsa asks.
    private func mediaPermission(_ host: String) -> Bool? {
        let saved = browser.library.sitePermissions(for: host, isPrivate: browser.currentTab?.isPrivate == true)
        return saved[EnginePermission.cameraAndMicrophone.rawValue] ?? saved[EnginePermission.camera.rawValue] ?? saved[EnginePermission.microphone.rawValue]
    }

    private func setMediaPermission(_ host: String, _ value: Bool?) {
        // From a private tab the answer stays in memory, like one given at the prompt there.
        let isPrivate = browser.currentTab?.isPrivate == true
        for p in [EnginePermission.camera, .microphone, .cameraAndMicrophone] {
            browser.library.setSitePermission(p.rawValue, value, for: host, isPrivate: isPrivate)
        }
    }
}

private struct SiteIconAnchor: NSViewRepresentable {
    let browser: Browser
    func makeNSView(context: Context) -> NSView { let v = NSView(); browser.siteIconView = v; return v }
    func updateNSView(_ view: NSView, context: Context) { browser.siteIconView = view }
}

/// When a Boost lands in the site icon (`trigger` changes): the favicon pops away, a paintbrush pops in
/// with a ring swelling out of it, then the brush pops away and the favicon comes back. Shows where the style
/// went and that the icon opens it.
private struct SiteIconSwap<Icon: View>: View {
    let trigger: Int
    @ViewBuilder let icon: Icon

    var body: some View {
        if Motion.reduced {
            icon
        } else {
            ZStack {
                icon
                    .keyframeAnimator(initialValue: 1.0, trigger: trigger) { view, scale in
                        view.scaleEffect(scale).opacity(scale)
                    } keyframes: { _ in
                        SpringKeyframe(0, duration: 0.18, spring: .snappy)
                        LinearKeyframe(0, duration: 1.15)
                        SpringKeyframe(1, duration: 0.45, spring: .bouncy(extraBounce: 0.2))
                    }
                Image(systemName: "paintbrush.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, scale in
                        view.scaleEffect(scale).opacity(min(scale, 1))
                    } keyframes: { _ in
                        LinearKeyframe(0, duration: 0.12)
                        SpringKeyframe(1, duration: 0.35, spring: .bouncy(extraBounce: 0.25))
                        LinearKeyframe(1, duration: 0.75)
                        SpringKeyframe(0, duration: 0.2, spring: .snappy)
                    }
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: 26, height: 26)
                    .keyframeAnimator(initialValue: Ring(), trigger: trigger) { view, ring in
                        view.scaleEffect(ring.scale).opacity(ring.opacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.scale) {
                            LinearKeyframe(0.5, duration: 0.15)
                            SpringKeyframe(1.35, duration: 0.6, spring: .smooth)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(0, duration: 0.14)
                            LinearKeyframe(0.9, duration: 0.01)
                            LinearKeyframe(0.9, duration: 0.2)
                            LinearKeyframe(0, duration: 0.5)
                        }
                    }
                    .allowsHitTesting(false)
            }
        }
    }

    private struct Ring { var scale = 1.0; var opacity = 0.0 }
}

/// A site-menu row whose badge has a little more room before the submenu chevron.
/// AppKit's native badge layout has no public spacing control, so these few rows draw their
/// contents themselves while NSMenu continues to handle tracking, highlighting and submenus.
@MainActor final class SiteMenuBadgeRow: NSView {
    private let title: String
    private let badge: String
    private let titleFont = NSFont.systemFont(ofSize: 13)
    private let badgeFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    /// Native rows below a section header place their titles 28pt from the leading edge.
    private static let leadingMargin: CGFloat = 28
    /// Keep the previous width budget so title alignment doesn't resize the menu; long titles truncate.
    private static let minimumWidthLeadingMargin: CGFloat = 14
    private static let titleBadgeGap: CGFloat = 15
    private static let badgeHorizontalPadding: CGFloat = 8
    private static let nativeBadgeTrailingOffset: CGFloat = 25
    private static let extraBadgeChevronSpacing: CGFloat = 8
    private static let chevronWidth: CGFloat = 17
    private static let trailingMargin: CGFloat = 15

    init(title: String, badge: String) {
        self.title = title
        self.badge = badge
        let titleWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        let badgeWidth = (badge as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium)]).width + 2 * Self.badgeHorizontalPadding
        // Native rows place the badge 25pt from the trailing edge. Move only the badge left;
        // the chevron keeps its native position and the menu only grows if this row needs it.
        let minimumWidth = ceil(Self.minimumWidthLeadingMargin + titleWidth + Self.titleBadgeGap + badgeWidth + Self.nativeBadgeTrailingOffset + Self.extraBadgeChevronSpacing)
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth, height: 24))
        autoresizingMask = [.width]
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(badge.isEmpty ? title : "\(title), \(badge)")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let highlighted = enclosingMenuItem?.isHighlighted ?? false
        let foreground = highlighted ? NSColor.selectedMenuItemTextColor : NSColor.labelColor
        if highlighted {
            NSColor.selectedMenuItemColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 2), xRadius: 6, yRadius: 6).fill()
        }

        let badgeAttributes: [NSAttributedString.Key: Any] = [.font: badgeFont, .foregroundColor: foreground]
        let badgeTextWidth = (badge as NSString).size(withAttributes: badgeAttributes).width
        let badgeRect = NSRect(
            x: bounds.maxX - Self.nativeBadgeTrailingOffset - Self.extraBadgeChevronSpacing - badgeTextWidth - 2 * Self.badgeHorizontalPadding,
            y: 4,
            width: badgeTextWidth + 2 * Self.badgeHorizontalPadding,
            height: 16
        )

        let titleParagraph = NSMutableParagraphStyle()
        titleParagraph.lineBreakMode = .byTruncatingMiddle
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: titleFont, .foregroundColor: foreground, .paragraphStyle: titleParagraph,
        ]
        let titleRect = NSRect(
            x: Self.leadingMargin,
            y: 4,
            width: max(0, badgeRect.minX - Self.leadingMargin - Self.titleBadgeGap),
            height: 16
        )
        (title as NSString).draw(in: titleRect, withAttributes: titleAttributes)

        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 8, yRadius: 8).fill()
        let badgeParagraph = NSMutableParagraphStyle()
        badgeParagraph.alignment = .center
        badgeParagraph.lineHeightMultiple = 1.1
        let badgeTextAttributes: [NSAttributedString.Key: Any] = [
            .font: badgeFont, .foregroundColor: foreground, .paragraphStyle: badgeParagraph,
        ]
        (badge as NSString).draw(
            in: NSRect(x: badgeRect.minX + Self.badgeHorizontalPadding, y: badgeRect.minY + 0.85, width: badgeTextWidth, height: 14.3),
            withAttributes: badgeTextAttributes
        )

        // AppKit's native submenu chevron is a 13pt bold, small-scale symbol in a 9×12pt
        // attachment whose origin sits 1pt below the line origin. Match both the symbol and
        // the attachment metrics so this custom row is identical to Capture's native row.
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold, scale: .small)
        let chevron = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        chevron?.size = NSSize(width: 9, height: 12)
        let attachment = NSTextAttachment()
        attachment.image = chevron
        attachment.bounds = NSRect(x: 0, y: -1, width: 9, height: 12)
        let attributedChevron = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        attributedChevron.addAttributes([.font: titleFont, .foregroundColor: foreground], range: NSRange(location: 0, length: attributedChevron.length))
        // The native text-field cell insets its attachment 4pt inside the 17pt cell. Direct
        // attributed-string drawing does not apply that cell inset automatically.
        attributedChevron.draw(in: NSRect(x: bounds.maxX - Self.trailingMargin - Self.chevronWidth + 4, y: 4, width: Self.chevronWidth, height: 16))
    }
}

@MainActor final class SiteMenuRowDelegate: NSObject, NSMenuDelegate {
    private weak var highlightedRow: NSView?

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlightedRow?.needsDisplay = true
        highlightedRow = item?.view
        highlightedRow?.needsDisplay = true
    }
}

/// Closures behind NSMenu items.
@MainActor final class MenuActions: NSObject {
    private var actions: [() -> Void] = []

    func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        actions.append(action)
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = self
        item.tag = actions.count - 1
        return item
    }

    @objc private func run(_ item: NSMenuItem) { actions[item.tag]() }
}

/// An extension's icon at menu size.
@MainActor func extensionImage(_ ext: EngineExtension, _ state: EngineActionState?) -> NSImage {
    if let icon = state?.icon ?? ext.icon { return NSImage(cgImage: icon, size: NSSize(width: 16, height: 16)) }
    return NSImage(systemSymbolName: "puzzlepiece.extension", accessibilityDescription: ext.name) ?? NSImage()
}

/// An extension's icon for this page: its action's current icon, or its own.
private struct ExtensionIconImage: View {
    let ext: EngineExtension
    let state: EngineActionState?

    var body: some View {
        if let icon = state?.icon ?? ext.icon {
            Image(decorative: icon, scale: CGFloat(icon.width) / 16)
                .resizable()
                .interpolation(.high)
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "puzzlepiece.extension")
        }
    }
}

/// A pinned extension in the address pill. Greyscale at rest; in colour while the pointer is over the
/// pill, or when the extension has something for this page (shown with a dot).
struct PinnedExtensionIcon: View {
    @Environment(Browser.self) private var browser
    let ext: EngineExtension
    let pillHovered: Bool
    @State private var anchor = PopupAnchor()

    var body: some View {
        let state = browser.library.actionState(ext, for: browser.currentController?.page)
        let live = state?.hasSomethingForPage == true
        ExtensionIconImage(ext: ext, state: state)
            .saturation(pillHovered || live ? 1 : 0)
            .opacity(pillHovered || live ? 1 : 0.55)
            .overlay(alignment: .bottomTrailing) {
                if live {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        .overlay(Circle().strokeBorder(.background, lineWidth: 1.5))
                        .offset(x: 2, y: 2)
                }
            }
            .background(AnchorView(anchor: anchor))
            .contentShape(.rect)
            .onTapGesture { browser.runExtension(ext, anchor: anchor.view) }
            .contextMenu {
                Button("Unpin") { browser.library.setPinned(ext, false) }
                Button("Manage Extensions…") { browser.openLibrary(LibraryView.extensionsTarget) }
            }
            .help(state?.badgeText.isEmpty == false ? "\(ext.name): \(state!.badgeText)" : ext.name)
            .animation(Motion.snappy, value: pillHovered)
    }
}

/// Every extension with a toolbar button, in a popover: click a row to run it, click its pin to keep it
/// in the address pill, or manage extensions.
struct ExtensionsMenu: View {
    @Environment(Browser.self) private var browser
    @State private var anchor = PopupAnchor()
    @State private var isPresented = false
    @State private var hovering = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(hovering || isPresented ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .background(AnchorView(anchor: anchor))
        .help("Extensions")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ExtensionsList(anchor: anchor) { isPresented = false }
                .environment(browser)
        }
    }
}

private struct ExtensionsList: View {
    @Environment(Browser.self) private var browser
    let anchor: PopupAnchor
    let dismiss: () -> Void

    var body: some View {
        let library = browser.library
        VStack(alignment: .leading, spacing: 2) {
            if library.actionExtensions.isEmpty {
                Text("No extensions with a toolbar button yet.")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            ForEach(library.actionExtensions, id: \.id) { ext in
                ExtensionRow(ext: ext, pinned: library.isPinned(ext)) {
                    dismiss()
                    // Let the popover close first, so the extension's own popup opens at the pill.
                    DispatchQueue.main.async { browser.runExtension(ext, anchor: anchor.view) }
                } togglePin: {
                    withAnimation(Motion.snappy) { library.setPinned(ext, !library.isPinned(ext)) }
                }
            }
            Divider().padding(.vertical, 4)
            ExtensionFooterButton(title: "Manage Extensions…", symbol: "square.grid.2x2") {
                dismiss()
                browser.openLibrary(LibraryView.extensionsTarget)
            }
        }
        .padding(6)
        .frame(width: 260)
    }
}

private struct ExtensionRow: View {
    let ext: EngineExtension
    let pinned: Bool
    let run: () -> Void
    let togglePin: () -> Void
    @State private var hovering = false
    @State private var pinHovering = false

    var body: some View {
        HStack(spacing: 10) {
            ExtensionIconImage(ext: ext, state: nil)
            Text(ext.name).lineLimit(1)
            Spacer(minLength: 4)
            Button(action: togglePin) {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.system(size: 12, weight: .medium))
                    .rotationEffect(.degrees(45))
                    .frame(width: 24, height: 24)
                    .background(pinHovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .foregroundStyle(pinned ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            .opacity(pinned || hovering ? 1 : 0)
            .onHover { pinHovering = $0 }
            .help(pinned ? "Unpin from Address Bar" : "Pin to Address Bar")
            .accessibilityLabel(pinned ? "Unpin \(ext.name)" : "Pin \(ext.name)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 32)
        .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7, style: .continuous))
        .contentShape(.rect)
        .onTapGesture(perform: run)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
    }
}

private struct ExtensionFooterButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 16)
                Text(title)
                Spacer()
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .onHover { hovering = $0 }
    }
}

// MARK: - Favourites

/// Favourites, shared by every space: a grid of site icons, like Arc's top row.
struct FavoritesGrid: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    private let columnSpacing: CGFloat = 6
    private let minimumColumnWidth: CGFloat = 48
    @State private var measuredWidth: CGFloat?


    enum GridEntry: Identifiable, Equatable {
        case favorite(Favorite)
        /// A tab about to become a favourite: its id, address and title.
        case pending(UUID, URL, String)
        var id: String {
            switch self {
            case .favorite(let f): "fav:\(f.id)"
            case .pending(let id, _, _): "tab:\(id)"
            }
        }
        static func == (a: GridEntry, b: GridEntry) -> Bool { a.id == b.id }
    }

    /// A tab dragged from the list, shown where it would join the favourites.
    private var liftedEntries: [GridEntry]? {
        guard case .favourite(let i)? = dragging.target, let lift = dragging.lift,
              let tab = browser.currentSpace.allTabs.first(where: { $0.id == lift.tabID }), let url = tab.url else { return nil }
        var entries = browser.sortedFavorites.map(GridEntry.favorite)
        entries.insert(.pending(tab.id, url, tab.displayTitle), at: min(i, entries.count))
        return entries
    }

    /// While a tab that could be a favourite is dragged and there are none yet: somewhere to drop it.
    private var showsDropZone: Bool {
        guard let lift = dragging.lift, browser.favorites.isEmpty,
              let tab = browser.currentSpace.allTabs.first(where: { $0.id == lift.tabID }) else { return false }
        return dragging.canFavourite(tab, browser: browser)
    }

    /// A favourite being dragged: it stays in the grid as a dashed gap, which moves to where it
    /// would land while it's over the grid. (Its tile carries the drag, so it never leaves.)
    private var liftedFavouriteEntries: [GridEntry]? {
        guard let lift = dragging.lift, lift.isFavourite,
              let fav = browser.favorites.first(where: { $0.id == lift.tabID }) else { return nil }
        var entries = browser.sortedFavorites.filter { $0.id != fav.id }.map(GridEntry.favorite)
        let at = if case .favourite(let i)? = dragging.target { i } else { lift.origin.index }
        entries.insert(.favorite(fav), at: min(at, entries.count))
        return entries
    }

    var body: some View {
        let entries = liftedFavouriteEntries ?? liftedEntries ?? browser.sortedFavorites.map(GridEntry.favorite)
        if showsDropZone, entries.isEmpty {
            FavouriteDropZone()
                .frame(height: 50)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    dragging.favouritesFrame = $0
                }
                .onDisappear { dragging.favouritesFrame = .zero }
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
        } else if !entries.isEmpty {
            let horizontalInsets = 10 + browser.sidebarTrailingInset(leading: 10)
            let width = measuredWidth ?? max(0, browser.effectiveSidebarWidth - horizontalInsets)
            let capacity = max(1, Int((width + columnSpacing) / (minimumColumnWidth + columnSpacing)))
            // Keep adaptive wrapping, but never create empty columns when fewer favourites exist.
            // The actual entries then stretch across the full width instead of stopping at 80pt.
            let columnCount = min(max(1, entries.count), capacity)
            let columns = Array(repeating: GridItem(.flexible(minimum: minimumColumnWidth, maximum: .infinity), spacing: columnSpacing), count: columnCount)
            LazyVGrid(columns: columns, spacing: columnSpacing) {
                ForEach(entries) { entry in
                    Group {
                        switch entry {
                        case .favorite(let fav):
                            FavoriteTile(favorite: fav, isLifted: dragging.isLiftedFavourite(fav.id))
                        case .pending(_, let url, let title):
                            PendingFavoriteTile(url: url, title: title)
                        }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: { r in
                        switch entry {
                        case .favorite(let fav):
                            if dragging.isLiftedFavourite(fav.id) {
                                if dragging.target?.isFavourite == true { dragging.gapFrame = r }
                            } else {
                                dragging.tileFrames[fav.id] = r
                            }
                        case .pending: dragging.gapFrame = r
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: { rect in
                dragging.favouritesFrame = rect
                measuredWidth = rect.width
            }
            .onDisappear {
                dragging.favouritesFrame = .zero
                measuredWidth = nil
            }
        } else {
            // Somewhere to drop the first favourite.
            EmptyView()
        }
    }

}

/// Shown while a tab is dragged and there are no favourites yet.
private struct FavouriteDropZone: View {
    @Environment(SidebarDragging.self) private var dragging

    var body: some View {
        let targeted = dragging.target?.isFavourite == true
        HStack(spacing: 9) {
            Image(systemName: "star.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(targeted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 24, height: 24)
                .background(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.14)) : AnyShapeStyle(.primary.opacity(0.06)), in: .circle)
            VStack(alignment: .leading, spacing: 0) {
                Text("Drop here for Favourites")
                    .font(.system(size: 12, weight: .semibold))
                Text("One click away in every space.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxHeight: .infinity)
        .background { SunkenSlot(cornerRadius: 12, active: targeted) }
        .animation(Motion.snappy, value: targeted)
    }
}

/// Where a tab dropped on the grid would land: an empty slot pressed into the grid.
private struct PendingFavoriteTile: View {
    let url: URL
    let title: String

    var body: some View {
        SunkenSlot(cornerRadius: 12, active: true)
            .frame(maxWidth: .infinity, minHeight: 50)
    }
}

struct FavoriteTile: View {
    @Environment(Browser.self) private var browser
    let favorite: Favorite
    /// Being dragged to a new spot: drawn as the empty slot it will drop back into.
    var isLifted = false
    @State private var hovering = false
    @Environment(SidebarDragging.self) private var dragging
    @GestureState private var held = false

    /// Showing its own tab (even after the site redirected elsewhere), or a tab on the same address.
    private var isCurrent: Bool {
        guard let tab = browser.currentTab else { return false }
        return tab.favoriteID == favorite.id || tab.url.map(URLNormalizer.key(for:)) == URLNormalizer.key(for: favorite.url)
    }

    /// This favourite's tab is in a call (whichever space it's open in).
    private var call: TabCall? {
        browser.library.allTabs.first { $0.favoriteID == favorite.id && $0.call != nil }?.call
    }

    var body: some View {
        let glass = browser.liquidGlass(for: .pinnedTabs)
        FaviconView(url: favorite.url, size: 26, chip: true, letter: favorite.customName ?? favorite.title)
            .overlay(alignment: .topTrailing) {
                if let call {
                    CallBadge(call: call, compact: true)
                        .offset(x: 6, y: -6)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                if !glass {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isCurrent ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovering ? 0.09 : 0.05)))
                }
            }
            .liquidGlass(glass, in: .rect(cornerRadius: 12, style: .continuous))
            .shadow(color: .black.opacity(isCurrent ? 0.08 : 0), radius: 2, y: 1)
            .opacity(isLifted ? 0 : 1)
            .background { if isLifted { SunkenSlot(cornerRadius: 12, active: dragging.target?.isFavourite == true) } }
            .contentShape(.rect)
            .onTapGesture { browser.open(favorite) }
            // A tap gesture alone gives VoiceOver nothing to press.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(call == nil ? favorite.displayName : "\(favorite.displayName), in a call")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { browser.open(favorite) }
            .onHover { hovering = $0 }
            .help(favorite.displayName)
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(SidebarDragging.coordinateSpace))
                .updating($held) { _, held, _ in held = true }
                .onChanged { dragging.changed(favorite, from: $0.startLocation, to: $0.location, in: browser.currentSpace, browser: browser) }
                .onEnded { _ in dragging.ended(favorite, in: browser.currentSpace, browser: browser) })
            // A drag the system cancels (no onEnded) still puts it down.
            .onChange(of: held) { _, now in
                if !now, dragging.isLiftedFavourite(favorite.id) { dragging.ended(favorite, in: browser.currentSpace, browser: browser) }
            }
            .contextMenu {
                let offloadStatus = browser.offloadStatus(for: favorite)
                Button("Open in New Tab", systemImage: "plus.square.on.square") { browser.newTab(url: favorite.url, in: browser.currentSpace, source: .bookmark) }
                Button("Copy Link", systemImage: "link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(favorite.url.absoluteString, forType: .string)
                }
                Button("Offload Tab", systemImage: "moon.zzz") {
                    withAnimation(Motion.snappy) { browser.offload(favorite) }
                }
                .disabled(offloadStatus != .ready)
                .help(offloadStatus.offloadHelp)
                Divider()
                Button("Remove from Favourites", systemImage: "star.slash", role: .destructive) {
                    withAnimation(Motion.snappy) { browser.removeFavorite(favorite) }
                }
            }
    }
}

// MARK: - Space switcher

struct SpaceSwitcher: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    /// The space whose theme popover is open, from its right-click menu.
    @State private var theming: UUID?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(browser.shownSpaces.enumerated()), id: \.element.id) { i, s in
                let selected = s.id == browser.selectedSpaceID
                Button { withAnimation(Motion.spring) { browser.selectSpace(s) } } label: {
                    // Every space shows its icon, like Arc; the ones you're not in are dimmed.
                    Image(systemName: s.symbol)
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .opacity(selected ? 1 : 0.45)
                // A tab dragged over the dot: the space shows its icon, ready to take it.
                .overlay {
                    if dragging.target == .space(s.id) {
                        Image(systemName: s.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26, height: 26)
                            .background(Color.accentColor.opacity(0.14), in: .circle)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(Motion.bouncy, value: dragging.target == .space(s.id))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    dragging.spaceFrames[s.id] = $0
                }
                .onDisappear { dragging.spaceFrames[s.id] = nil }
                .help(i < 9 ? "\(s.name) (⌃\(i + 1))" : s.name)
                .popover(isPresented: Binding(get: { theming == s.id }, set: { if !$0 { theming = nil } }), arrowEdge: .bottom) {
                    SpaceThemeEditor(space: s) { browser.scheduleSave() }
                }
                .contextMenu {
                    if s.isPrivate {
                        Button("Close Private Tabs", systemImage: "xmark", role: .destructive) {
                            withAnimation(Motion.spring) { browser.closePrivateSpace() }
                        }
                    } else {
                        // After the menu has closed, so the popover has somewhere to anchor.
                        Button("Colour and Appearance…", systemImage: "paintpalette") {
                            DispatchQueue.main.async { theming = s.id }
                        }
                        Button("Edit Spaces…", systemImage: "pencil") { browser.library.openSettings(pane: "spaces") }
                        if browser.regularSpaces.count > 1 {
                            Button("Delete \(s.name)", systemImage: "trash", role: .destructive) {
                                withAnimation(Motion.spring) { browser.deleteSpace(s) }
                            }
                        }
                    }
                }
            }
        }
        // Match the compact rail: one quiet capsule around the space icons, rather than a fill
        // that makes each icon look like a separate tab.
        .padding(.vertical, 4)
        .padding(.horizontal, 4)
        .background {
            if !browser.liquidGlass(for: .spaceSwitcher) {
                Capsule().fill(.primary.opacity(0.06))
            }
        }
        .liquidGlass(browser.liquidGlass(for: .spaceSwitcher), in: .capsule)
        .animation(Motion.snappy, value: browser.selectedSpaceID)
    }
}

/// The sidebar's tools menu — quick open, existing tabs, new space, private tab, archive, library,
/// settings — shared by the full sidebar's bottom row and the compact rail, so both stay in reach.
struct SidebarToolsMenu: View {
    @Environment(Browser.self) private var browser
    var size: CGFloat = 28

    /// Existing tabs stay in their own privacy context: a regular window never lists private tabs.
    private var tabSpaces: [Space] {
        browser.library.spaces.filter { $0.isPrivate == browser.currentSpace.isPrivate && !$0.allTabs.isEmpty }
    }

    var body: some View {
        Menu {
            Group {
                Menu("Quick Open", systemImage: "globe") {
                    Button("Radar", systemImage: "dot.radiowaves.left.and.right") { browser.openRadar() }
                    Button("GitHub", systemImage: "globe") { open(site: "https://github.com") }
                    Button("GitLab", systemImage: "globe") { open(site: "https://gitlab.com") }
                }
                Menu("Open Tab", systemImage: "arrow.right.square") {
                    if tabSpaces.isEmpty {
                        Text("No Open Tabs")
                    } else {
                        ForEach(tabSpaces) { space in
                            Menu(space.name, systemImage: space.symbol) {
                                ForEach(space.allTabs) { tab in
                                    Button(tab.displayTitle, systemImage: tab.isPinned ? "pin.fill" : "doc") {
                                        browser.select(tab)
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("New Space", systemImage: "plus.rectangle.on.rectangle") { withAnimation(Motion.spring) { browser.addSpace() } }
                Button("New Private Tab", systemImage: "eye.slash") { browser.run(command: "private") }
                Divider()
                Button("Archived Tabs…", systemImage: "archivebox") { browser.isArchivePresented = true }
                Button("Library", systemImage: "square.grid.2x2") { browser.openLibrary() }
                Button("Settings…", systemImage: "gearshape") { browser.library.openSettings() }
            }
            // macOS 27 hides menu symbols by default; keep the existing icons visible.
            .labelStyle(.titleAndIcon)
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13, weight: .medium))
                .frame(width: size, height: 26)
                .contentShape(.rect)
        }
        // The sliders control is a plain tool button, not a configurable Liquid Glass element.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Spaces and more")
    }

    private func open(site address: String) {
        guard let url = URL(string: address) else { return }
        browser.openDestination(url)
    }
}

/// The compact rail's space switcher: the full sidebar's dots stacked vertically to fit the narrow
/// rail. Click a dot to switch space; drag a tab onto one to move it there, as in the full sidebar.
struct RailSpaceSwitcher: View {
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    /// The space whose theme popover is open, from its right-click menu.
    @State private var theming: UUID?

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(browser.shownSpaces.enumerated()), id: \.element.id) { i, s in
                let selected = s.id == browser.selectedSpaceID
                Button { withAnimation(Motion.spring) { browser.selectSpace(s) } } label: {
                    // Every space shows its icon, like Arc; the ones you're not in are dimmed.
                    Image(systemName: s.symbol)
                        .font(.system(size: 12))
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .opacity(selected ? 1 : 0.45)
                // A tab dragged over the dot: the space shows its icon, ready to take it.
                .overlay {
                    if dragging.target == .space(s.id) {
                        Image(systemName: s.symbol)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26, height: 26)
                            .background(Color.accentColor.opacity(0.14), in: .circle)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(Motion.bouncy, value: dragging.target == .space(s.id))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SidebarDragging.coordinateSpace)) } action: {
                    dragging.spaceFrames[s.id] = $0
                }
                .onDisappear { dragging.spaceFrames[s.id] = nil }
                .help(i < 9 ? "\(s.name) (⌃\(i + 1))" : s.name)
                .popover(isPresented: Binding(get: { theming == s.id }, set: { if !$0 { theming = nil } }), arrowEdge: .trailing) {
                    SpaceThemeEditor(space: s) { browser.scheduleSave() }
                }
                .contextMenu {
                    if s.isPrivate {
                        Button("Close Private Tabs", systemImage: "xmark", role: .destructive) {
                            withAnimation(Motion.spring) { browser.closePrivateSpace() }
                        }
                    } else {
                        // After the menu has closed, so the popover has somewhere to anchor.
                        Button("Colour and Appearance…", systemImage: "paintpalette") {
                            DispatchQueue.main.async { theming = s.id }
                        }
                        Button("Edit Spaces…", systemImage: "pencil") { browser.library.openSettings(pane: "spaces") }
                        if browser.regularSpaces.count > 1 {
                            Button("Delete \(s.name)", systemImage: "trash", role: .destructive) {
                                withAnimation(Motion.spring) { browser.deleteSpace(s) }
                            }
                        }
                    }
                }
            }
        }
        // A vertical pill behind the dots, so the switcher reads as one control in the rail.
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background {
            if !browser.liquidGlass(for: .spaceSwitcher) {
                Capsule().fill(.primary.opacity(0.06))
            }
        }
        .liquidGlass(browser.liquidGlass(for: .spaceSwitcher), in: .capsule)
        .animation(Motion.snappy, value: browser.selectedSpaceID)
    }
}

// MARK: - Tool sections

/// Cards tools put under the tabs (Radar's dev servers, say). Each one starts collapsed to a status
/// line, opens with a click, and right-click removes it. The order is the user's.
struct ToolSections: View {
    @Environment(Browser.self) private var browser
    /// Cards start collapsed; these are the ones opened. Saved.
    @AppStorage("expandedToolSections") private var expandedRaw = ""

    private var expanded: Set<String> { Set(expandedRaw.split(separator: ",").map(String.init)) }

    var body: some View {
        // A tool with nothing to show (Radar with no servers running) hides its card.
        let tools = browser.library.workbench.sidebarTools.filter { !($0.sidebarIsEmpty?() ?? false) }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tools) { tool in
                ToolCard(tool: tool, isExpanded: expanded.contains(tool.id)) { toggle(tool.id) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.spring, value: tools.map(\.id))
        .animation(Motion.snappy, value: expandedRaw)
    }

    private func toggle(_ id: String) {
        var set = expanded
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        expandedRaw = set.sorted().joined(separator: ",")
    }
}

/// A sidebar tool as a card: its name and a status line while collapsed, its full section when open.
/// Every tool gets the same card, so plugins' sections sit with Browsa's own.
private struct ToolCard: View {
    @Environment(Browser.self) private var browser
    let tool: Tool
    let isExpanded: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        let glass = tool.id == "radar" && browser.liquidGlass(for: .radar)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 7) {
                    Image(systemName: tool.symbol).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary).frame(width: 14)
                    Text(tool.title).font(.system(size: 12, weight: .semibold))
                    if tool.stage == .preview { PreviewBadge() }
                    Spacer(minLength: 4)
                    if !isExpanded, let summary = tool.sidebarSummary {
                        summary().transition(.opacity)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse \(tool.title)" : "Show \(tool.title)")
            .contextMenu {
                if tool.panel != nil { Button("Open in Panel") { browser.showPanel(tool.id) } }
                Button("Remove from Sidebar") { browser.library.workbench.toggleSidebar(tool.id) }
            }
            if isExpanded, let view = tool.sidebar {
                view()
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background {
            if !glass {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(hovering && !isExpanded ? 0.07 : 0.05))
            }
        }
        .liquidGlass(glass, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            if !glass {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(.primary.opacity(0.06))
            }
        }
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}

