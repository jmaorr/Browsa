import BrowserCore
import Foundation
import SwiftUI

/// The four meaningful toolbar arrangements. Top tabs and side tabs are mutually exclusive:
/// Multiple toolbars means side tabs plus a top navigation/address bar, never a second tab strip.
enum ToolbarLayout: String, CaseIterable, Identifiable, Hashable, Sendable {
    case single
    case multiple
    case collapsed
    case tabBarOnly

    static let preferencesKey = "toolbarLayout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: "Single toolbar"
        case .multiple: "Multiple toolbars"
        case .collapsed: "Collapsed toolbar"
        case .tabBarOnly: "Only tab bar"
        }
    }

    var detail: String {
        switch self {
        case .single: "Tabs and navigation in one sidebar."
        case .multiple: "Side tabs with a top navigation and address bar."
        case .collapsed: "The compact icon rail with top navigation controls."
        case .tabBarOnly: "Top tabs only; no sidebar tab strip."
        }
    }

    /// The command menu's glyph; the settings cards use ToolbarLayoutPreview instead.
    var symbol: String {
        switch self {
        case .single: "sidebar.left"
        case .multiple: "rectangle.topthird.inset.filled"
        case .collapsed: "line.3.horizontal.decrease"
        case .tabBarOnly: "rectangle.topthird.inset.filled"
        }
    }

    /// The legacy rendering flags are kept in sync for the existing row and drag code.
    var tabLayout: TabLayout { self == .tabBarOnly ? .top : .sidebar }
    var tabDensity: TabDensity { self == .collapsed ? .compact : .comfortable }
    var showsTopControlsBar: Bool { self == .multiple || self == .collapsed }

    /// Read the unified choice, migrating the old independent flags without ever restoring a
    /// top-tab-strip + side-tab-strip combination. A legacy docked top layout becomes Multiple:
    /// its side tabs stay, while the duplicate top tab strip becomes navigation/address controls.
    static func stored(_ defaults: UserDefaults) -> ToolbarLayout {
        if let saved = defaults.string(forKey: preferencesKey).flatMap(ToolbarLayout.init(rawValue:)) {
            return saved
        }
        if TabDensity.stored(defaults) == .compact { return .collapsed }
        if TabLayout.stored(defaults) == .top {
            let docked = defaults.object(forKey: "topBarSidebarDocked") as? Bool ?? false
            return docked ? .multiple : .tabBarOnly
        }
        return .single
    }

    static func store(_ layout: ToolbarLayout, in defaults: UserDefaults) {
        defaults.set(layout.rawValue, forKey: preferencesKey)
    }
}

extension Library {
    /// Apply the unified choice to the legacy flags and every already-open window. Side-toolbar
    /// modes use the saved docked choice; Only tab bar always collapses the sidebar column.
    func applyToolbarLayout() {
        let layout = toolbarLayout
        tabLayout = layout.tabLayout
        tabDensity = layout.tabDensity
        for window in windows { window.applyToolbarLayout(layout) }
    }
}

extension Browser {
    var toolbarLayout: ToolbarLayout {
        get { library.toolbarLayout }
        set { library.toolbarLayout = newValue }
    }

    fileprivate func applyToolbarLayout(_ layout: ToolbarLayout) {
        setLayoutDockState(layout == .tabBarOnly ? false : Preferences.sidebarDocked)
        isSidebarPeeking = false
    }
}

/// A miniature of the actual window arrangement, not a generic toolbar glyph. The diagrams keep
/// the same geometry as BrowserWindow: top bars span the window, while side tabs sit below them.
private struct ToolbarLayoutPreview: View {
    @Environment(\.colorScheme) private var colorScheme
    let layout: ToolbarLayout
    let selected: Bool

