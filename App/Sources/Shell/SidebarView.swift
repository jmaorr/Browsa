import SwiftUI
import BrowserCore
import Suggest

/// The sidebar on a wide screen (iPad landscape, the Duo unfolded) and sliding over the page in iPad
/// portrait. Top to bottom, as on the Mac: address, favourites, pinned tabs and folders, a divider,
/// New Tab, Today's tabs, then the Space switcher and a "…" menu.
struct SidebarView: View {
    @Environment(BrowserState.self) private var browser
    /// Off when the bottom bar has the address.
    var showsAddress = true

    /// How far a tab travels on arriving from another space. A short move, faded in, reads as one
    /// sweep with the list leaving instead of each row crossing the whole sidebar.
    private static let cascadeDistance: CGFloat = 140
    /// How far the tab list has followed a sideways swipe towards the next or previous Space.
    @State private var swipeOffset: CGFloat = 0
    @State private var sidebarWidth: CGFloat = SidebarWidth.standard
    @State private var favoritesHeight: CGFloat = 0
    /// Three rows of favourites and the top of a fourth. Any more scroll within that, so they never
    /// squeeze the tabs out.
    @ScaledMetric(relativeTo: .body) private var favoritesLimit: CGFloat = 226
    /// Room inside the favourites' scrolling area for the lit tile's shadow, which it would cut off.
    private static let shadowRoom: CGFloat = 8

