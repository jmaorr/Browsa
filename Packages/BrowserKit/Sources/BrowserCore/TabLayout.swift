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
        case .sidebar: String(localized: "Sidebar")
        case .top: String(localized: "Top bar")
        }
    }

    public var symbol: String {
        switch self {
        case .sidebar: "sidebar.leading"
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
        case .comfortable: String(localized: "Comfortable")
        case .compact: String(localized: "Compact")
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

/// Where the window keeps its address and navigation controls. `tabBar` is the original top-tabs
/// arrangement: the current chip opens the address editor, with no separate address pill.
public enum AddressBarPlacement: String, Codable, CaseIterable, Sendable {
    case sidebar
    case top
    case floating
    /// A plain bar across the top of the page, in the page's own colour.
    case integrated
    case tabBar

    public static let preferencesKey = "addressBarPlacement"

    public var title: String {
        switch self {
        case .sidebar: String(localized: "Sidebar")
        case .top: String(localized: "Top")
        case .floating: String(localized: "Floating")
        case .integrated: String(localized: "Integrated")
        case .tabBar: String(localized: "Tab bar")
        }
    }

    public static func stored(_ defaults: UserDefaults, fallback: AddressBarPlacement = .sidebar) -> AddressBarPlacement {
        defaults.string(forKey: preferencesKey).flatMap(AddressBarPlacement.init(rawValue:)) ?? fallback
    }

    public static func store(_ placement: AddressBarPlacement, in defaults: UserDefaults) {
        defaults.set(placement.rawValue, forKey: preferencesKey)
    }
}

/// The independent layout preferences, plus the one-time migration from the four preset layouts.
/// Keeping this in BrowserCore makes the saved-value and constraint rules testable without AppKit.
public struct LayoutPreferences: Equatable, Sendable {
    public var tabLayout: TabLayout
    public var tabDensity: TabDensity
    public var addressBarPlacement: AddressBarPlacement

    public static let migrationVersionKey = "layoutMigrationVersion"
    public static let currentMigrationVersion = 1
    public static let tabHoverPreviewsOverrideKey = "tabHoverPreviewsOverride"
    public static let addressBarAutoHideOverrideKey = "addressBarAutoHideOverride"

    public init(tabLayout: TabLayout, tabDensity: TabDensity, addressBarPlacement: AddressBarPlacement) {
        self.tabLayout = tabLayout
        self.tabDensity = tabDensity
        self.addressBarPlacement = addressBarPlacement
    }

    /// Combinations the window geometry cannot host are coerced here, not in individual views.
    public func validated() -> LayoutPreferences {
        var result = self
        if result.tabLayout == .top {
            result.tabDensity = .comfortable
            if result.addressBarPlacement == .sidebar { result.addressBarPlacement = .tabBar }
        } else {
            if result.addressBarPlacement == .tabBar { result.addressBarPlacement = .sidebar }
            // The 52pt rail cannot fit the address row or the window buttons. Floating also needs
            // an expanded sidebar or top tabs to leave exactly one owner for the window buttons.
            if result.tabDensity == .compact, result.addressBarPlacement != .top {
                result.addressBarPlacement = .top
            }
        }
        return result
    }

    public func store(in defaults: UserDefaults) {
        TabLayout.store(tabLayout, in: defaults)
        TabDensity.store(tabDensity, in: defaults)
        AddressBarPlacement.store(addressBarPlacement, in: defaults)
        defaults.set(Self.currentMigrationVersion, forKey: Self.migrationVersionKey)
    }

    public static func stored(_ defaults: UserDefaults) -> LayoutPreferences {
        if defaults.integer(forKey: migrationVersionKey) == currentMigrationVersion {
            let stored = LayoutPreferences(
                tabLayout: TabLayout.stored(defaults),
                tabDensity: TabDensity.stored(defaults),
                addressBarPlacement: AddressBarPlacement.stored(defaults))
            let valid = stored.validated()
            if valid != stored { valid.store(in: defaults) }
            return valid
        }

        let legacyRaw = defaults.string(forKey: "toolbarLayout")
        let effectiveRaw: String
        switch legacyRaw {
        case "single", "multiple", "collapsed", "tabBarOnly": effectiveRaw = legacyRaw!
        default:
            if TabDensity.stored(defaults) == .compact {
                effectiveRaw = "collapsed"
            } else if TabLayout.stored(defaults) == .top {
                let docked = defaults.object(forKey: "topBarSidebarDocked") as? Bool ?? false
                effectiveRaw = docked ? "multiple" : "tabBarOnly"
            } else {
                effectiveRaw = "single"
            }
        }

        var migrated: LayoutPreferences
        switch effectiveRaw {
        case "multiple":
            migrated = LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .top)
        case "collapsed":
            migrated = LayoutPreferences(tabLayout: .sidebar, tabDensity: .compact, addressBarPlacement: .top)
        case "tabBarOnly":
            migrated = LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .tabBar)
        default:
            migrated = LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .sidebar)
        }
        // The old floating switch only did anything in Single. Don't activate it for layouts where
        // it was inert merely because the switch happened to be on.
        if effectiveRaw == "single", defaults.object(forKey: "floatingAddressBar") as? Bool == true {
            migrated.addressBarPlacement = .floating
        }
        migrated = migrated.validated()

        // Only an explicit legacy feature choice becomes an override. Merely having a saved layout
        // doesn't opt out: compact/top tabs get hover previews and floating gets auto-hide.
        migrateFeature(defaults, legacyKey: "tabHoverPreviews", overrideKey: tabHoverPreviewsOverrideKey)
        migrateFeature(defaults, legacyKey: "addressBarAutoHide", overrideKey: addressBarAutoHideOverrideKey)
        migrated.store(in: defaults)
        return migrated
    }

    private static func migrateFeature(_ defaults: UserDefaults, legacyKey: String, overrideKey: String) {
        guard defaults.object(forKey: overrideKey) == nil, defaults.object(forKey: legacyKey) != nil else { return }
        defaults.set(defaults.object(forKey: legacyKey) as? Bool ?? false, forKey: overrideKey)
    }

    public static func tabHoverPreviewsOverride(in defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: tabHoverPreviewsOverrideKey) as? Bool
    }

    public static func tabHoverPreviews(in defaults: UserDefaults, tabLayout: TabLayout, tabDensity: TabDensity) -> Bool {
        if let override = tabHoverPreviewsOverride(in: defaults) { return override }
        return tabLayout == .top || tabDensity == .compact
    }

    public static func setTabHoverPreviews(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: tabHoverPreviewsOverrideKey)
    }

    public static func addressBarAutoHideOverride(in defaults: UserDefaults) -> Bool? {
        defaults.object(forKey: addressBarAutoHideOverrideKey) as? Bool
    }

    public static func addressBarAutoHide(in defaults: UserDefaults, placement: AddressBarPlacement) -> Bool {
        if let override = addressBarAutoHideOverride(in: defaults) { return override }
        return placement == .floating
    }

    public static func setAddressBarAutoHide(_ value: Bool, in defaults: UserDefaults) {
        defaults.set(value, forKey: addressBarAutoHideOverrideKey)
    }
}
