import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// Traditional tabs across the top of the page. Pinned tabs come first, then Today's chips, with
/// hover previews and live drag regrouping. Address placement is independent: `.tabBar` keeps the
/// original current-chip editor, `.top` adds a navigation/address row inside this same bar, and
/// `.floating` leaves the chip row alone and floats the capsule over the page.
///
/// Top tabs keep the sidebar column closed; ⌘S switches to sidebar tabs rather than docking a
/// second tab strip. The left-edge peek is not offered in this layout.
struct TopTabBar: View {
    @Environment(Browser.self) private var browser
    /// The chip row's full height including its top padding (40 + 6).
    static let outerHeight: CGFloat = 46
    /// The optional navigation/address row, including its top padding (32 + 6).
    static let addressOuterHeight: CGFloat = 38

    static func height(for placement: AddressBarPlacement) -> CGFloat {
        outerHeight + (placement == .top ? addressOuterHeight : 0)
    }
    /// The chip being dragged, and the one it would land before, for the insertion mark.
    @State private var draggingID: UUID?
    @State private var targetID: UUID?
    @State private var place = ListScroll()
    /// The strip's width: how far tabs slide when the space changes.
    @State private var stripWidth: CGFloat = 0

    private var space: Space { browser.currentSpace }

    /// The pinned tabs of the space, flat: folders stay out of this chip list.
    private var pinnedTabs: [BrowserTab] {
        browser.pinnedRows(in: space).compactMap { row in
            row.isFolder ? nil : space.pinned.first { $0.id == row.id }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            tabRow
            if browser.addressBarPlacement == .top { addressRow }
        }
        // No bar-owned glass: the window's shared surface continues behind the controls and into
        // the page, keeping one color across the bar and frame. Only the selected chip carries glass.
        // Swiping sideways across the bar changes space, as in the sidebar.
        .background { SpaceSwipeArea { browser.selectAdjacentSpace($0) } }
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    private var tabRow: some View {
        let pinned = pinnedTabs, today = browser.todayRows(in: space)
        return HStack(spacing: 8) {
            // The window's traffic lights have exactly one owner: this topmost tab row.
            WindowButtons(isFullScreen: browser.isFullScreen)
                .frame(width: WindowButtons.width, height: 28)
            SidebarToolsMenu(size: 26)
            SpaceMenu()
            Divider().frame(height: 18)
            ZStack {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(pinned) { chip($0).spaceCascade(index: 0, distance: stripWidth, spaceSwitch: browser.lastSpaceSwitch) }
                        if !pinned.isEmpty, !today.isEmpty {
                            Divider().frame(height: 18).padding(.horizontal, 2)
                        }
                        ForEach(today) { chip($0).spaceCascade(index: 0, distance: stripWidth, spaceSwitch: browser.lastSpaceSwitch) }
                        TopBarButton(symbol: "plus", help: Shortcuts.shared.help(String(localized: "New Tab"), .newTab)) {
                            browser.showCommandBar(.newTab)
                        }
                        .spaceCascade(index: 0, distance: stripWidth, spaceSwitch: browser.lastSpaceSwitch)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                }
                .onScrollGeometryChange(for: [CGFloat].self) { g in
                    [g.contentOffset.x, max(0, g.contentSize.width - g.containerSize.width)]
                } action: { _, v in place.set(offset: v[0], maxOffset: v[1]) }
                .id(space.id)
                .transition(.spaceListChange)
            }
            // As in the sidebar: however the space changes, the old tabs slide out as the new ones slide in.
            .animation(Motion.spring, value: space.id)
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { stripWidth = $0 }
            .clipped()
            .scrollFade(place, axis: .horizontal)
            // A drag that ends anywhere but on a chip doesn't say so, and would leave its chip dimmed.
            .task(id: draggingID) {
                while draggingID != nil, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard NSEvent.pressedMouseButtons & 1 == 0 else { continue }
                    withAnimation(Motion.snappy) { draggingID = nil; targetID = nil }
                }
            }
            DownloadsButton()
            ExtensionsMenu()
        }
        .frame(height: 40)
        .padding(.top, 6)
        .padding(.horizontal, 10)
    }

    /// Top-tabs' optional address row lives inside TopTabBar rather than stacking CompactTopBar
    /// above it. The chip row owns the traffic lights and extensions, so this row starts with nav
    /// and doesn't duplicate those controls.
    private var addressRow: some View {
        HStack(spacing: 2) {
            SidebarIconButton(symbol: "chevron.backward", help: Shortcuts.shared.help(String(localized: "Back"), .back), enabled: browser.currentTab?.canGoBack == true) { browser.goBack() }
            SidebarIconButton(symbol: "chevron.forward", help: Shortcuts.shared.help(String(localized: "Forward"), .forward), enabled: browser.currentTab?.canGoForward == true) { browser.goForward() }
            if browser.currentTab?.isLoading == true {
                SidebarIconButton(symbol: "xmark", help: Shortcuts.shared.help(String(localized: "Stop"), .stop)) { browser.stopLoading() }
            } else {
                SidebarIconButton(symbol: "arrow.clockwise", help: Shortcuts.shared.help(String(localized: "Reload"), .reload), enabled: browser.currentTab?.url != nil) { browser.reload() }
            }
            AddressPill(showsExtensionsMenu: false, trailingInset: 8, syncsWithPage: true)
                .frame(maxWidth: .infinity)
                .padding(.leading, 6)
        }
        .frame(height: 32)
        .padding(.top, 6)
        .padding(.horizontal, 10)
    }

    /// One tab as a chip in the bar: icon and title, selected when its row is on screen, closed by
    /// the button that comes in on hover. Dragging it onto another chip moves it before that one.
    private func chip(_ tab: BrowserTab) -> some View {
        let selected = browser.rowTabs(tab).contains { $0.id == browser.selectedTabID(in: space) }
        return TabChip(tab: tab, selected: selected, lifted: draggingID == tab.id, dropTargeted: targetID == tab.id)
            .onTapGesture {
                let wasCurrent = selected
                browser.select(tab)
                // Pressing the already-current tab remains a URL-editor shortcut in every
                // address placement, including the original tab-bar-only arrangement.
                if wasCurrent { browser.showCommandBar(.editCurrent) }
            }
            .contextMenu { TabMenu(tab: tab) }
            // The tooltip carries the tab's name, with the address only when there is no name.
            .help(tab.displayTitle.isEmpty ? (tab.url?.absoluteString ?? String(localized: "New Tab")) : tab.displayTitle)
            .onDrag {
                withAnimation(Motion.snappy) { draggingID = tab.id }
                return NSItemProvider(object: tab.id.uuidString as NSString)
            }
            .dropDestination(for: String.self, action: { items, _ in
                defer { draggingID = nil }
                guard let raw = items.first, let id = UUID(uuidString: raw),
                      let dragged = browser.library.tab(id: id), dragged.id != tab.id,
                      // Regrouping stays within a list: pinned chips among pinned, Today among Today.
                      dragged.isPinned == tab.isPinned else { return false }
                withAnimation(Motion.snappy) { browser.move(dragged, before: tab, pinned: dragged.isPinned) }
                return true
            }, isTargeted: { targeted in
                withAnimation(Motion.snappy) {
                    if targeted { targetID = tab.id } else if targetID == tab.id { targetID = nil }
                }
            })
            .tabHoverPreview(tab: tab, browser: browser)
    }
}