    private var ink: Color { colorScheme == .dark ? Color.white : Color.black }
    private var chrome: Color { ink.opacity(0.07) }
    private var page: Color { ink.opacity(0.025) }
    private var line: Color { ink.opacity(0.20) }
    private var row: Color { ink.opacity(0.075) }
    private var active: Color { selected ? Color.accentColor.opacity(0.75) : ink.opacity(0.20) }
    private var address: Color { selected ? Color.accentColor.opacity(0.35) : ink.opacity(0.13) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(page)
            content
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(ink.opacity(0.16), lineWidth: 0.75)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @ViewBuilder private var content: some View {
        switch layout {
        case .single: single
        case .multiple: multiple
        case .collapsed: collapsed
        case .tabBarOnly: tabBarOnly
        }
    }

    /// Navigation, address, and tab rows all live in the full-height sidebar.
    private var single: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                windowButtons
                addressPill
                tabList
                Spacer(minLength: 0)
            }
            .padding(4)
            .frame(width: 30)
            .background(chrome)
            pageContent
        }
        .padding(4)
    }

    /// A window-level navigation/address bar above the full sidebar and page.
    private var multiple: some View {
        VStack(spacing: 0) {
            topControls
            HStack(spacing: 0) {
                fullSidebar
                pageContent
            }
        }
        .padding(4)
    }

    /// The same top controls as Multiple, but only a narrow favicon rail below them.
    private var collapsed: some View {
        VStack(spacing: 0) {
            topControls
            HStack(spacing: 0) {
                iconRail
                pageContent
            }
        }
        .padding(4)
    }

    /// Top tab chips and page only: deliberately no address pill and no sidebar column.
    private var tabBarOnly: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                windowButtons
                tabChip(current: true)
                tabChip(current: false)
                tabChip(current: false)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .frame(height: 14)
            .background(chrome)
            pageContent
        }
        .padding(4)
    }

    private var topControls: some View {
        HStack(spacing: 3) {
            windowButtons
            navigationButtons
            addressPill
        }
        .padding(.horizontal, 4)
        .frame(height: 14)
        .background(chrome)
    }

    private var windowButtons: some View {
        HStack(spacing: 2) {
            Circle().fill(Color.red.opacity(0.75)).frame(width: 3, height: 3)
            Circle().fill(Color.yellow.opacity(0.75)).frame(width: 3, height: 3)
            Circle().fill(Color.green.opacity(0.75)).frame(width: 3, height: 3)
        }
        .frame(height: 4)
    }

    private var navigationButtons: some View {
        HStack(spacing: 2) {
            Image(systemName: "chevron.left")
            Image(systemName: "chevron.right")
        }
        .font(.system(size: 5, weight: .semibold))
        .foregroundStyle(line)
        .frame(height: 5)
    }

    private var addressPill: some View {
        Capsule()
            .fill(address)
            .frame(height: 5)
            .frame(maxWidth: .infinity)
    }

    private var fullSidebar: some View {
        VStack(alignment: .leading, spacing: 4) {
            tabList
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(width: 30)
        .background(chrome)
    }

    private var iconRail: some View {
        VStack(spacing: 4) {
            railIcon(current: true)
            railIcon(current: false)
            railIcon(current: false)
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(width: 14)
        .background(chrome)
    }

    private var tabList: some View {
        VStack(spacing: 3) {
            tabRow(current: true)
            tabRow(current: false)
            tabRow(current: false)
        }
        .frame(maxWidth: .infinity)
    }

    private func tabRow(current: Bool) -> some View {
        HStack(spacing: 2) {
            Circle().fill(line).frame(width: 2, height: 2)
            Capsule().fill(line.opacity(0.8)).frame(height: 1.5).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 2)
        .frame(height: 5)
        .frame(maxWidth: .infinity)
        .background(current ? active : row, in: RoundedRectangle(cornerRadius: 1.5, style: .continuous))
    }

    private func tabChip(current: Bool) -> some View {
        HStack(spacing: 2) {
            Circle().fill(line).frame(width: 2, height: 2)
            Capsule().fill(line.opacity(0.8)).frame(width: 7, height: 1.5)
        }
        .padding(.horizontal, 2)
        .frame(width: 18, height: 7)
        .background(current ? active : row, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
    }

    private func railIcon(current: Bool) -> some View {
        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(current ? active : row)
            .frame(width: 6, height: 6)
            .overlay { Circle().fill(line).frame(width: 2, height: 2) }
    }

    private var pageContent: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule().fill(line).frame(width: 24, height: 2)
            Capsule().fill(line.opacity(0.75)).frame(height: 2).frame(maxWidth: .infinity)
            Capsule().fill(line.opacity(0.75)).frame(width: 32, height: 2)
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(row)
                .frame(height: 8)
                .frame(maxWidth: .infinity)
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(page)
    }
}

/// Four explicit choices instead of independent "show tabs in" and "sidebar rows" controls.
struct ToolbarLayoutPicker: View {
    @Binding var selection: ToolbarLayout
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(ToolbarLayout.allCases) { layout in
                let selected = selection == layout
                Button { selection = layout } label: {
                    HStack(alignment: .center, spacing: 12) {
                        ToolbarLayoutPreview(layout: layout, selected: selected)
                            .frame(width: 96, height: 60)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(layout.title)
                                .font(.callout.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                            Text(layout.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1),
                                          lineWidth: selected ? 1.5 : 0.5)
                    }
                }
                .buttonStyle(.plain)
                .help(layout.detail)
                .accessibilityLabel(layout.title)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
            }
        }
    }
}
