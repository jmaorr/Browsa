import SwiftUI
import AppKit
import BrowserCore
import BrowserEngine

/// The window's tabs across the top of the page in the unified "Only tab bar" layout.
/// Pinned tabs first, then Today's, as chips: icon and title, a close button on hover, a preview of
/// the page on a longer hover, and drag a chip onto another to regroup the list live. New Tab sits
/// right after the last chip and scrolls with them; downloads and extensions stay at the bar's right
/// end, and the sliders Spaces/Tools menu sits with the traffic lights. Pressing the current tab again opens
/// the URL editor, so the address can be edited or copied in this layout, which carries no address
/// pill of its own.
///
/// Only tab bar keeps the sidebar closed. Its sliders button opens the same Spaces/Tools menu as
/// the sidebar; ⌘S switches to Single toolbar rather than docking a second tab strip beside this one.
/// The left-edge peek is not offered in this layout.
struct TopTabBar: View {
    @Environment(Browser.self) private var browser
    /// The bar's full height including its top padding (40 + 6), for overlays that must clear it.
    static let outerHeight: CGFloat = 46
    /// The chip being dragged, and the one it would land before, for the insertion mark.
    @State private var draggingID: UUID?
    @State private var targetID: UUID?
    /// The chip under the pointer, for its close button.
    @State private var hovered: Set<UUID> = []

    private var space: Space { browser.currentSpace }

    /// The pinned tabs of the space, flat: folders stay out of this chip list.
    private var pinnedTabs: [BrowserTab] {
        browser.pinnedRows(in: space).compactMap { row in
            row.isFolder ? nil : space.pinned.first { $0.id == row.id }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            // The window's traffic lights live at the bar's left end, as in the sidebar's top row.
            WindowButtons(isFullScreen: browser.isFullScreen)
                .frame(width: WindowButtons.width, height: 28)
            // The same sliders Spaces/Tools menu as the sidebar, including Settings. Only tab bar
            // deliberately has no sidebar toggle that could dock a second tab strip.
            SidebarToolsMenu(size: 26)
            SpaceMenu()
            Divider().frame(height: 18)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(pinnedTabs) { chip($0) }
                    if !pinnedTabs.isEmpty, !browser.todayRows(in: space).isEmpty {
                        Divider().frame(height: 18).padding(.horizontal, 2)
                    }
                    ForEach(browser.todayRows(in: space)) { chip($0) }
                    // New Tab sits right next to the last tab and scrolls along with the chips.
                    TopBarButton(symbol: "plus", help: Shortcuts.shared.help("New Tab", .newTab)) {
                        browser.showCommandBar(.newTab)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            }
            .frame(maxWidth: .infinity)
            // Downloads and extensions stay reachable in this layout, as in the sidebar.
            DownloadsButton()
            ExtensionsMenu()
        }
        .frame(height: 40)
        .padding(.top, 6)
        .padding(.horizontal, 10)
        // No bar-owned glass: the window's shared surface continues behind the controls and into
        // the page, keeping one color across the bar and frame. Only the selected chip carries glass.
        // No divider under the bar: the bar and the page share one surface.
        // Swiping sideways across the bar changes space, as in the sidebar.
        .background { SpaceSwipeArea { browser.selectAdjacentSpace($0) } }
        .contentShape(.rect)
        .gesture(WindowDragGesture())
    }

    /// One tab as a chip in the bar: icon and title, selected when its row is on screen, closed by
    /// the button that comes in on hover. Dragging it onto another chip moves it before that one.
    private func chip(_ tab: BrowserTab) -> some View {
        let selected = browser.rowTabs(tab).contains { $0.id == browser.selectedTabID(in: space) }
        return TabChip(tab: tab, selected: selected, lifted: draggingID == tab.id, dropTargeted: targetID == tab.id,
                       hovered: hovering(tab))
            .onTapGesture {
                let wasCurrent = selected
                browser.select(tab)
                // Pressing the already-current tab opens the URL editor (⌘L's mode), so the
                // address can be edited or copied here — this layout carries no address pill.
                if wasCurrent { browser.showCommandBar(.editCurrent) }
            }
            .onHover { h in
                // The same animated hover as the sidebar row, so the fill and the close button
                // come and go with the row's motion rather than snapping.
                withAnimation(Motion.snappy) {
                    if h { hovered.insert(tab.id) } else { hovered.remove(tab.id) }
                }
            }
            .contextMenu { TabMenu(tab: tab) }
            // The tooltip carries the tab's name, with the address only when there is no name.
            .help(tab.displayTitle.isEmpty ? (tab.url?.absoluteString ?? "New Tab") : tab.displayTitle)
            .onDrag {
                draggingID = tab.id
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
                if targeted { targetID = tab.id } else if targetID == tab.id { targetID = nil }
            })
            .tabHoverPreview(tab: tab, browser: browser)
    }

    private func hovering(_ tab: BrowserTab) -> Bool { hovered.contains(tab.id) }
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
    /// The chip under the pointer (set by the bar), for this chip's close button.
    var hovered = false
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
            Text(tab.displayTitle.isEmpty ? (tab.url?.host() ?? "New Tab") : tab.displayTitle)
                .font(.system(size: 13))
                .lineLimit(1)
            // The close button always holds its slot and only pops in on hover: mounting it on
            // hover grew the chip by 28pt and shoved the whole strip sideways mid-reach. Same
            // size, rounded square and pop as the sidebar row's, in a slot that is always there,
            // so the chip's width never changes.
            Button { withAnimation(Motion.snappy) { tab.isPinned ? browser.offload(tab) : browser.close(tab) } } label: {
                Image(systemName: tab.isPinned ? "minus" : "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 18, height: 18)
                    .background(.primary.opacity(closeHovering ? 0.16 : 0.08),
                                in: .rect(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(tab.isPinned ? "Offload Tab" : Shortcuts.shared.help("Close Tab", .close))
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
                    .fill(selected ? AnyShapeStyle(SelectedFill()) : AnyShapeStyle(.primary.opacity(hovered ? 0.06 : 0)))
                    .shadow(color: .black.opacity(selected ? 0.08 : 0), radius: 1.5, y: 1)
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
        .onHover { hovering = $0 }
        .help(help)
    }
}
