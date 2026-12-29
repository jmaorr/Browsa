import Foundation

/// One independently configurable recipient of macOS Liquid Glass.
public enum LiquidGlassElement: String, CaseIterable, Hashable, Sendable {
    case activeTab
    case addressBar
    case spaceSwitcher
    /// The pinned-icon grid at the top of the sidebar (`FavoritesGrid`/`FavoriteTile`).
    case pinnedTabs
    case radar

    public var title: String {
        switch self {
        case .activeTab: String(localized: "Active tab")
        case .addressBar: String(localized: "URL bar")
        case .spaceSwitcher: String(localized: "Space switcher")
        case .pinnedTabs: String(localized: "Pinned tabs")
        case .radar: String(localized: "Radar")
        }
    }

    public static var all: Set<LiquidGlassElement> { Set(allCases) }
}

/// The master Liquid Glass switch and the element set it restores.
///
/// `selectedElements` is retained while the master is off, so Configure shows the last configuration
/// rather than a blank set. `lastNonEmptyElements` covers the edge case where the user turns every
/// element off individually: the next master-on restores the last useful configuration instead of
/// appearing to do nothing. The legacy Bool key remains the master key for older builds.
public struct LiquidGlassConfiguration: Equatable, Sendable {
    public static let legacyPreferencesKey = "liquidGlass"
    public static let elementsPreferencesKey = "liquidGlassElements"
    public static let lastElementsPreferencesKey = "liquidGlassLastElements"
    public static let versionPreferencesKey = "liquidGlassConfigurationVersion"
    public static let currentStorageVersion = 2

    public private(set) var isMasterOn: Bool
    public private(set) var selectedElements: Set<LiquidGlassElement>
    public private(set) var lastNonEmptyElements: Set<LiquidGlassElement>

    public init(isMasterOn: Bool = false,
                selectedElements: Set<LiquidGlassElement>? = nil,
                lastNonEmptyElements: Set<LiquidGlassElement>? = nil) {
        self.selectedElements = selectedElements ?? LiquidGlassElement.all
        self.isMasterOn = isMasterOn && !self.selectedElements.isEmpty
        if let last = lastNonEmptyElements, !last.isEmpty {
            self.lastNonEmptyElements = last
        } else if !self.selectedElements.isEmpty {
            self.lastNonEmptyElements = self.selectedElements
        } else {
            self.lastNonEmptyElements = LiquidGlassElement.all
        }
    }

    /// Whether any glass is currently drawn. The master can be off while a configuration is retained.
    public var isOn: Bool { isMasterOn && !selectedElements.isEmpty }

    public func isEnabled(_ element: LiquidGlassElement) -> Bool {
        isOn && selectedElements.contains(element)
    }

    /// Turn every element off, or restore the retained/last configuration. With the default all-element
    /// set this is the original all-on/all-off switch; after customization it recalls that configuration.
    public mutating func setMaster(_ on: Bool) {
        if on {
            if selectedElements.isEmpty {
                selectedElements = lastNonEmptyElements.isEmpty ? LiquidGlassElement.all : lastNonEmptyElements
            }
            isMasterOn = true
        } else {
            if !selectedElements.isEmpty { lastNonEmptyElements = selectedElements }
            isMasterOn = false
        }
    }

    /// Change one element without disturbing the other elements or the retained master state.
    public mutating func setElement(_ element: LiquidGlassElement, enabled: Bool) {
        if enabled { selectedElements.insert(element) }
        else { selectedElements.remove(element) }

        if selectedElements.isEmpty {
            // Keep the previous nonempty set for the next master-on.
            isMasterOn = false
        } else {
            lastNonEmptyElements = selectedElements
        }
    }

    /// Glass is on, for every element, until it's turned off.
    /// Read the new element sets, falling back to the old single Bool when they are absent. New
    /// elements are included in the default all-on configuration; unknown future raw values are ignored.
    public static func stored(_ defaults: UserDefaults) -> LiquidGlassConfiguration {
        let master = defaults.object(forKey: legacyPreferencesKey) as? Bool ?? true
        let version = defaults.object(forKey: versionPreferencesKey) as? Int ?? 1
        var selected = readElements(defaults, key: elementsPreferencesKey)
        var last = readElements(defaults, key: lastElementsPreferencesKey)

        // Radar joined the original four elements in storage version 2. Add it once to older
        // configurations, but leave an intentionally empty selection empty for last-nonempty recovery.
        if version < 2 {
            if var elements = selected {
                if !elements.isEmpty {
                    elements.insert(.radar)
                    selected = elements
                }
            } else {
                selected = LiquidGlassElement.all
            }
            if var elements = last {
                if !elements.isEmpty {
                    elements.insert(.radar)
                    last = elements
                }
            } else {
                last = selected
            }
        }
        return LiquidGlassConfiguration(isMasterOn: master,
                                        selectedElements: selected,
                                        lastNonEmptyElements: last ?? selected)
    }

    /// Persist both the new configuration and the old master key for mixed-version compatibility.
    public func store(in defaults: UserDefaults) {
        defaults.set(isOn, forKey: Self.legacyPreferencesKey)
        defaults.set(Self.currentStorageVersion, forKey: Self.versionPreferencesKey)
        defaults.set(selectedElements.map(\.rawValue).sorted(), forKey: Self.elementsPreferencesKey)
        defaults.set(lastNonEmptyElements.map(\.rawValue).sorted(), forKey: Self.lastElementsPreferencesKey)
    }

    private static func readElements(_ defaults: UserDefaults, key: String) -> Set<LiquidGlassElement>? {
        guard let values = defaults.stringArray(forKey: key) else { return nil }
        return Set(values.compactMap { LiquidGlassElement(rawValue: $0) })
    }
}
