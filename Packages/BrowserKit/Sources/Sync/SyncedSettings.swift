import Foundation
import BrowserCore
import Suggest

/// The settings that have one value on every device (design, "Settings"). Each is a `setting` record whose id is
/// the key below and whose body is `{ "value": … }`. Everything else in `BrowserSettings` is per device: site
/// permissions, certificate exceptions, local certificate errors, desktop sites when unfolded, profiles.
///
/// Secrets never sync: `searchEngine` is sent as the engine's name only (`google`, `duckDuckGo`, `brave`); a
/// Brave API key stays on the device that has it. `archiveAfterHours` is a number of hours, or `"never"`.
public enum SyncedSettings {
    public static let keys = [
        "searchEngine", "remoteSuggestions", "archiveAfterHours", "blockContent", "filterGroups",
        "declineCookieBanners", "cleanLinks", "blockingDisabledHosts", "externalLinksSpaceID",
        "newTabsBelowCurrent", "siteDesktopOverrides",
    ]

    /// Each synced setting's value, as JSON.
    public static func values(of s: BrowserSettings) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        out["searchEngine"] = .string(engineName(s.searchEngine))
        out["remoteSuggestions"] = .bool(s.remoteSuggestions)
        out["archiveAfterHours"] = s.archiveAfterHours >= ArchiveRules.never ? .string(never) : .number(s.archiveAfterHours)
        out["blockContent"] = .bool(s.blockContent)
        // Sorted, so the same set always gives the same JSON and never looks like a change.
        out["filterGroups"] = .array(s.filterGroups.map(\.rawValue).sorted().map(JSONValue.string))
        out["declineCookieBanners"] = .bool(s.declineCookieBanners)
        out["cleanLinks"] = .bool(s.cleanLinks)
        out["blockingDisabledHosts"] = .array(s.blockingDisabledHosts.sorted().map(JSONValue.string))
        out["externalLinksSpaceID"] = s.externalLinksSpaceID.map { .string($0.uuidString) } ?? .null
        out["newTabsBelowCurrent"] = .bool(s.newTabsBelowCurrent)
        out["siteDesktopOverrides"] = .object(s.siteDesktopOverrides.mapValues(JSONValue.bool))
        return out
    }

    /// The value that means "never archive".
    public static let never = "never"

    static func engineName(_ e: SearchEngine) -> String {
        switch e {
        case .google: "google"
        case .duckDuckGo: "duckDuckGo"
        case .brave: "brave"
        }
    }

    /// Writes one synced value into the settings. Returns false when this version can't read the value (a newer
    /// app's); the setting is then left as it is.
    @discardableResult
    public static func apply(_ key: String, _ value: JSONValue, to s: inout BrowserSettings) -> Bool {
        switch key {
        case "searchEngine":
            switch value.stringValue {
            case "google": s.searchEngine = .google
            case "duckDuckGo": s.searchEngine = .duckDuckGo
            case "brave":
                // Keep this device's own key, if it has one.
                if case .brave = s.searchEngine {} else { s.searchEngine = .brave(apiKey: "") }
            default: return false
            }
        case "remoteSuggestions": guard let v = value.boolValue else { return false }; s.remoteSuggestions = v
        case "archiveAfterHours":
            // Any number of hours is kept and honoured, even one this device's picker doesn't list.
            if value.stringValue == never { s.archiveAfterHours = ArchiveRules.never }
            else if let v = value.numberValue, v > 0 { s.archiveAfterHours = min(v, ArchiveRules.never) }
            else { return false }
        case "blockContent": guard let v = value.boolValue else { return false }; s.blockContent = v
        case "filterGroups":
            guard let v = value.decoded(as: [String].self) else { return false }
            let known = v.compactMap(FilterGroup.init(rawValue:))
            guard known.count == v.count else { return false }   // a group this version doesn't know
            s.filterGroups = Set(known)
        case "declineCookieBanners": guard let v = value.boolValue else { return false }; s.declineCookieBanners = v
        case "cleanLinks": guard let v = value.boolValue else { return false }; s.cleanLinks = v
        case "blockingDisabledHosts":
            guard let v = value.decoded(as: [String].self) else { return false }
            s.blockingDisabledHosts = Set(v)
        case "externalLinksSpaceID":
            if value.isNull { s.externalLinksSpaceID = nil }
            else if let v = value.stringValue.flatMap(UUID.init(uuidString:)) { s.externalLinksSpaceID = v }
            else { return false }
        case "newTabsBelowCurrent": guard let v = value.boolValue else { return false }; s.newTabsBelowCurrent = v
        case "siteDesktopOverrides":
            guard let v = value.decoded(as: [String: Bool].self) else { return false }
            s.siteDesktopOverrides = v
        default:
            return false
        }
        return true
    }
}
