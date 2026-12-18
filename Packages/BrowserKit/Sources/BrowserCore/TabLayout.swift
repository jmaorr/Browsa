import Foundation
import CoreGraphics

/// Where a window shows its tabs: a sidebar beside the page, or a strip across the top of it.
/// A preference of the device (not synced), stored as the raw value under `preferencesKey`.
public enum TabLayout: String, Codable, CaseIterable, Sendable {
    /// Arc-style: pinned and Today tabs listed in a sidebar that can be docked or hidden.
    case sidebar
    /// Chrome-style: tabs as chips in a bar across the top of the page; the sidebar hides and
    /// slides over the page when the pointer reaches the window's edge.
    case top

    /// The `UserDefaults` key the choice is stored under, as the raw value.
    public static let preferencesKey = "tabLayout"

    public var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .top: "Top bar"
        }
    }

    public var symbol: String {
        switch self {
        case .sidebar: "sidebar.left"
        case .top: "rectangle.topthird.inset.filled"
        }
    }

    /// Reads a stored choice, falling back to `fallback` for a missing or unknown value (an older
    /// build's, or a later one's), which is left alone until a listed one is picked.
    public static func stored(_ defaults: UserDefaults, fallback: TabLayout = .sidebar) -> TabLayout {
        defaults.string(forKey: preferencesKey).flatMap(TabLayout.init(rawValue:)) ?? fallback
    }

    public static func store(_ layout: TabLayout, in defaults: UserDefaults) {
        defaults.set(layout.rawValue, forKey: preferencesKey)
    }
}

/// How much room a sidebar tab row takes: comfortable rows show the site icon and the title; compact
/// rows show the icon alone, so more tabs fit on screen and the title moves to the hover preview.
public enum TabDensity: String, Codable, CaseIterable, Sendable {
    case comfortable
    case compact

    /// The `UserDefaults` key the choice is stored under, as the raw value.
    public static let preferencesKey = "tabDensity"

    public var title: String {
        switch self {
        case .comfortable: "Comfortable"
        case .compact: "Compact"
        }
    }

    /// A tab row's height in the sidebar. Comfortable rows show the icon and title; in compact
    /// mode the row is the rail's square icon tile, sized to fill most of the rail's width with
    /// an even margin either side.
    public var rowHeight: CGFloat {
        switch self {
        case .comfortable: 34
        case .compact: 42
        }
    }

    /// The gap a dragged row's landing spot shows, the same height as a row.
    public var slotHeight: CGFloat { rowHeight }

    public static func stored(_ defaults: UserDefaults, fallback: TabDensity = .comfortable) -> TabDensity {
        defaults.string(forKey: preferencesKey).flatMap(TabDensity.init(rawValue:)) ?? fallback
    }

    public static func store(_ density: TabDensity, in defaults: UserDefaults) {
        defaults.set(density.rawValue, forKey: preferencesKey)
    }

    /// The sidebar's width in compact mode: a narrow icon rail of stacked favicons, with each
    /// tab's title and address in the tooltip and hover preview. Comfortable mode keeps the
    /// saved sidebar width instead.
    public static let compactRailWidth: CGFloat = 52
}
