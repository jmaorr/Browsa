import BrowserCore
import Foundation
import SwiftUI

/// Legacy layout presets kept for the command menu and saved command IDs. Rendering reads the
/// independent tab, address and density preferences instead of these coupled combinations.
enum ToolbarLayout: String, CaseIterable, Identifiable, Hashable, Sendable {
    case single
    case multiple
    case collapsed
    case tabBarOnly

    static let preferencesKey = "toolbarLayout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: String(localized: "Sidebar Tabs")
        case .multiple: String(localized: "Sidebar Tabs with a Top Bar")
        case .collapsed: String(localized: "Collapsed Sidebar")
        case .tabBarOnly: String(localized: "Tabs Across the Top")
        }
    }

    var detail: String {
        switch self {
        case .single: String(localized: "Tabs and navigation in one sidebar.")
        case .multiple: String(localized: "Side tabs with a top navigation and address bar.")
        case .collapsed: String(localized: "The compact icon rail with top navigation controls.")
        case .tabBarOnly: String(localized: "Top tabs only; no sidebar tab strip.")
        }
    }

    var symbol: String {
        switch self {
        case .single: "sidebar.leading"
        case .multiple: "rectangle.topthird.inset.filled"
        case .collapsed: "line.3.horizontal.decrease"
        case .tabBarOnly: "rectangle.topthird.inset.filled"
        }
    }

    var tabLayout: TabLayout { self == .tabBarOnly ? .top : .sidebar }
    var tabDensity: TabDensity { self == .collapsed ? .compact : .comfortable }
    var showsTopControlsBar: Bool { self == .multiple || self == .collapsed }

    static func store(_ layout: ToolbarLayout, in defaults: UserDefaults) {
        defaults.set(layout.rawValue, forKey: preferencesKey)
    }
}

enum TabArrangement: String, CaseIterable, Identifiable {
    case sidebar = "Sidebar", collapsed = "Collapsed Sidebar", top = "Across the Top"
    var id: String { rawValue }
}

extension Library {
    /// Where the address bar can go with the tabs where they are, for Settings and the View menu.
    var addressBarPlacements: [AddressBarPlacement] {
        if tabLayout == .top { return [.tabBar, .top, .floating, .integrated] }
        return tabDensity == .compact ? [.top] : [.sidebar, .top, .floating, .integrated]
    }

    /// Where the tabs are, as the View menu's one choice.
    var tabArrangement: TabArrangement {
        get { tabLayout == .top ? .top : tabDensity == .compact ? .collapsed : .sidebar }
        set {
            switch newValue {
            case .sidebar: tabLayout = .sidebar; tabDensity = .comfortable
            case .collapsed: tabLayout = .sidebar; tabDensity = .compact
            case .top: tabLayout = .top
            }
        }
    }

    /// Every open window picks up the independent choices and its own saved docked state.
    func applyToolbarLayout() {
        for window in windows { window.applyToolbarLayout() }
    }
}

extension Browser {
    var toolbarLayout: ToolbarLayout {
        get { library.toolbarLayout }
        set { library.toolbarLayout = newValue }
    }

    /// Exact preset matching for the command-menu checkmark. New independent combinations simply
    /// have no checkmark rather than claiming to be one of the old coupled layouts.
    func matchesToolbarLayout(_ layout: ToolbarLayout) -> Bool {
        switch layout {
        case .single:
            return library.tabLayout == .sidebar && library.tabDensity == .comfortable
                && library.addressBarPlacement != .top && library.addressBarPlacement != .tabBar
        case .multiple:
            return library.tabLayout == .sidebar && library.tabDensity == .comfortable
                && library.addressBarPlacement == .top
        case .collapsed:
            return library.tabLayout == .sidebar && library.tabDensity == .compact
                && library.addressBarPlacement == .top
        case .tabBarOnly:
            return library.tabLayout == .top && library.addressBarPlacement == .tabBar
        }
    }

    fileprivate func applyToolbarLayout() {
        setLayoutDockState(showsTopTabBar ? false : Preferences.sidebarDocked)
        isSidebarPeeking = false
        resetFloatingBar()
    }
}