    var body: some View {
        let space = browser.currentSpace
        VStack(alignment: .leading, spacing: 12) {
            if showsAddress {
                addressButton
                    .padding(.horizontal, 12)
            }

            // The same in every Space, so they stay put while the tabs scroll and the Spaces change.
            if !browser.sortedFavorites.isEmpty {
                ScrollView {
                    FavoriteTiles()
                        .padding(.vertical, Self.shadowRoom)
                        .padding(.horizontal, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { favoritesHeight = $0 }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(favoritesHeight, favoritesLimit))
                .softScrollEdges(16)
                // The room is for the shadow, not more space round the tiles.
                .padding(.vertical, 2 - Self.shadowRoom)
            }

            // The list follows a swipe inside its own slot, clipped there, so its rows never slide out
            // over the page.
            ZStack {
                spaceTabs(space)
            }
            .clipped()

            HStack(spacing: 4) {
                SpaceSwitcher(selectedFill: AnyShapeStyle(TabRow.selectedFill.opacity(0.7)))
                Spacer(minLength: 0)
                moreMenu
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 12)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
        // A sideways swipe anywhere on the sidebar moves to the next or previous Space, as two
        // fingers do on the Mac: fingers to the left bring in the Space to the right.
        .gesture(SpaceSwipeGesture { dx in
            swipeOffset = neighbour(towards: dx) == nil ? dx * 0.25 : dx
        } onEnd: { dx, velocity in
            finishSwipe(dx: dx, velocity: velocity)
        })
        .sensoryFeedback(.selection, trigger: browser.selectedSpaceID)
    }

    /// The Space a swipe this way leads to, if there is one. Fingers moving left (negative) bring
    /// in the next Space; there's no wrapping round at either end.
    private func neighbour(towards dx: CGFloat) -> Space? {
        guard dx != 0, let i = browser.spaces.firstIndex(where: { $0.id == browser.selectedSpaceID }) else { return nil }
        let j = dx < 0 ? i + 1 : i - 1
        return browser.spaces.indices.contains(j) ? browser.spaces[j] : nil
    }

    private func finishSwipe(dx: CGFloat, velocity: CGFloat) {
        let far = abs(dx) > min(sidebarWidth * 0.3, 90) || (abs(velocity) > 500 && abs(dx) > 20)
        if far, let next = neighbour(towards: dx) {
            // Together, so the zero is the new list's. The old one keeps its offset and leaves from there.
            withAnimation(Motion.spring) {
                swipeOffset = 0
                browser.selectSpace(next)
            }
        } else {
            withAnimation(Motion.spring) { swipeOffset = 0 }
        }
    }

    /// Everything that changes with the space: pinned, New Tab and Today, scrolling together.
    private func spaceTabs(_ space: Space) -> some View {
        let pinnedCount = browser.pinnedRows(in: space).count
        let today = space.listedToday
        let reorder: ReorderAction = { ids, before in
            // Looked up again: tabs can come and go during a drag.
            let tabs = space.listedToday
            let from = IndexSet(ids.compactMap { id in tabs.firstIndex { $0.id == id } })
            guard !from.isEmpty else { return }
            let to = before.flatMap { id in tabs.firstIndex { $0.id == id } } ?? tabs.count
            withAnimation(Motion.snappy) { browser.moveListedToday(in: space, fromOffsets: from, toOffset: to) }
        }
        // A stack, not a `List`: a list takes the favourites for one row, so a long press on any tile showed the
        // first tile's menu, and none of them could be dragged.
        return ScrollView {
            LazyVStack(spacing: 2) {
                if pinnedCount > 0 {
                    PinnedList(space: space, mode: .sidebar)
                    Divider()
                        .frame(height: TabRow.pitch - 2)
                }
                newTabRow(space)
                // Today as listed: tabs a favourite tile owns show on the tile instead.
                ReorderableItems(items: today, move: reorder) { tab in
                    TabRow(tab: tab, selected: tab.id == space.selectedTabID)
                        .spaceCascade(index: (today.firstIndex { $0.id == tab.id } ?? 0) + pinnedCount,
                                      distance: Self.cascadeDistance, spaceSwitch: browser.lastSpaceSwitch)
                }
            }
            .reorders(BrowserTab.self, move: reorder)
            .padding(.top, 1)
            // Inside the scrolling area, so it doesn't cut off the selected tab's shadow.
            .padding(.bottom, 6)
            .padding(.horizontal, 12)
        }
        // Clear of the grabber on the sidebar's edge.
        .contentMargins(.trailing, 9, for: .scrollIndicators)
        .softScrollEdges()
        // The swipe moves this space's list, not whichever list is showing: on release the old one leaves
        // from where the finger left it, and the new one starts in place.
        .offset(x: swipeOffset)
        .opacity(1 - min(abs(swipeOffset) / max(sidebarWidth, 1), 1) * 0.6)
        // A new list per space, so its rows arrive fresh and the old ones leave together.
        .id(space.id)
        .transition(SpaceListChange(browser: browser))
        .frame(maxHeight: .infinity)
        // Tabs moving between spaces stay inside the sidebar, and run right up to its edge.
        .clipped()
    }

    private func newTabRow(_ space: Space) -> some View {
        Button { browser.presentNewTab() } label: {
            // Spaced as a tab's icon and title are, so the two line up.
            HStack(spacing: 10) {
                Image(systemName: "plus").frame(width: 20).accessibilityHidden(true)
                Text(space.isPrivate ? "New Private Tab" : "New Tab")
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: TabRow.pitch - 2, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .contextMenu {
            NewTabMenu()
            Divider()
            Button("Clear Tabs", systemImage: "xmark.circle") {
                withAnimation(Motion.snappy) { browser.clearToday() }
            }
            .disabled(space.listedToday.filter { $0.id != space.selectedTabID }.isEmpty)
        }
    }

    /// New Space, New Private Tab, Archived Tabs, Settings.
    private var moreMenu: some View {
        Menu {
            Button("New Space", systemImage: "plus.rectangle.on.rectangle") {
                withAnimation(Motion.spring) { _ = browser.addSpace() }
            }
            Button("New Private Tab", systemImage: "eye.slash") {
                browser.newTab(url: nil, isPrivate: true)
                browser.presentAddressEditor()
            }
            Button("Archived Tabs", systemImage: "archivebox") { browser.isArchivePresented = true }
            Button("Settings", systemImage: "gearshape") { browser.isSettingsPresented = true }
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
        .accessibilityLabel("More")
        .accessibilityHint("New Space, private tab, archived tabs and settings.")
    }

    private var addressButton: some View {
        Button { browser.presentAddressEditor() } label: {
            HStack(spacing: 8) {
                if browser.currentSpace.isPrivate {
                    Image(systemName: "eye.slash").foregroundStyle(.secondary).accessibilityLabel("Private")
                }
                if let url = browser.currentTab?.url {
                    FaviconView(url: url, size: 18)
                    Text(URLNormalizer.displayHost(url)).lineLimit(1)
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    Text("Search or enter address").lineLimit(1).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if let tab = browser.currentTab, tab.url != nil { ReloadButton(tab: tab) }
            }
            .font(.callout)
            .frame(minHeight: 44)
            .padding(.horizontal, 14)
            .overlay(alignment: .bottom) { if let tab = browser.currentTab { LoadingStrip(tab: tab) } }
            .clipShape(.capsule)
            .glassEffect(.regular, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}

/// A Today tab's line in the sidebar.
struct TabRow: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab
    let selected: Bool
    @State private var renaming: BrowserTab?

    /// One tab's slot in the list: the same spacing as before.
    static let pitch: CGFloat = 44
    /// Solid white, or black in dark mode, so the selected tab lifts off the tinted sidebar.
    static let selectedFill = Color(.systemBackground)
    static let selectedShadow = 0.08

    var body: some View {
        Button { browser.select(tab) } label: {
            TabRowLabel(tab: tab, selected: selected, trailingRoom: selected ? 26 : 0)
        }
        .buttonStyle(.plain)
        // The current tab closes from its row, as on the Mac; others from the long-press menu.
        // (A sideways swipe on the sidebar changes Space, so rows don't swipe to close.)
        .overlay(alignment: .trailing) {
            if selected {
                Button { withAnimation(Motion.snappy) { browser.close(tab) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
                .accessibilityLabel("Close Tab")
                .transition(.opacity)
            }
        }
        .contextMenu { TabMenu(tab: tab) { renaming = tab } }
        .renameTabAlert($renaming)
        .accessibilityValue(selected ? "Current tab" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A Today tab's long-press menu, wherever the tab is shown.
struct TabMenu: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab
    /// Asks for a new name; the row showing the tab owns the prompt.
    var onRename: (() -> Void)? = nil

    var body: some View {
        if !tab.isPrivate {
            Button(tab.isPinned ? "Unpin" : "Pin", systemImage: tab.isPinned ? "pin.slash" : "pin") {
                withAnimation(Motion.snappy) { browser.togglePinned(tab) }
            }
        }
        if let url = tab.url, !tab.isPrivate {
            Button(browser.isFavorite(url) ? "Already a Favourite" : "Add to Favourites", systemImage: "star") {
                withAnimation(Motion.snappy) { browser.makeFavorite(tab) }
            }
            .disabled(browser.isFavorite(url))
        }
        if let onRename { Button("Rename", systemImage: "pencil", action: onRename) }
        if tab.url != nil {
            Button("Duplicate", systemImage: "plus.square.on.square") { browser.duplicate(tab) }
        }
        if let space = TabRules.space(containing: tab, in: browser.spaces) {
            MoveToSpaceMenu(tab: tab, from: space)
        }
        if let url = tab.url { ShareLink(item: url) }
        Divider()
        Button("Close", systemImage: "xmark", role: .destructive) { browser.close(tab) }
    }
}

/// A sideways pan on the sidebar, recognised only when it starts out sideways, so the tab list
/// still scrolls up and down and a long press still reorders.
private struct SpaceSwipeGesture: UIGestureRecognizerRepresentable {
    var onChange: (CGFloat) -> Void
    var onEnd: (_ dx: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: onChange(dx)
        case .ended: onEnd(dx, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: onEnd(0, 0)
        default: break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Mostly sideways at the start, or it's the list's scroll.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.5
        }

        /// Alongside the list's own scrolling, which can't move sideways anyway. Not alongside a row's press:
        /// a swipe that starts on a tab has to cancel it, or letting go would open that tab as well.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}
