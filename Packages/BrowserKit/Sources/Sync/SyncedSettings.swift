import Foundation
import BrowserCore
import Suggest

/// The settings that have one value on every device (design, "Settings"). Each is a `setting` record whose id is
/// the key below and whose body is `{ "value": … }`. Everything else in `BrowserSettings` is per device: site
/// permissions, certificate exceptions, local certificate errors, desktop sites when unfolded, profiles.
///
/// Note: `searchEngine` carries a Brave API key when Brave is chosen, so that key is stored on the sync server.
public enum SyncedSettings {
    public static let keys = [
        "searchEngine", "remoteSuggestions", "archiveAfterHours", "blockContent", "filterGroups",
        "declineCookieBanners", "cleanLinks", "blockingDisabledHosts", "externalLinksSpaceID",
        "newTabsBelowCurrent", "siteDesktopOverrides",
    ]

    /// Each synced setting's value, as JSON.
    public static func values(of s: BrowserSettings) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        out["searchEngine"] = JSONValue.encoding(s.searchEngine)
        out["remoteSuggestions"] = .bool(s.remoteSuggestions)
        out["archiveAfterHours"] = .number(s.archiveAfterHours)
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

    /// Writes one synced value into the settings. A value this version can't read leaves the setting as it is.
    public static func apply(_ key: String, _ value: JSONValue, to s: inout BrowserSettings) {
        switch key {
        case "searchEngine": if let v = value.decoded(as: SearchEngine.self) { s.searchEngine = v }
        case "remoteSuggestions": if let v = value.boolValue { s.remoteSuggestions = v }
        case "archiveAfterHours": if let v = value.numberValue, v > 0 { s.archiveAfterHours = v }
        case "blockContent": if let v = value.boolValue { s.blockContent = v }
        case "filterGroups":
            if let v = value.decoded(as: [String].self) { s.filterGroups = Set(v.compactMap(FilterGroup.init(rawValue:))) }
        case "declineCookieBanners": if let v = value.boolValue { s.declineCookieBanners = v }
        case "cleanLinks": if let v = value.boolValue { s.cleanLinks = v }
        case "blockingDisabledHosts": if let v = value.decoded(as: [String].self) { s.blockingDisabledHosts = Set(v) }
        case "externalLinksSpaceID":
            if value.isNull { s.externalLinksSpaceID = nil }
            else if let v = value.stringValue.flatMap(UUID.init(uuidString:)) { s.externalLinksSpaceID = v }
        case "newTabsBelowCurrent": if let v = value.boolValue { s.newTabsBelowCurrent = v }
        case "siteDesktopOverrides": if let v = value.decoded(as: [String: Bool].self) { s.siteDesktopOverrides = v }
        default: break
        }
    }
}
