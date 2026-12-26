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

/// The full sidebar's width. A modifier of its own, so a drag of the divider or the rail opening re-lays out
/// the sidebar on each frame without re-rendering everything in it.
private struct FullSidebarWidth: ViewModifier {
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        content.frame(width: max(browser.effectiveSidebarWidth, Sidebar.minimumWidth), alignment: .leading)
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
        // While the column's width changes, the rail is narrower than it and the full sidebar wider. Both stay
        // on its leading edge; a hosting view would centre them, and the window buttons would slide.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        // The same layout value and timing as the window chrome and page. Explicit identity
        // transitions keep the outgoing rail/full sidebar from crossfading over its replacement.
        .animation(Motion.dock, value: browser.displayedLayout)
        .background { SpaceSwipeArea { browser.selectAdjacentSpace($0) } }
        .overlay(alignment: .topLeading) { LiftedTabRow() }
        // Inside the named space (before the coordinateSpace modifier), so the frame resolves in it.
        .onGeometryChange(for: CGSize.self) { $0.sidebarFrame.size } action: { dragging.containerSize = $0 }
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
            if !browser.displayedAddressIsOnPage && !browser.displayedShowsTopControlsBar {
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
                TidyCard()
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
        .modifier(FullSidebarWidth())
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
            SidebarIconButton(symbol: "sidebar.leading", help: Shortcuts.shared.help(browser.isSidebarDocked ? String(localized: "Hide Sidebar") : String(localized: "Keep Sidebar Open"), .sidebar)) {
                browser.toggleSidebar()
            }
            // With the floating address bar on, these live in the capsule over the page instead —
            // never two sets of the same buttons.
            if !browser.displayedAddressIsOnPage {
                Group {
                    Spacer(minLength: 0)
                    SidebarIconButton(symbol: "chevron.backward", help: Shortcuts.shared.help(String(localized: "Back"), .back), enabled: browser.currentTab?.canGoBack == true) { browser.goBack() }
                    SidebarIconButton(symbol: "chevron.forward", help: Shortcuts.shared.help(String(localized: "Forward"), .forward), enabled: browser.currentTab?.canGoForward == true) { browser.goForward() }
                    if browser.currentTab?.isLoading == true {
                        SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Stop"), .stop)) { browser.stopLoading() }
                    } else {
                        SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help(String(localized: "Reload"), .reload), enabled: browser.currentTab?.url != nil) { browser.reload() }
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
        .padding(.leading, isFloating ? 6 : 12)
        // The last button ends where the address, the favourites and the tabs below it do.
        .padding(.trailing, browser.sidebarTrailingInset(leading: 10))
        .frame(height: 28)
        .padding(.top, isFloating ? 1 : 7)
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    private var bottomRow: some View {
        HStack(spacing: 4) {
            SidebarToolsMenu()
            Spacer(minLength: 0)
            SpaceSwitcher()
            Spacer(minLength: 0)
            // On the page's side, where the panel opens.
            DownloadsButton()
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
    @State private var place = ListScroll()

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
        if case .pinned(let i, _)? = dragging.gap {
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
        if let target = dragging.gap, target.isToday {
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
            // The favourites grid, as a column of icons.
            RailFavorites()
            ZStack {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(Array(pinned.enumerated()), id: \.element.id) { i, slot in
                            railSlot(slot)
                                .spaceCascade(index: i, distance: slideDistance, spaceSwitch: browser.lastSpaceSwitch)
                        }
                        // New Tab sits between the pinned tabs and Today, as in the full sidebar, so
                        // pinned tabs and folders read as their own group above it. It is also the
                        // drag targeting's section break: above its middle a drop pins, below it
                        // joins Today.
                        railButton("plus", help: Shortcuts.shared.help(String(localized: "New Tab"), .newTab)) { browser.showCommandBar(.newTab) }
                            .padding(.vertical, space.pinned.isEmpty ? 0 : 2)
                            .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
                                dragging.newTabFrame = $0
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
                } action: { _, v in place.set(offset: v[0], maxOffset: v[1]) }
                .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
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
            .scrollFade(place)
            // Net-zero vertical padding stays outside the clip so the first row's hover close
            // badge keeps the top overhang room this strip was added to protect.
            .padding(.top, -4).padding(.bottom, 4)
            // Dragging near the top or bottom edge scrolls the rail, so any slot can be reached.
            .task(id: dragging.lift != nil) {
                guard dragging.lift != nil else { return }
                while !Task.isCancelled {
                    let speed = dragging.autoscrollSpeed(in: listFrame)
                    if speed != 0, place.maxOffset > 0 {
                        let next = min(max(place.offset + speed, 0), place.maxOffset)
                        if next != place.offset {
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
            // The agent card and tool cards (Radar), as tiles.
            VStack(spacing: 6) {
                RailAgentTile()
                RailToolTiles()
            }
            .padding(.bottom, 4)
            VStack(spacing: 8) {
                RailSpaceSwitcher()
                if railShowsDownloads { DownloadsButton() }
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

    /// A pinned folder's icon in the rail: a live folder shows its source's logo (GitHub, GitLab, a
    /// site), a plain one the folder symbol. Clicking opens or closes it in place, as the full
    /// sidebar's folder row does: its tabs show under it in the rail. Dropping a dragged icon on it
    /// files the tab inside. A live folder with nothing in it (no pull requests, or not signed in)
    /// takes no room: there is nothing to open, and the full sidebar explains why.
    @ViewBuilder private func folderIcon(_ row: PinnedRow) -> some View {
        let folder = PinnedOutline.folder(row.id, in: space.pinnedTree)
        let emptyLive = folder.map { $0.live != nil && $0.children.isEmpty } ?? false
        if emptyLive {
            Color.clear.frame(width: 1, height: 0)
                // Cancels the stack's spacing, so the hidden folder takes no room at all.
                .padding(.bottom, -6)
        } else {
            RailFolderIcon(folder: folder, space: space)
                .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
                    dragging.rowFrames[row.id] = $0
                }
        }
    }

    /// The sunken slot a drag opens where the icon would land; the lifted row glides into it.
    private func gap() -> some View {
        SunkenSlot(cornerRadius: 9, active: true)
            .frame(width: browser.displayedTabDensity.rowHeight, height: browser.displayedTabDensity.rowHeight)
            .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
                dragging.gapFrame = $0
                // The first pin lands where the full sidebar's drop zone stands in for it.
                if browser.pinnedRows(in: space, hiding: dragging.liftedID).isEmpty {
                    dragging.pinZoneFrame = $0
                }
            }
    }

    @State private var plusHovering = false
    @AppStorage(RailShows.downloadsKey) private var railShowsDownloads = true

    private func railButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                // Grows as the plus in the full sidebar's New Tab row does.
                .scaleEffect(plusHovering && !Motion.reduced ? 1.15 : 1)
                .frame(width: 28, height: 26)
                .background(plusHovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { h in withAnimation(Motion.snappy) { plusHovering = h } }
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
            .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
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
            .modifier(FolderDropHint(shown: dragging.target == .tab(tab.id), iconSize: 9))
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

extension EnvironmentValues {
    /// Set by a rounder bar around them (the floating address bar), so icon buttons' hover shapes sit
    /// concentric with its corners.
    @Entry var iconButtonRadius: CGFloat = 6
}

/// Small borderless icon button for the sidebar's top and bottom rows.
struct SidebarIconButton: View {
    @Environment(\.iconButtonRadius) private var radius
    let symbol: String
    let help: String
    var enabled = true
    let action: () -> Void
    @State private var hovering = false
    /// Turns made by the reload arrow: one full turn when the pointer arrives, and one per press.
    @State private var turns = 0
    /// When the button came on screen. Reload takes Stop's place when a page finishes, often right
    /// under the pointer, and that shouldn't count as the pointer arriving.
    @State private var appeared = Date.distantPast

    private var spins: Bool { symbol == "arrow.clockwise" }
    /// The middle of the reload arrow's circle, measured from the symbol. The arrowhead sticks out above
    /// the circle, so the symbol's own middle is higher, and turning around that made it wobble.
    private static let circleCentre = UnitPoint(x: 0.5, y: 0.576)

    var body: some View {
        Button {
            spin()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .rotationEffect(.degrees(Double(turns) * 360), anchor: Self.circleCentre)
                .scaleEffect(hovering && enabled && !Motion.reduced ? 1.15 : 1)
                .frame(width: 28, height: 26)
                .background(hovering && enabled ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: radius, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? .secondary : .quaternary)
        .disabled(!enabled)
        .onAppear { appeared = .now }
        .onHover { inside in
            if inside, !hovering, enabled, Date.now.timeIntervalSince(appeared) > 0.3 { spin() }
            withAnimation(Motion.snappy) { hovering = inside }
        }
        .help(help)
    }

    private func spin() {
        guard spins, !Motion.reduced else { return }
        withAnimation(.spring(response: 0.55, dampingFraction: 0.82)) { turns += 1 }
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
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(Shortcuts.shared.help(String(localized: "Copy Link"), .copyLink))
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
    /// Above the page (the top bars): the loader's front follows the page beam's.
    var syncsWithPage = false
    @State private var hovering = false

    var body: some View {
        let tab = browser.currentTab
        let zoom = browser.currentZoom
        let isWelcome = Welcome.isWelcome(tab?.url) || BuiltInPage.isOne(tab?.url)
        // A site on this Mac shows its whole address, so the rest makes room for it: no padlock, and the
        // developer menu (with Copy Link in it) only shows under the pointer. Pinned extensions always stay.
        let isLocal = LocalSites.isOn && LocalSites.isLocal(tab?.url)
        HStack(spacing: 8) {
            SiteMenu()
            let devServer = RadarStore.shared.server(for: tab?.url)
            if let devServer, devServer.isWorktree {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10)).foregroundStyle(.secondary)
                    .help(Text("Worktree of \(devServer.project), on localhost:\(String(devServer.port))"))
            }
            Text(Self.title(for: tab))
                .lineLimit(1)
                .help(devServer.map { Text(verbatim: "\($0.details) · localhost:\($0.port)") } ?? Text(verbatim: isLocal ? tab?.url?.absoluteString ?? "" : ""))
                .foregroundStyle(tab?.url == nil ? .secondary : .primary)
            Spacer(minLength: 0)
            // The 24 pt hover tiles sit 4 pt apart, the same as from the pill's top, bottom and end.
            HStack(spacing: 4) {
                if hovering || inPanel, tab?.url != nil, !isWelcome, !isLocal {
                    CopyLinkButton()
                        .transition(.opacity)
                }
                if isLocal {
                    // Hidden rather than taken away, so its menu stays open when the pointer moves onto it.
                    let shows = hovering || inPanel
                    LocalSiteMenu()
                        .frame(width: shows ? 24 : 0).opacity(shows ? 1 : 0).allowsHitTesting(shows)
                        .padding(.trailing, shows ? 0 : -4)
                }
                if abs(zoom - 1) > 0.01 {
                    Button("\(Int((zoom * 100).rounded()))%") { browser.zoom(0) }
                        .buttonStyle(.plain)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help("Actual Size (⌘0)")
                }
                if !browser.library.pinnedExtensions.isEmpty {
                    // Icons without a tile: 8 pt apart, as they are from the pill's top and bottom.
                    HStack(spacing: 8) {
                        ForEach(browser.library.pinnedExtensions) { ext in
                            PinnedExtensionIcon(ext: ext, pillHovered: hovering)
                        }
                    }
                }
                if showsExtensionsMenu {
                    ExtensionsMenu()
                }
            }
        }
        .font(.system(size: 13))
        .padding(.leading, 10)
        // Match the 4pt vertical margin around the 24pt hover tiles unless a caller needs more trailing room.
        // When a pinned extension's 16 pt icon ends the 32 pt pill, the right edge matches the 8 pt
        // above and below it.
        .padding(.trailing, !showsExtensionsMenu && !browser.library.pinnedExtensions.isEmpty
                 ? 8 : trailingInset)
        .frame(height: 32)
        .background {
            if inPanel {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PaneControls.solidFill)
            } else {
                // With Liquid Glass on, the glass modifier below draws the pill, and this only the hover.
                let glass = browser.liquidGlass(for: .addressBar)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(.primary.opacity(glass ? (hovering ? 0.04 : 0) : (hovering ? 0.09 : 0.06)))
            }
        }
        .liquidGlass(browser.liquidGlass(for: .addressBar) && !inPanel, in: .rect(cornerRadius: 9, style: .continuous))
        // Keep the view present after loading ends so its eased final sweep and fade can finish.
        .overlay(alignment: .bottom) {
            ProgressLine(isLoading: tab?.isLoading == true, progress: tab?.estimatedProgress ?? 0,
                         beamHeight: 32, insideField: true,
                         pageSpan: syncsWithPage
                            ? browser.singlePageSpan(windowWidth: browser.nsWindow?.contentView?.bounds.width ?? 0)
                            : nil,
                         pageWindowWidth: browser.nsWindow?.contentView?.bounds.width ?? 0)
                .id(tab?.id)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .allowsHitTesting(false)
        }
        .contentShape(.rect)
        .onTapGesture { browser.showCommandBar(.editCurrent) }
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(Shortcuts.shared.help(String(localized: "Search or enter address"), .openLocation))
    }
}

extension AddressPill {
    /// The address text for a tab, shared by the inline pill and the floating bar.
    @MainActor static func title(for tab: BrowserTab?) -> String {
        if BuiltInPage.isOne(tab?.url) { return BuiltInPage.title(tab?.url) }
        if Welcome.isWelcome(tab?.url) { return String(localized: "Welcome to Browsa") }
        if LocalSites.isOn, let url = tab?.url, LocalSites.isLocal(url) { return LocalSites.address(url) }
        let devServer = RadarStore.shared.server(for: tab?.url)
        return devServer?.shortName ?? tab?.url.map(URLNormalizer.displayHost) ?? String(localized: "Search or enter address")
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
                // "Not secure" says nothing about a site on this Mac.
                if connection != .none, !(LocalSites.isOn && LocalSites.isLocal(tab?.url)) { ConnectionStatusIcon(status: connection) }
                Group {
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
        .help(connection == .none ? String(localized: "Site settings") : String(localized: "\(connection.title) — site settings and certificate details"))
    }

    /// A menu row's symbol. Every row gets one where it can (the rest get the same room left blank by
    /// the menu), so all the titles start at the same place.
    private static func menuSymbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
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
                let details = actions.item(String(localized: "Certificate Details…")) {
                    guard let tab = browser.currentTab,
                          let page = browser.library.existingController(for: tab)?.page,
                          let chain = page.state.certificateChain else {
                        browser.showToast(String(localized: "Certificate details aren’t available for this page"))
                        return
                    }
                    CertificatePanelPresenter.show(chain: chain, in: browser)
                }
                details.image = Self.menuSymbol(connection.symbol)
                details.isEnabled = page?.state.certificateChain != nil
                details.toolTip = details.isEnabled
                    ? String(localized: "Show this site’s certificate chain and trust details.")
                    : connection.detail
                menu.addItem(details)
                menu.addItem(.separator())
            }
            let zoom = NSMenuItem(title: String(localized: "Zoom"), action: nil, keyEquivalent: "")
            zoom.badge = NSMenuItemBadge(string: "\(Int((browser.currentZoom * 100).rounded()))%")
            zoom.image = Self.menuSymbol("plus.magnifyingglass")
            let zoomMenu = NSMenu()
            zoomMenu.addItem(actions.item(String(localized: "Zoom In")) { browser.zoom(1) })
            zoomMenu.addItem(actions.item(String(localized: "Zoom Out")) { browser.zoom(-1) })
            zoomMenu.addItem(actions.item(String(localized: "Actual Size")) { browser.zoom(0) })
            zoom.submenu = zoomMenu
            menu.addItem(zoom)
            let reader = actions.item(browser.isReaderShowing ? String(localized: "Hide Reader") : String(localized: "Reader")) { browser.toggleReader() }
            // Shown, not bound: ⇧⌘R is the View menu's. Drawn as part of the row (`style`), so the menu
            // keeps no shortcut column, which would push every badge away from its chevron.
            reader.toolTip = "⇧⌘R"
            reader.image = Self.menuSymbol("doc.plaintext")
            menu.addItem(reader)
            // The one switch for this site's blockers: on YouTube it also turns the ad skipper off, since its
            // scripts skip the "don't block" sites.
            if browser.settings.blockContent {
                let item = actions.item(String(localized: "Block Ads and Trackers")) { browser.toggleBlockingForCurrentSite() }
                item.state = browser.blockingDisabledForCurrentSite ? .off : .on
                item.image = Self.menuSymbol("hand.raised")
                item.toolTip = host == "youtube.com" || host.hasSuffix(".youtube.com")
                    ? String(localized: "Blocks and skips YouTube ads. Turn it off here if videos misbehave.")
                    : String(localized: "Turn it off here if this site doesn't work properly.")
                menu.addItem(item)
            }
            if let tab = browser.currentTab, !BuiltInPage.isOne(tab.url) {
                let muted = browser.library.isMuted(tab)
                let sound = actions.item(String(localized: "Mute Site")) { browser.library.setMuted(!muted, siteOf: tab) }
                sound.state = muted ? .on : .off
                sound.image = Self.menuSymbol("speaker.slash")
                menu.addItem(sound)
                let clear = actions.item(String(localized: "Clear Cookies and Data…")) { browser.clearSiteData(of: tab) }
                clear.image = Self.menuSymbol("trash")
                clear.toolTip = String(localized: "Only this site’s. You’ll be signed out there.")
                menu.addItem(clear)
            }
            for (title, symbol, permissions) in Self.permissions {
                let row = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let current = permission(permissions, host)
                row.badge = NSMenuItemBadge(string: current == nil ? String(localized: "Ask") : current! ? String(localized: "Allow") : String(localized: "Block"))
                row.image = Self.menuSymbol(symbol)
                let answers = NSMenu()
                for (title, value) in [(String(localized: "Ask"), Bool?.none), (String(localized: "Allow"), Bool?.some(true)), (String(localized: "Block"), Bool?.some(false))] {
                    let item = actions.item(title) { setPermission(permissions, host, value) }
                    item.state = current == value ? .on : .off
                    answers.addItem(item)
                }
                row.submenu = answers
                menu.addItem(row)
            }
            // Apps this site has opened or been stopped from opening: Ask, Always Open or Don't Open, like camera and mic.
            let isPrivate = browser.currentTab?.isPrivate == true
            for (scheme, saved) in TabController.openAppAnswers(browser.library.sitePermissions(for: host, isPrivate: isPrivate)).sorted(by: { $0.key < $1.key }) {
                let app = TabController.appName(forScheme: scheme)
                let openItem = NSMenuItem(title: String(localized: "Open in \(app)"), action: nil, keyEquivalent: "")
                openItem.badge = NSMenuItemBadge(string: saved ? String(localized: "Always") : String(localized: "Don't Open"))
                openItem.image = Self.menuSymbol("arrow.up.forward.app")
                let openMenu = NSMenu()
                for (title, value) in [(String(localized: "Ask"), Bool?.none), (String(localized: "Always Open"), Bool?.some(true)), (String(localized: "Don't Open"), Bool?.some(false))] {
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
                let item = actions.item(following ? String(localized: "Following in Sidebar") : String(localized: "Follow in Sidebar")) { browser.followCurrentPage() }
                item.image = NSImage(systemSymbolName: "dot.radiowaves.up.forward", accessibilityDescription: nil)
                item.state = following ? .on : .off
                item.toolTip = String(localized: "New posts from \(feed.name) appear in a folder in your sidebar.")
                menu.addItem(item)
            }
        }
        // Extensions, captures and Boosts aren't here: every address bar has the puzzle piece beside it (PagePanel).
        rowDelegate.style(menu)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 6 : -6), in: view)
        withExtendedLifetime(actions) {}
        withExtendedLifetime(rowDelegate) {}
    }

    /// What a site can be allowed here. Camera and microphone go together, as calls ask for them.
    private static let permissions: [(title: String, symbol: String, permissions: [EnginePermission])] = [
        (String(localized: "Camera and Microphone"), "video", [.cameraAndMicrophone, .camera, .microphone]),
        (String(localized: "Location"), "location", [.location]),
        (String(localized: "Notifications"), "bell", [.notifications]),
    ]

    /// The saved answer on this site, the first there is: nil means Browsa asks.
    private func permission(_ permissions: [EnginePermission], _ host: String) -> Bool? {
        let saved = browser.library.sitePermissions(for: host, isPrivate: browser.currentTab?.isPrivate == true)
        return permissions.lazy.compactMap { saved[$0.rawValue] }.first
    }

    private func setPermission(_ permissions: [EnginePermission], _ host: String, _ value: Bool?) {
        // From a private tab the answer stays in memory, like one given at the prompt there.
        let isPrivate = browser.currentTab?.isPrivate == true
        for p in permissions {
            browser.library.setSitePermission(p.rawValue, value, for: host, isPrivate: isPrivate)
        }
    }
}

private struct SiteIconAnchor: NSViewRepresentable {
    let browser: Browser
    func makeNSView(context: Context) -> NSView { let v = NSView(); browser.siteIconView = v; return v }
    func updateNSView(_ view: NSView, context: Context) { browser.siteIconView = view }
}

/// When a Boost lands in the puzzle piece (`trigger` changes): the piece pops away, a paintbrush pops in with a
/// ring swelling out of it, then the brush pops away and the piece comes back. Shows where the style went and
/// that the button opens it.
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
    /// Drawn where the menu's other rows draw theirs (`SiteMenuRowDelegate.style`), so the titles line up.
    var icon: NSImage?
    /// From the title's start to the text, when there's an icon: the icon and the thin spaces after it.
    nonisolated static let iconAdvance: CGFloat = 16 + 3 * (("\u{2009}" as NSString).size(withAttributes: [.font: NSFont.menuFont(ofSize: 0)]).width)
    private let titleFont = NSFont.systemFont(ofSize: 13)
    private let badgeFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    /// Where the menu's own rows start, measured against them.
    private static let leadingMargin: CGFloat = 30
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
        titleParagraph.alignment = .natural
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: titleFont, .foregroundColor: foreground, .paragraphStyle: titleParagraph,
        ]
        let mirrored = ReadingDirection.isRightToLeft
        let titleX = Self.leadingMargin + (icon == nil ? 0 : Self.iconAdvance)
        if let icon {
            // A symbol in the row's text colour, fitted into 16 pt without stretching.
            let tinted = icon.withSymbolConfiguration(.init(paletteColors: [foreground])) ?? icon
            let s = tinted.size
            let scale = s.width > 0 && s.height > 0 ? min(16 / s.width, 16 / s.height, 1) : 1
            let w = s.width * scale, h = s.height * scale
            tinted.draw(in: ReadingDirection.rect(NSRect(x: Self.leadingMargin + (16 - w) / 2, y: (bounds.height - h) / 2, width: w, height: h), in: bounds.width),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let titleRect = NSRect(
            x: titleX,
            y: 4,
            width: max(0, badgeRect.minX - titleX - Self.titleBadgeGap),
            height: 16
        )
        if mirrored { titleParagraph.alignment = .right }
        (title as NSString).draw(in: ReadingDirection.rect(titleRect, in: bounds.width), withAttributes: titleAttributes)

        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: ReadingDirection.rect(badgeRect, in: bounds.width), xRadius: 8, yRadius: 8).fill()
        let badgeParagraph = NSMutableParagraphStyle()
        badgeParagraph.alignment = .center
        badgeParagraph.lineHeightMultiple = 1.1
        let badgeTextAttributes: [NSAttributedString.Key: Any] = [
            .font: badgeFont, .foregroundColor: foreground, .paragraphStyle: badgeParagraph,
        ]
        (badge as NSString).draw(
            in: ReadingDirection.rect(NSRect(x: badgeRect.minX + Self.badgeHorizontalPadding, y: badgeRect.minY + 0.85, width: badgeTextWidth, height: 14.3), in: bounds.width),
            withAttributes: badgeTextAttributes
        )

        // AppKit's native submenu chevron is a 13pt bold, small-scale symbol in a 9×12pt
        // attachment whose origin sits 1pt below the line origin. Match both the symbol and
        // the attachment metrics so this custom row is identical to Capture's native row.
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .bold, scale: .small)
        let chevron = NSImage(systemSymbolName: mirrored ? "chevron.left" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        chevron?.size = NSSize(width: 9, height: 12)
        let attachment = NSTextAttachment()
        attachment.image = chevron
        attachment.bounds = NSRect(x: 0, y: -1, width: 9, height: 12)
        let attributedChevron = NSMutableAttributedString(attributedString: NSAttributedString(attachment: attachment))
        attributedChevron.addAttributes([.font: titleFont, .foregroundColor: foreground], range: NSRange(location: 0, length: attributedChevron.length))
        // The native text-field cell insets its attachment 4pt inside the 17pt cell. Direct
        // attributed-string drawing does not apply that cell inset automatically.
        let chevronX = mirrored ? Self.trailingMargin + 4 : bounds.maxX - Self.trailingMargin - Self.chevronWidth + 4
        attributedChevron.draw(in: NSRect(x: chevronX, y: 4, width: Self.chevronWidth, height: 16))
    }
}

@MainActor final class SiteMenuRowDelegate: NSObject, NSMenuDelegate {
    private weak var highlightedRow: NSView?
    private weak var highlightedItem: NSMenuItem?

    /// A row drawn by `style`: its icon, title and badge, kept to redraw it highlighted.
    private struct Row {
        let icon: NSImage?
        let title: String
        let badge: String?
        /// A shortcut to show at the trailing edge, as plain text.
        var shortcut: String?
    }
    private var rows: [ObjectIdentifier: Row] = [:]
    private var badgeStop: CGFloat = 0
    private static let font = NSFont.menuFont(ofSize: 0)
    private static let iconSize: CGFloat = 16
    private static let iconGap: CGFloat = 7

    /// This menu doesn't draw its items' images, so every row's icon, title and badge go into its
    /// title instead: the icon (or the same room left blank) first, so every title starts at the same
    /// place, and the badge right-aligned at a common stop, which leaves room before the submenu
    /// chevron (the menu's own badge sits hard against it).
    func style(_ menu: NSMenu) {
        let candidates = menu.items.filter { !$0.isSeparatorItem && !$0.isSectionHeader && $0.view == nil }
        let widest = candidates.map { ($0.title as NSString).size(withAttributes: [.font: Self.font]).width }.max() ?? 0
        let widestBadge = candidates.filter { $0.submenu == nil }.compactMap { $0.badge?.stringValue }
            .map { Self.pill($0, highlighted: false).size.width }.max() ?? 0
        let widestShortcut = candidates.compactMap { Self.shortcut(of: $0) }
            .map { ($0 as NSString).size(withAttributes: [.font: Self.font]).width }.max() ?? 0
        let trailing = max(widestBadge, widestShortcut)
        badgeStop = Self.iconSize + Self.iconGap + widest + (trailing > 0 ? 18 + trailing : 0)
        for item in candidates {
            // A badge on a submenu row: the custom row draws its own chevron with an ordinary gap
            // before it. In the title, a badge can't get nearer than the menu's room for the arrow.
            if let badge = item.badge?.stringValue, item.submenu != nil {
                let row = SiteMenuBadgeRow(title: item.title, badge: badge)
                row.icon = item.image
                row.frame.size.width += SiteMenuBadgeRow.iconAdvance
                item.view = row
                item.image = nil
                continue
            }
            rows[ObjectIdentifier(item)] = Row(icon: item.image, title: item.title, badge: item.badge?.stringValue,
                                               shortcut: Self.shortcut(of: item))
            if Self.shortcut(of: item) != nil { item.toolTip = nil }
            item.image = nil
            item.badge = nil
            render(item, highlighted: false)
        }
    }

    private func render(_ item: NSMenuItem, highlighted: Bool) {
        guard let row = rows[ObjectIdentifier(item)] else { return }
        let color: NSColor = !item.isEnabled ? .disabledControlTextColor : highlighted ? .selectedMenuItemTextColor : .labelColor
        let text = NSMutableAttributedString()
        let icon = NSTextAttachment()
        let size = Self.iconSize
        if let image = row.icon {
            let tinted = image.isTemplate || image.symbolConfiguration != nil
                ? image.withSymbolConfiguration(.init(paletteColors: [color])) ?? image : image
            icon.image = Self.fitted(tinted, in: size)
        } else {
            icon.image = NSImage(size: NSSize(width: size, height: size))
        }
        icon.bounds = CGRect(x: 0, y: (Self.font.capHeight - size) / 2, width: size, height: size)
        text.append(NSAttributedString(attachment: icon))
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 0
        if row.badge != nil || row.shortcut != nil { paragraph.tabStops = [NSTextTab(textAlignment: .right, location: badgeStop)] }
        var title = "\u{2009}" + String(repeating: "\u{2009}", count: 2) + row.title
        if row.badge != nil || row.shortcut != nil { title += "\t" }
        text.append(NSAttributedString(string: title, attributes: [.font: Self.font, .foregroundColor: color]))
        if let shortcut = row.shortcut {
            let dim: NSColor = highlighted ? .selectedMenuItemTextColor.withAlphaComponent(0.75) : .tertiaryLabelColor
            text.append(NSAttributedString(string: shortcut, attributes: [.font: Self.font, .foregroundColor: dim]))
        }
        if let badge = row.badge {
            let pill = NSTextAttachment()
            let image = Self.pill(badge, highlighted: highlighted)
            pill.image = image
            pill.bounds = CGRect(x: 0, y: (Self.font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            text.append(NSAttributedString(attachment: pill))
        }
        text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
        item.attributedTitle = text
    }

    /// A row's shortcut to draw, passed as its tooltip when it starts with a modifier symbol.
    private static func shortcut(of item: NSMenuItem) -> String? {
        guard let tip = item.toolTip, let first = tip.first, "⌃⌥⇧⌘".contains(first) else { return nil }
        return tip
    }

    private static func fitted(_ image: NSImage, in side: CGFloat) -> NSImage {
        let s = image.size
        guard s.width > 0, s.height > 0 else { return image }
        let scale = min(side / s.width, side / s.height, 1)
        let drawn = NSSize(width: s.width * scale, height: s.height * scale)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            image.draw(in: NSRect(x: (rect.width - drawn.width) / 2, y: (rect.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
            return true
        }
    }

    /// A badge as Apple's menus draw one: a soft pill with small medium-weight text.
    private static func pill(_ text: String, highlighted: Bool) -> NSImage {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let fg: NSColor = highlighted ? .white : .secondaryLabelColor
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fg]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let size = NSSize(width: ceil(textSize.width) + 14, height: 16)
        return NSImage(size: size, flipped: false) { rect in
            (highlighted ? NSColor.white.withAlphaComponent(0.22) : NSColor.labelColor.withAlphaComponent(0.10)).setFill()
            NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
            (text as NSString).draw(at: NSPoint(x: (rect.width - textSize.width) / 2, y: (rect.height - textSize.height) / 2), withAttributes: attrs)
            return true
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlightedRow?.needsDisplay = true
        highlightedRow = item?.view
        highlightedRow?.needsDisplay = true
        if let previous = highlightedItem, previous !== item { render(previous, highlighted: false) }
        highlightedItem = item
        if let item { render(item, highlighted: true) }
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
struct ExtensionIconImage: View {
    let ext: EngineExtension
    let state: EngineActionState?
    var size: CGFloat = 16

    var body: some View {
        if let icon = state?.icon ?? ext.icon {
            Image(decorative: icon, scale: CGFloat(icon.width) / size)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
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

/// The puzzle piece: extensions, captures, Boosts and more for this page, as tiles (PagePanel).
struct ExtensionsMenu: View {
    @Environment(Browser.self) private var browser
    @Environment(\.iconButtonRadius) private var radius
    @State private var anchor = PopupAnchor()
    @State private var isPresented = false
    @State private var hovering = false

    var body: some View {
        Button { isPresented.toggle() } label: {
            SiteIconSwap(trigger: browser.siteIconPulse) {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
                .frame(width: radius > 6 ? 26 : 24, height: radius > 6 ? 26 : 24)
                .background(hovering || isPresented ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: radius, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .background(AnchorView(anchor: anchor))
        .background(SiteIconAnchor(browser: browser))
        .help("Extensions and page tools")
        .accessibilityLabel("Extensions and page tools")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            PagePanel(anchor: anchor) { isPresented = false }
                .environment(browser)
        }
    }
}

// MARK: - Favourites

/// The Space's favourites, the ones every Space shows and its own: a grid of site icons, like Arc's top row.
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
                .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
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
                    .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: { r in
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
            .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: { rect in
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
                Text(Preferences.keepsFavouritesToSpace ? String(localized: "One click away in this space.") : String(localized: "One click away in every space."))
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
            // Glass draws no fill of its own to brighten, so hovering lays a light wash over it.
            .overlay {
                if glass, hovering, !isLifted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(.white.opacity(0.08))
                        .allowsHitTesting(false)
                }
            }
            .animation(Motion.snappy, value: hovering)
            .shadow(color: .black.opacity(isCurrent && !glass ? 0.08 : 0), radius: 2, y: 1)
            .opacity(isLifted ? 0 : 1)
            .background { if isLifted { SunkenSlot(cornerRadius: 12, active: dragging.target?.isFavourite == true) } }
            .contentShape(.rect)
            .onTapGesture { browser.open(favorite) }
            // A tap gesture alone gives VoiceOver nothing to press.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(call == nil ? favorite.displayName : String(localized: "\(favorite.displayName), in a call"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { browser.open(favorite) }
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            .help(favorite.displayName)
            .appPreview(favorite.url, title: favorite.displayName, browser: browser, blocked: isLifted || isCurrent)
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
                let space = browser.currentSpace
                if favorite.spaceID == nil {
                    Button("Show Only in \(space.name)", systemImage: space.symbol) {
                        withAnimation(Motion.snappy) { browser.library.keepFavorite(favorite, to: space) }
                    }
                    .disabled(space.isPrivate)
                } else {
                    Button("Show in Every Space", systemImage: "square.stack") {
                        withAnimation(Motion.snappy) { browser.library.keepFavorite(favorite, to: nil) }
                    }
                }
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
    @State private var hovered: UUID?
    /// The icons' layout, which also says which one the pointer is on.
    private static let iconSize: CGFloat = 22
    private static let iconGap: CGFloat = 2
    private static let edge: CGFloat = 4

    /// The space whose icon is nearest to `point` in the capsule, so there's no dead spot between two
    /// icons or at the ends for the hover to drop out in.
    private func space(at point: CGPoint?) -> UUID? {
        let spaces = browser.shownSpaces
        guard let point, !spaces.isEmpty else { return nil }
        let i = Int(((point.x - Self.edge + Self.iconGap / 2) / (Self.iconSize + Self.iconGap)).rounded(.down))
        return spaces[min(max(i, 0), spaces.count - 1)].id
    }

    var body: some View {
        HStack(spacing: Self.iconGap) {
            ForEach(Array(browser.shownSpaces.enumerated()), id: \.element.id) { i, s in
                let selected = s.id == browser.selectedSpaceID
                Button { withAnimation(Motion.spring) { browser.selectSpace(s) } } label: {
                    // Every space shows its icon, like Arc; the ones you're not in are dimmed.
                    Image(systemName: s.symbol)
                        .font(.system(size: 12))
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .opacity(selected ? 1 : hovered == s.id ? 0.8 : 0.45)
                        // The switcher is a capsule, so each icon's hover shape is a circle.
                        // One circle that fades: swapping its fill for a clear one got stuck halfway on glass.
                        .background { Circle().fill(.primary).opacity(hovered == s.id ? 0.12 : 0) }
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .animation(Motion.snappy, value: hovered)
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
                .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
                    dragging.spaceFrames[s.id] = $0
                }
                .onDisappear { dragging.spaceFrames[s.id] = nil }
                .help(i < 9 ? "\(s.name) (⌃\(i + 1))" : s.name)
                .popover(isPresented: Binding(get: { theming == s.id }, set: { if !$0 { theming = nil } }), arrowEdge: .bottom) {
                    SpaceThemeEditor(space: s) { browser.scheduleSave() }
                }
                .contextMenu {
                    // macOS 27 leaves a menu's icons out unless asked.
                    Group {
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
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        // Match the compact rail: one quiet capsule around the space icons, rather than a fill
        // that makes each icon look like a separate tab.
        .padding(Self.edge)
        // One tracker for the whole capsule. A hover per icon flickered: each icon lost it to the
        // tooltip opening, to the gap beside it, and to its own circle's corners.
        .background { PointerTracker { hovered = space(at: $0) } }
        // The glass sits behind the icons, not around them: glass re-tints what's inside it, so the
        // hover circle came out strong one moment and barely there the next.
        .background {
            if browser.liquidGlass(for: .spaceSwitcher) {
                Color.clear.liquidGlass(true, in: .capsule)
            } else {
                Capsule().fill(.primary.opacity(0.06))
            }
        }
        .animation(Motion.snappy, value: browser.selectedSpaceID)
    }
}

/// Reports where the pointer is in this view (top-left origin), or nil once it has left. A tooltip
/// opening makes AppKit say the mouse left while it's still there, so leaving only counts when the
/// mouse really is outside; until then this keeps looking.
private struct PointerTracker: NSViewRepresentable {
    let moved: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }
    func updateNSView(_ view: Tracker, context: Context) { view.moved = moved }

    final class Tracker: NSView {
        var moved: ((CGPoint?) -> Void)?
        private var leaving: Task<Void, Never>?

        override var isFlipped: Bool { true }
        // Only watches: clicks, drags and menus go to the icons.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) { report(event) }
        override func mouseMoved(with event: NSEvent) { report(event) }

        private func report(_ event: NSEvent) {
            leaving?.cancel()
            moved?(convert(event.locationInWindow, from: nil))
        }

        override func mouseExited(with event: NSEvent) {
            leaving?.cancel()
            leaving = Task { [weak self] in
                while let self, self.holdsMouse {
                    try? await Task.sleep(for: .milliseconds(80))
                    if Task.isCancelled { return }
                }
                self?.moved?(nil)
            }
        }

        private var holdsMouse: Bool {
            guard let window, NSApp.isActive else { return false }
            return bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }
}

/// The sidebar's tools menu — quick open, existing tabs, new space, private tab, archive, library,
/// settings — shared by the full sidebar's bottom row and the compact rail, so both stay in reach.
struct SidebarToolsMenu: View {
    @Environment(Browser.self) private var browser
    var size: CGFloat = 28
    @State private var hovering = false

    /// Existing tabs stay in their own privacy context: a regular window never lists private tabs.
    private var tabSpaces: [Space] {
        browser.library.spaces.filter { $0.isPrivate == browser.currentSpace.isPrivate && !$0.allTabs.isEmpty }
    }

    var body: some View {
        // The icon is drawn here with the menu invisible on top: a menu is an AppKit control, which snaps
        // to whole pixels as it's scaled, so growing the menu itself made the icon hop up and down.
        Image(systemName: "slider.horizontal.3")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .scaleEffect(hovering && !Motion.reduced ? 1.15 : 1)
            .frame(width: size, height: 26)
            .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                        in: .rect(cornerRadius: 6, style: .continuous))
            .accessibilityHidden(true)
            // A menu keeps the mouse to itself, so `onHover` never fires on it.
            .background {
                PointerTracker { point in
                    guard hovering != (point != nil) else { return }
                    withAnimation(Motion.snappy) { hovering = point != nil }
                }
            }
            .overlay { menu }
            .help("Spaces and more")
    }

    private var menu: some View {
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
            // An empty picture: nothing to see, but a full button to press. Fading or masking the menu
            // instead stops it opening.
            Image(nsImage: NSImage(size: NSSize(width: size, height: 26)))
        }
        // The sliders control is a plain tool button, not a configurable Liquid Glass element.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel("Spaces and more")
    }

    private func open(site address: String) {
        guard let url = URL(string: address) else { return }
        browser.openDestination(url)
    }
}

/// The compact rail's space switcher: the full sidebar's dots stacked vertically to fit the narrow
/// rail. Click a dot to switch space; drag a tab onto one to move it there, as in the full sidebar.
struct RailSpaceSwitcher: View {
    /// The rail's pill width (22 pt dots plus 4 pt either side); the rail's other pills match it.
    static let width: CGFloat = 30
    @Environment(Browser.self) private var browser
    @Environment(SidebarDragging.self) private var dragging
    /// The space whose theme popover is open, from its right-click menu.
    @State private var theming: UUID?
    @State private var hovered: UUID?
    private static let iconSize: CGFloat = 22
    private static let iconGap: CGFloat = 2
    private static let topEdge: CGFloat = 5

    /// The space whose icon is nearest to `point` in the pill, as in the full sidebar's switcher.
    private func space(at point: CGPoint?) -> UUID? {
        let spaces = browser.shownSpaces
        guard let point, !spaces.isEmpty else { return nil }
        let i = Int(((point.y - Self.topEdge + Self.iconGap / 2) / (Self.iconSize + Self.iconGap)).rounded(.down))
        return spaces[min(max(i, 0), spaces.count - 1)].id
    }

    var body: some View {
        VStack(spacing: Self.iconGap) {
            ForEach(Array(browser.shownSpaces.enumerated()), id: \.element.id) { i, s in
                let selected = s.id == browser.selectedSpaceID
                Button { withAnimation(Motion.spring) { browser.selectSpace(s) } } label: {
                    // Every space shows its icon, like Arc; the ones you're not in are dimmed.
                    Image(systemName: s.symbol)
                        .font(.system(size: 12))
                        .frame(width: Self.iconSize, height: Self.iconSize)
                        .opacity(selected ? 1 : hovered == s.id ? 0.8 : 0.45)
                        .background { Circle().fill(.primary).opacity(hovered == s.id ? 0.12 : 0) }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.primary)
                .animation(Motion.snappy, value: hovered)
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
                .onGeometryChange(for: CGRect.self) { $0.sidebarFrame } action: {
                    dragging.spaceFrames[s.id] = $0
                }
                .onDisappear { dragging.spaceFrames[s.id] = nil }
                .help(i < 9 ? "\(s.name) (⌃\(i + 1))" : s.name)
                .popover(isPresented: Binding(get: { theming == s.id }, set: { if !$0 { theming = nil } }), arrowEdge: .trailing) {
                    SpaceThemeEditor(space: s) { browser.scheduleSave() }
                }
                .contextMenu {
                    // macOS 27 leaves a menu's icons out unless asked.
                    Group {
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
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        // A vertical pill behind the dots, so the switcher reads as one control in the rail.
        .padding(.vertical, Self.topEdge)
        .padding(.horizontal, 4)
        .frame(width: Self.width)
        .background { PointerTracker { hovered = space(at: $0) } }
        // The glass goes behind the icons, for the reason given in `SpaceSwitcher`.
        .background {
            if browser.liquidGlass(for: .spaceSwitcher) {
                Color.clear.liquidGlass(true, in: .capsule)
            } else {
                Capsule().fill(.primary.opacity(0.06))
            }
        }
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

    /// The same set as it shows now. A stored setting doesn't carry an animation; this does.
    @State private var open: Set<String> = []

    private var expanded: Set<String> { Set(expandedRaw.split(separator: ",").map(String.init)) }

    var body: some View {
        // A tool with nothing to show (Radar with no servers running) hides its card.
        let tools = browser.library.workbench.sidebarTools.filter { !($0.sidebarIsEmpty?() ?? false) }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tools) { tool in
                ToolCard(tool: tool, isExpanded: open.contains(tool.id)) { toggle(tool.id) }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.spring, value: tools.map(\.id))
        // What was open last time, without opening it in front of you.
        .onAppear { open = expanded }
        .onChange(of: expandedRaw) { if open != expanded { withAnimation(Motion.dock) { open = expanded } } }
    }

    private func toggle(_ id: String) {
        // Animated from here rather than on this view, so everything the fold moves (the agent card above,
        // the tab list) travels with it instead of jumping to its new place.
        withAnimation(Motion.dock) {
            if open.contains(id) { open.remove(id) } else { open.insert(id) }
        }
        expandedRaw = open.sorted().joined(separator: ",")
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
    /// The section's own height, so the card can unroll over it.
    @State private var sectionHeight: CGFloat = 0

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
                    if let summary = tool.sidebarSummary {
                        summary().opacity(isExpanded ? 0 : 1).accessibilityHidden(isExpanded)
                    }
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? String(localized: "Collapse \(tool.title)") : String(localized: "Show \(tool.title)"))
            .contextMenu {
                if tool.panel != nil { Button("Open in Panel") { browser.showPanel(tool.id) } }
                Button("Remove from Sidebar") { browser.library.workbench.toggleSidebar(tool.id) }
            }
            if let view = tool.sidebar {
                // The rows stay where they are and the card opens over them, so nothing slides across
                // the title and one movement carries the card, its rows and whatever sits above it.
                view()
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sectionHeight = $0 }
                    .frame(height: isExpanded ? sectionHeight : 0, alignment: .top)
                    .opacity(isExpanded ? 1 : 0)
                    .clipped()
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)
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
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
    }
}



// MARK: - Compact rail versions of the full sidebar's favourites, agent card and tool cards

/// The favourites grid in the compact rail: a stack of cards, the first on top and the next few
/// peeking out under it. Resting the pointer on it fans the stack out into a column to pick from, over the
/// tabs below: they stay where they are.
private struct RailFavorites: View {
    @Environment(Browser.self) private var browser
    @AppStorage(RailShows.favoritesKey) private var shown = true
    @State private var expanded = false
    @State private var hovering = false
    private static let tile: CGFloat = 36
    /// How much of each card behind shows under the one in front, and how many show at all.
    private static let peek: CGFloat = 4
    private static let shownBehind = 2

    var body: some View {
        let favorites = browser.sortedFavorites
        if shown, !favorites.isEmpty {
            VStack(spacing: 4) {
                // The pile's own room, whether or not it's fanned out.
                Color.clear
                    .frame(width: Self.tile, height: pileHeight(favorites.count))
                    .overlay(alignment: .top) { stack(favorites) }
                    .zIndex(1)
                Divider().frame(width: 24).padding(.vertical, 4)
            }
            .zIndex(1)
        }
    }

    private func pileHeight(_ count: Int) -> CGFloat {
        Self.tile + Self.peek * CGFloat(min(count - 1, Self.shownBehind)) + 4
    }

    private func stack(_ favorites: [Favorite]) -> some View {
        VStack(spacing: expanded ? 4 : Self.peek - Self.tile) {
            ForEach(Array(favorites.enumerated()), id: \.element.id) { i, fav in
                let depth = expanded ? 0 : CGFloat(min(i, Self.shownBehind + 1))
                // Collapsed, the cards behind are blank: only their edges peek out under
                // the front one, so the stack reads as one neat pile.
                RailFavoriteTile(favorite: fav, stacked: !expanded, ghost: !expanded && i > 0, depth: depth)
                    .scaleEffect(1 - depth * 0.12, anchor: .bottom)
                    .opacity(expanded || i <= Self.shownBehind ? 1 : 0)
                    .zIndex(Double(favorites.count - i))
                    .allowsHitTesting(expanded || i == 0)
            }
        }
        .padding(.vertical, 2)
        // Closed, the cards that don't show would still reach down over the tabs and take their pointer.
        .frame(height: expanded ? nil : pileHeight(favorites.count), alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(PanelFill())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                .padding(.horizontal, -3)
                .padding(.vertical, -1)
                .opacity(expanded ? 1 : 0)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "RailFavoritesForceOpen") { hovering = true } }
        #endif
        // Not for a pointer only passing through on its way to a tab.
        .task(id: hovering) {
            if hovering { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled, expanded != hovering else { return }
            withAnimation(Motion.spring) { expanded = hovering }
        }
        .help(expanded ? "" : String(localized: "Favourites"))
    }
}

private struct RailFavoriteTile: View {
    @Environment(Browser.self) private var browser
    let favorite: Favorite
    /// Part of the collapsed stack: drawn solid, so the cards behind don't show through.
    var stacked = false
    /// A card behind the front one in the collapsed stack: no icon, only its edge shows.
    var ghost = false
    var depth: CGFloat = 0
    @State private var hovering = false

    private var isCurrent: Bool {
        guard let tab = browser.currentTab else { return false }
        return tab.favoriteID == favorite.id || tab.url.map(URLNormalizer.key(for:)) == URLNormalizer.key(for: favorite.url)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        FaviconView(url: favorite.url, size: 18, chip: true, letter: favorite.customName ?? favorite.title)
            .opacity(ghost ? 0 : 1)
            .frame(width: 36, height: 36)
            .background {
                if stacked {
                    shape.fill(.thickMaterial)
                    shape.fill(.primary.opacity(ghost ? 0.05 + depth * 0.015 : (hovering ? 0.10 : 0.07)))
                    shape.strokeBorder(.primary.opacity(0.07), lineWidth: 0.5)
                } else {
                    shape.fill(isCurrent ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovering ? 0.09 : 0.05)))
                }
            }
            .compositingGroup()
            .shadow(color: .black.opacity(stacked && !ghost ? 0.12 : 0), radius: 1, y: 0.5)
            .contentShape(.rect)
            .onTapGesture { browser.open(favorite) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(favorite.displayName)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { browser.open(favorite) }
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            .help(favorite.displayName)
            .contextMenu {
                Button("Open in New Tab", systemImage: "plus.square.on.square") { browser.newTab(url: favorite.url, in: browser.currentSpace, source: .bookmark) }
                Divider()
                Button("Remove from Favourites", systemImage: "star.slash", role: .destructive) {
                    withAnimation(Motion.snappy) { browser.removeFavorite(favorite) }
                }
            }
    }
}

/// The agent card in the compact rail: the agent's icon with its live dot. Clicking shows the
/// agent's tab; the stop button under it stops every agent.
private struct RailAgentTile: View {
    @Environment(Browser.self) private var browser
    @AppStorage(RailShows.agentKey) private var shown = true
    private static let stopSize: CGFloat = 20
    private var agents: AgentBridge { browser.library.agents }

    var body: some View {
        if shown, agents.isEnabled, agents.isActing || !agents.requests.isEmpty, let step = agents.currentStep ?? agents.requests.first.map({
            AgentBridge.Step(caller: $0.caller, tabID: nil, text: String(localized: "Waiting for you"), at: $0.at)
        }) {
            let text = agents.requests.isEmpty ? step.text : String(localized: "Waiting for you to allow")
            VStack(spacing: 6) {
                Button { withAnimation(Motion.snappy) { agents.watch(in: browser) } } label: {
                    AgentIcon(caller: step.caller, size: 16)
                        .overlay(alignment: .bottomTrailing) { AgentLiveDot() }
                        .frame(width: 26, height: 26)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("\(AgentIdentity.displayName(step.caller)) is driving: \(text). Click to watch.")
                AgentCardButton(symbol: "stop.fill", help: String(localized: "Stop all agents"), stops: true, size: Self.stopSize) {
                    withAnimation(Motion.snappy) { agents.stopAll() }
                }
            }
            .padding(.top, 5)
            // The same room under the button as beside it, so it sits evenly in the capsule's round end.
            .padding(.bottom, (RailSpaceSwitcher.width - Self.stopSize) / 2)
            .frame(width: RailSpaceSwitcher.width)
            .background { if !browser.liquidGlass(for: .radar) { Capsule().fill(.primary.opacity(0.06)) } }
            .liquidGlass(browser.liquidGlass(for: .radar), in: .capsule)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The tool cards (Radar's dev servers, say) in the compact rail: the tool's icon with its status
/// summary under it. Clicking opens the tool's full section in a popover beside the rail.
private struct RailToolTiles: View {
    @Environment(Browser.self) private var browser
    @AppStorage(RailShows.hiddenToolsKey) private var hiddenTools = ""

    var body: some View {
        let hidden = RailShows.hidden(hiddenTools)
        let tools = browser.library.workbench.sidebarTools
            .filter { !hidden.contains($0.id) && !($0.sidebarIsEmpty?() ?? false) }
        VStack(spacing: 6) {
            ForEach(tools) { RailToolTile(tool: $0) }
        }
        .animation(Motion.spring, value: tools.map(\.id))
    }
}

private struct RailToolTile: View {
    @Environment(Browser.self) private var browser
    let tool: Tool
    @State private var hovering = false
    @State private var isPresented = false

    /// Radar's servers, counted: the rail has no room for a light per server.
    private var status: (running: Int, stopped: Int)? {
        guard tool.id == "radar" else { return nil }
        let servers = RadarStore.shared.servers
        let up = servers.filter(\.isUp).count
        return (up, servers.count - up)
    }

    var body: some View {
        let glass = tool.id == "radar" && browser.liquidGlass(for: .radar)
        Button { isPresented.toggle() } label: {
            VStack(spacing: 5) {
                Image(systemName: tool.symbol).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(height: 16)
                if let status { RailCountDot(count: status.running, warning: status.stopped > 0) }
            }
            .padding(.vertical, 7)
            .frame(width: RailSpaceSwitcher.width)
            .background {
                if !glass {
                    Capsule().fill(.primary.opacity(hovering || isPresented ? 0.10 : 0.06))
                }
            }
            .liquidGlass(glass, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(status.map { String(localized: "\(tool.title): \($0.running) running") + ($0.stopped > 0 ? String(localized: ", \($0.stopped) stopped") : "") } ?? tool.title)
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(tool.title).font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).padding(.top, 10)
                if let view = tool.sidebar { view().padding(.horizontal, 4).padding(.bottom, 8) }
            }
            .frame(width: 260, alignment: .leading)
        }
        .contextMenu {
            if tool.panel != nil { Button("Open in Panel") { browser.showPanel(tool.id) } }
            Button("Remove from Sidebar") { browser.library.workbench.toggleSidebar(tool.id) }
        }
    }
}

/// A status dot carrying a count: green while everything runs, orange when something stopped.
private struct RailCountDot: View {
    let count: Int
    let warning: Bool

    var body: some View {
        Text("\(count)")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            // Dark text on these bright fills: white on orange (or green) is hard to read.
            .foregroundStyle(.black.opacity(0.8))
            .padding(.horizontal, 4)
            .frame(minWidth: 15, minHeight: 15)
            .background(warning ? Color.orange : Color.green, in: .capsule)
            .contentTransition(.numericText())
            .animation(Motion.snappy, value: count)
    }
}

/// A folder in the compact rail. Its tile has a small chevron that says whether it's open, and a
/// live folder's unread count while it's closed.
private struct RailFolderIcon: View {
    @Environment(Browser.self) private var browser
    let folder: PinnedFolder?
    let space: Space
    @State private var hovering = false

    var body: some View {
        let open = folder?.isOpen ?? false
        VStack(spacing: 1) {
            Group {
                if let live = folder?.live {
                    LiveFolderIcon(kind: live.kind, isOpen: open)
                } else {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .symbolEffect(.bounce.down, options: .speed(1.6), value: open)
                }
            }
            .frame(width: 18, height: 18)
            .overlay(alignment: .topTrailing) {
                if let live = folder?.live, live.unreadCount > 0, !open {
                    Text("\(live.unreadCount)")
                        .font(.system(size: 8, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 12, minHeight: 12)
                        .background(Color.accentColor, in: .capsule)
                        .offset(x: 7, y: -5)
                }
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 7, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(open ? 0 : -90))
        }
        .frame(width: 36, height: 34)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.primary.opacity(hovering ? 0.08 : (open ? 0.04 : 0)))
        }
        .contentShape(.rect)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .onTapGesture { toggle() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder?.name ?? String(localized: "Folder"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { toggle() }
        .help(folder.map { $0.isOpen ? String(localized: "Close \($0.name)") : String(localized: "Open \($0.name)") } ?? String(localized: "Folder"))
        .contextMenu {
            if let folder {
                Button(folder.isOpen ? String(localized: "Close Folder") : String(localized: "Open Folder"), systemImage: "folder") { toggle() }
                Button("Show in Full Sidebar", systemImage: "sidebar.leading") { browser.tabDensity = .comfortable }
            }
        }
    }

    private func toggle() {
        guard let folder else { return }
        withAnimation(Motion.quick) { browser.library.setPinnedFolder(folder.id, open: !folder.isOpen, in: space) }
        if !folder.isOpen, folder.live != nil { browser.library.refreshLiveFolderIfStale(folder.id, in: space) }
    }
}

/// A little picture per capture: the page as a grey sheet, the part captured outlined.
struct CaptureGlyph: View {
    let kind: CaptureKind

    var body: some View {
        let sheet = Color.primary.opacity(0.22)
        let dash = StrokeStyle(lineWidth: 1, dash: [2, 1.5])
        ZStack {
            switch kind {
            case .area:
                RoundedRectangle(cornerRadius: 2.5).fill(sheet).frame(width: 28, height: 20)
                RoundedRectangle(cornerRadius: 1.5).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    .frame(width: 16, height: 11).offset(x: 3, y: 2)
            case .visible:
                RoundedRectangle(cornerRadius: 2.5).fill(sheet).frame(width: 28, height: 20)
                RoundedRectangle(cornerRadius: 2.5).strokeBorder(lineWidth: 2).frame(width: 28, height: 20)
            case .fullPage:
                RoundedRectangle(cornerRadius: 2).strokeBorder(style: dash).frame(width: 20, height: 24)
                RoundedRectangle(cornerRadius: 2.5).fill(sheet).frame(width: 26, height: 14)
                RoundedRectangle(cornerRadius: 2.5).strokeBorder(lineWidth: 2).frame(width: 26, height: 14)
            case .element:
                RoundedRectangle(cornerRadius: 2.5).fill(sheet.opacity(0.6)).frame(width: 28, height: 20)
                VStack(spacing: 2) {
                    RoundedRectangle(cornerRadius: 1).fill(sheet).frame(width: 22, height: 3)
                    RoundedRectangle(cornerRadius: 2).fill(sheet).frame(width: 22, height: 9)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.5))
                }
            }
        }
    }
}

/// What the collapsed sidebar shows, set apart from the expanded one (Settings › Appearance › Collapsed
/// sidebar shows). Everything starts shown.
enum RailShows {
    static let favoritesKey = "rail.showsFavorites"
    static let agentKey = "rail.showsAgent"
    static let downloadsKey = "rail.showsDownloads"
    /// Tool ids, comma-separated, kept out of the rail.
    static let hiddenToolsKey = "rail.hiddenTools"

    static func hidden(_ raw: String) -> Set<String> { Set(raw.split(separator: ",").map(String.init)) }

    static func setting(_ id: String, shown: Bool, in raw: String) -> String {
        var set = hidden(raw)
        if shown { set.remove(id) } else { set.insert(id) }
        return set.sorted().joined(separator: ",")
    }
}
