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

extension LayoutPreferences {
    /// Where the address bar can go with the tabs where they are.
    var addressBarPlacements: [AddressBarPlacement] {
        if tabLayout == .top { return [.tabBar, .top, .floating, .integrated] }
        return tabDensity == .compact ? [.top] : [.sidebar, .top, .floating, .integrated]
    }
}

extension Library {
    /// The layout as it is now.
    var layoutPreferences: LayoutPreferences {
        LayoutPreferences(tabLayout: tabLayout, tabDensity: tabDensity, addressBarPlacement: addressBarPlacement)
    }
    /// Where the address bar can go now, for Settings and the View menu.
    var addressBarPlacements: [AddressBarPlacement] { layoutPreferences.addressBarPlacements }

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

    var body: some View {
        HStack(spacing: 12) {
            TabPlacementCard(title: "Sidebar", detail: "Tabs down the side, with your Spaces and tools.",
                             layout: .sidebar, selection: $selection)
            TabPlacementCard(title: "Traditional", detail: "Tabs across the top, and more width for the page.",
                             layout: .top, selection: $selection)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TabPlacementCard: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let layout: TabLayout
    @Binding var selection: TabLayout
    @State private var isHovered = false

    private var isSelected: Bool { selection == layout }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button { selection = layout } label: {
            HStack(alignment: .top, spacing: 12) {
                TabPlacementGlyph(layout: layout).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.primary.opacity(isSelected || isHovered ? 0.06 : 0.03), in: shape)
            .overlay { shape.strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.08)), lineWidth: isSelected ? 2 : 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(Motion.snappy, value: isSelected)
        .animation(Motion.snappy, value: isHovered)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The layout as an icon: a window, with its tabs down the side or along the top.
private struct TabPlacementGlyph: View {
    let layout: TabLayout

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(.primary, lineWidth: 1.5)
            .frame(width: 36, height: 26)
            .overlay(alignment: .topLeading) {
                let stack = layout == .top ? AnyLayout(HStackLayout(spacing: 2.5)) : AnyLayout(VStackLayout(spacing: 2.5))
                stack {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(.primary.opacity(i == 0 ? 1 : 0.4)).frame(width: layout == .top ? 7 : 9, height: 3)
                    }
                }
                .padding(4.5)
            }
            .accessibilityHidden(true)
    }
}
