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

    var body: some View {
        let space = browser.currentSpace
        VStack(alignment: .leading, spacing: 12) {
            if showsAddress {
                addressButton
                    .padding(.horizontal, 12)
            }

            spaceTabs(space)

            HStack(spacing: 4) {
                SpaceSwitcher(selectedFill: AnyShapeStyle(TabRow.selectedFill.opacity(0.7)))
                Spacer(minLength: 0)
                moreMenu
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 12)
    }

    /// Everything that changes with the space: pinned, New Tab and Today, scrolling together.
    private func spaceTabs(_ space: Space) -> some View {
        let pinnedCount = browser.pinnedRows(in: space).count
        return List {
            // Favourites scroll with the rest, so many of them never squeeze the tabs out.
            FavoriteTiles()
                .padding(.bottom, 6)
                .sidebarRow()
            PinnedList(space: space, mode: .inList)
                .sidebarRow()
            if pinnedCount > 0 {
                Divider()
                    .padding(.vertical, 6)
                    .sidebarRow()
            }
            newTabRow(space)
                .sidebarRow()
            // Today as listed: tabs a favourite tile owns show on the tile instead.
            ForEach(space.listedToday) { tab in
                TabRow(tab: tab, selected: tab.id == space.selectedTabID)
                    .spaceCascade(index: (space.listedToday.firstIndex { $0.id == tab.id } ?? 0) + pinnedCount,
                                  distance: Self.cascadeDistance, spaceSwitch: browser.lastSpaceSwitch)
                    .sidebarRow()
                    // Its own tint: the app-wide .primary is white in dark mode, under white text.
                    .swipeActions { Button("Close", systemImage: "xmark", role: .destructive) { browser.close(tab) }.tint(.red) }
            }
            .onMove { from, to in browser.moveListedToday(in: space, fromOffsets: from, toOffset: to) }
        }
        .listStyle(.plain)
        // Pinned, so the selected tab's taller background never changes the spacing between tabs.
        .environment(\.defaultMinListRowHeight, TabRow.pitch)
        .scrollContentBackground(.hidden)
        // A new list per space, so its rows arrive fresh and the old ones leave together.
        .id(space.id)
        .transition(.spaceListChange(forward: browser.lastSpaceSwitch?.forward ?? true))
        .frame(maxHeight: .infinity)
        .padding(.horizontal, 12)
        // Tabs moving between spaces stay inside the sidebar, and run right up to its edge.
        .clipped()
    }

    private func newTabRow(_ space: Space) -> some View {
        Button { browser.presentNewTab() } label: {
            Label("New Tab", systemImage: "plus")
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
                if browser.currentTab?.isPrivate == true {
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

private extension View {
    /// A sidebar list row: no separators, no background of its own, a point above and below.
    func sidebarRow() -> some View {
        listRowInsets(.init(top: 1, leading: 0, bottom: 1, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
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
            TabRowLabel(tab: tab, selected: selected)
        }
        .buttonStyle(.plain)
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