/// The two primary choices. Address placement and sidebar density are separate controls below.
struct TabPlacementPicker: View {
    @Binding var selection: TabLayout
    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(TabLayout.allCases), id: \.self) { layout in
                let selected = selection == layout
                Button { selection = layout } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        TabPlacementPreview(layout: layout, selected: selected)
                            .frame(maxWidth: .infinity)
                            .frame(height: 62)
                        Text(layout == .sidebar ? String(localized: "Sidebar Tabs") : String(localized: "Traditional Tabs"))
                            .font(.callout.weight(selected ? .semibold : .regular))
                        Text(layout == .sidebar
                             ? String(localized: "Tabs, spaces and tools in a sidebar that can expand, collapse or hide.")
                             : String(localized: "Tab chips across the top, with the address bar chosen separately."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
                    .background {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.11) : Color.primary.opacity(0.028))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.09),
                                          lineWidth: selected ? 1.5 : 0.5)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layout == .sidebar ? String(localized: "Sidebar Tabs") : String(localized: "Traditional Tabs"))
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
    }
}

private struct TabPlacementPreview: View {
    @Environment(\.colorScheme) private var colorScheme
    let layout: TabLayout
    let selected: Bool

    private var ink: Color { colorScheme == .dark ? Color.white : Color.black }
    private var chrome: Color { ink.opacity(0.07) }
    private var page: Color { ink.opacity(0.025) }
    private var line: Color { ink.opacity(0.20) }
    private var row: Color { ink.opacity(0.075) }
    private var active: Color { selected ? Color.accentColor.opacity(0.75) : ink.opacity(0.20) }

    /// The window outline's corner, and the inset to the window inside it: the window's corner is
    /// the outline's less the inset, so the two curves run parallel (concentric).
    private static let outerRadius: CGFloat = 9
    private static let inset: CGFloat = 4

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Self.outerRadius, style: .continuous).fill(page)
            content
                .clipShape(RoundedRectangle(cornerRadius: Self.outerRadius - Self.inset, style: .continuous))
                .padding(Self.inset)
        }
        .overlay {
            RoundedRectangle(cornerRadius: Self.outerRadius, style: .continuous)
                .strokeBorder(ink.opacity(0.14), lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.outerRadius, style: .continuous))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var content: some View {
        if layout == .sidebar {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    windowButtons
                    Capsule().fill(ink.opacity(0.13)).frame(height: 5)
                    tabRows
                    Spacer(minLength: 0)
                }
                .padding(4)
                .frame(width: 38)
                .background(chrome)
                pageContent
            }
        } else {
            VStack(spacing: 0) {
                HStack(spacing: 4) {
                    windowButtons
                    tabChip(current: true)
                    tabChip(current: false)
                    tabChip(current: false)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 4)
                .frame(height: 17)
                .background(chrome)
                pageContent
            }
        }
    }

    private var windowButtons: some View {
        HStack(spacing: 2) {
            Circle().fill(Color.red.opacity(0.75)).frame(width: 3, height: 3)
            Circle().fill(Color.yellow.opacity(0.75)).frame(width: 3, height: 3)
            Circle().fill(Color.green.opacity(0.75)).frame(width: 3, height: 3)
        }
        .frame(height: 4)
    }

    private var tabRows: some View {
        VStack(spacing: 3) {
            tabRow(current: true)
            tabRow(current: false)
            tabRow(current: false)
        }
    }

    private func tabRow(current: Bool) -> some View {
        HStack(spacing: 2) {
            Circle().fill(line).frame(width: 2, height: 2)
            Capsule().fill(line.opacity(0.8)).frame(height: 1.5).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 2)
        .frame(height: 6)
        .frame(maxWidth: .infinity)
        .background(current ? active : row, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
    }

    private func tabChip(current: Bool) -> some View {
        HStack(spacing: 2) {
            Circle().fill(line).frame(width: 2, height: 2)
            Capsule().fill(line.opacity(0.8)).frame(width: 9, height: 1.5)
        }
        .padding(.horizontal, 3)
        .frame(width: 24, height: 8)
        .background(current ? active : row, in: Capsule())
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Capsule().fill(line).frame(width: 28, height: 2)
            Capsule().fill(line.opacity(0.75)).frame(height: 2).frame(maxWidth: .infinity)
            Capsule().fill(line.opacity(0.75)).frame(width: 38, height: 2)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(row).frame(height: 12).frame(maxWidth: .infinity)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(page)
    }
}