/// A chip's look and its close button: icon and title, the selected fill, the insertion mark while
/// another chip is dragged over it, dimmed while it's the one being dragged. The metrics are the
/// sidebar row's own (SpaceTabs.TabRow) — same padding, corner radius, type, icon size, hover fill
/// and close button — so tabs look the same whichever layout shows them.
private struct TabChip: View {
    @Environment(Browser.self) private var browser
    let tab: BrowserTab
    let selected: Bool
    let lifted: Bool
    let dropTargeted: Bool
    /// The chip's own, so pointing at one tab doesn't re-render the whole bar.
    @State private var hovered = false
    @State private var closeHovering = false
    /// Whether the close button shows: on hover, or forced for harness screenshots (DEBUG).
    private var showClose: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ChipForceClose") { return true }
        #endif
        return hovered
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                TabIcon(tab: tab, size: 16)
                    .opacity(tab.isLoading && tab.estimatedProgress < 0.5 ? 0.35 : 1)
                if tab.isLoading && tab.estimatedProgress < 0.5 {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 16, height: 16)
            Text(tab.displayTitle.isEmpty ? (tab.url?.host() ?? String(localized: "New Tab")) : tab.displayTitle)
                .font(.system(size: 13))
                .lineLimit(1)
            // The close button always holds its slot and only pops in on hover: mounting it on
            // hover grew the chip by 28pt and shoved the whole strip sideways mid-reach. Same
            // size, rounded square and pop as the sidebar row's, in a slot that is always there,
            // so the chip's width never changes.
            Button { withAnimation(Motion.snappy) { browser.closeFromRow(tab) } } label: {
                TabCloseGlyph(tab: tab)
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(.primary.opacity(closeHovering ? 0.16 : 0.08),
                                in: .rect(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(tab.isPinned ? String(localized: "Offload Tab (⌘-click to close it)") : Shortcuts.shared.help(String(localized: "Close Tab"), .close))
            .onHover { closeHovering = $0 }
            .opacity(showClose ? 1 : 0)
            .scaleEffect(showClose ? 1 : 0.5)
            .allowsHitTesting(showClose)
            .onChange(of: hovered) { if !hovered { closeHovering = false } }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .frame(maxWidth: 180)
        .background {
            // With Liquid Glass on, only the active chip is drawn by the glass modifier below;
            // pinned but inactive chips keep the ordinary fill. The insertion mark stays visible.
            if !(browser.liquidGlass(for: .activeTab) && selected) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(selected ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovered ? 0.09 : 0)))
                    .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 1.5, y: 1)
            }
            // The selected chip has its fill already; under the pointer it gets a light wash, as in the sidebar.
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(hovered ? 0.08 : 0))
            }
            // The insertion mark while another chip is dragged over this one.
            if dropTargeted, !lifted {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .liquidGlass(browser.liquidGlass(for: .activeTab) && selected,
                     in: .rect(cornerRadius: 9, style: .continuous))
        .opacity(lifted ? 0.35 : 1)
        .contentShape(.rect)
        // The same animated hover as the sidebar row, so the fill and the close button come and go with
        // the row's motion rather than snapping.
        .onHover { h in withAnimation(Motion.snappy) { hovered = h } }
    }
}

/// The current space at the bar's left end; its menu switches space, as the sidebar's switcher does.
private struct SpaceMenu: View {
    @Environment(Browser.self) private var browser

    var body: some View {
        let space = browser.currentSpace
        Menu {
            ForEach(browser.shownSpaces) { s in
                Button(s.name, systemImage: s.symbol) {
                    withAnimation(Motion.spring) { browser.selectSpace(s) }
                }
            }
            Divider()
            Button("New Space", systemImage: "plus.rectangle.on.rectangle") {
                withAnimation(Motion.spring) { browser.addSpace() }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: space.symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(space.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                // The native indicator is hidden below, so the label carries its own affordance.
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            // A stronger fill and hairline keep the menu distinct from the shared bar surface.
            .background(.primary.opacity(0.10), in: .rect(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
            }
            .contentShape(.rect)
        }
        // Keep the custom fill, but don't let the system menu button add a second glass surface.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// A small bar button with the quaternary hover fill every bar button carries, so no control in
/// the bar is missing its hover state.
private struct TopBarButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 24)
                .background(hovering ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear),
                            in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
        .help(help)
    }
}
