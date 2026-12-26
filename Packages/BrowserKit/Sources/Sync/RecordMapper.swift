import Foundation
import BrowserCore
import Suggest

/// The fields each kind of record carries, as this version of Browsa writes them. Any other field in a record
/// came from another (newer) version and is carried through untouched.
public enum RecordFields {
    public static let space = ["name", "symbol", "colorIndex", "themeHue", "themeShade", "appearance", "themeGrain", "themeMix", "position"]
    public static let folder = ["place", "name", "color", "symbol"]
    public static let tab = ["place", "page", "lastActive", "favouriteId", "customTitle"]
    public static let favourite = ["url", "title", "name", "position", "spaceId"]
    public static let saved = ["url", "title", "savedAt"]
    public static let setting = ["value"]
}

/// The records a snapshot holds, and the ones it holds but keeps to itself.
public struct LocalRecords: Equatable, Sendable {
    /// Every record that syncs, by key.
    public var records: [RecordKey: RecordBody]
    /// Things this device has but never sends (excluded Spaces, device-only tabs, Live Folders and their tabs).
    /// The comparison never deletes these, even if the shadow has them (a tab that moved to `localhost` is
    /// frozen, not deleted).
    public var frozen: Set<RecordKey>

    public init(records: [RecordKey: RecordBody] = [:], frozen: Set<RecordKey> = []) {
        self.records = records
        self.frozen = frozen
    }
}

/// Turns a `BrowserSnapshot` into records (sync/PROTOCOL.md, section 2).
///
/// `base` is what the server is believed to hold (the shadow with the outbox laid over it). The mapper uses it
/// for two things only: to keep each item's position wherever the order still agrees, so a move changes one
/// record; and to carry over fields this version doesn't write.
public enum RecordMapper {
    public static func records(from snapshot: BrowserSnapshot, base: [RecordKey: RecordBody] = [:],
                               exclusions: SyncExclusions = SyncExclusions()) -> LocalRecords {
        let local = LocalOnly(snapshot, exclusions)
        var out: [RecordKey: RecordBody] = [:]

        func body(_ key: RecordKey) -> RecordBody { base[key] ?? [:] }
        func basePosition(_ key: RecordKey) -> String? {
            if key.kind == .tab || key.kind == .folder { return Place(json: base[key]?["place"])?.position }
            return base[key]?["position"]?.stringValue
        }
        func positions(_ keys: [RecordKey]) -> [RecordKey: String] {
            let existing = Dictionary(keys.compactMap { k in basePosition(k).map { (k.id, $0) } }, uniquingKeysWith: { a, _ in a })
            let made = Position.keys(for: keys.map(\.id), existing: existing)
            return Dictionary(keys.map { ($0, made[$0.id]!) }, uniquingKeysWith: { a, _ in a })
        }
        let favouriteIDs = Set(snapshot.favorites.map(\.id.uuidString))
        var seenTabs = Set<UUID>()
        func addTab(_ tab: TabRecord, place: Place) {
            guard seenTabs.insert(tab.id).inserted else { return }
            let key = RecordKey(.tab, tab.id.uuidString)
            var b = body(key)
            b["place"] = place.json
            b["page"] = .object(["url": tab.url.map { .string($0.absoluteString) } ?? .null, "title": .string(tab.title)])
            b["lastActive"] = .number(SyncTime.ms(tab.lastActive))
            b["favouriteId"] = tab.favoriteID.map { .string($0.uuidString) } ?? .null
            // A tab naming a favourite this device doesn't have shows as an ordinary tab here (the builder
            // clears the link), but that isn't an edit: keep the server's link so it isn't cleared everywhere
            // while the favourite is still on its way.
            if tab.favoriteID == nil, let named = base[key]?["favouriteId"]?.stringValue,
               !favouriteIDs.contains(named) {
                b["favouriteId"] = .string(named)
            }
            b["customTitle"] = tab.customTitle.map(JSONValue.string) ?? .null
            out[key] = b
        }

        // Spaces, in their order.
        let spaces = snapshot.spaces.filter { !local.spaces.contains($0.id) }
        let spaceKeys = spaces.map { RecordKey(.space, $0.id.uuidString) }
        let spacePositions = positions(spaceKeys)
        for space in spaces {
            let key = RecordKey(.space, space.id.uuidString)
            var b = body(key)
            b["name"] = .string(space.name)
            b["symbol"] = .string(space.symbol)
            b["colorIndex"] = .number(Double(space.colorIndex))
            b["themeHue"] = space.themeHue.map(JSONValue.number) ?? .null
            b["themeShade"] = space.themeShade.map(JSONValue.number) ?? .null
            b["appearance"] = space.appearance.map(JSONValue.string) ?? .null
            // Only once there is some, or was: a Space without grain stays as earlier versions wrote it.
            if space.themeGrain != nil || b["themeGrain"] != nil {
                b["themeGrain"] = space.themeGrain.map(JSONValue.number) ?? .null
            }
            // The same for a mix of colours.
            if space.themeMix != nil || b["themeMix"] != nil {
                b["themeMix"] = space.themeMix.map { .string(ThemePoint.text($0)) } ?? .null
            }
            b["position"] = .string(spacePositions[key]!)
            out[key] = b

            let spaceID = space.id.uuidString
            let tabsByID = Dictionary(space.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

            // Pinned: the folder tree, level by level, leaving out what stays on this device.
            func walk(_ nodes: [PinnedNode], parent: String?) {
                let kept = nodes.filter { node in
                    switch node {
                    case .tab(let id): !local.tabs.contains(id) && tabsByID[id] != nil
                    case .folder(let f): !local.folders.contains(f.id)
                    }
                }
                let keys = kept.map { node -> RecordKey in
                    if case .folder = node { RecordKey(.folder, node.id.uuidString) } else { RecordKey(.tab, node.id.uuidString) }
                }
                let made = positions(keys)
                for (node, key) in zip(kept, keys) {
                    let place = Place(spaceId: spaceID, section: .pinned, parentId: parent, position: made[key]!)
                    switch node {
                    case .tab(let id):
                        addTab(tabsByID[id]!, place: place)
                    case .folder(let f):
                        var fb = body(key)
                        fb["place"] = place.json
                        fb["name"] = .string(f.name)
                        // Only once there is one, or was: an untouched folder stays as earlier versions wrote it.
                        if f.color != nil || fb["color"] != nil { fb["color"] = f.color.map(JSONValue.string) ?? .null }
                        if f.symbol != nil || fb["symbol"] != nil { fb["symbol"] = f.symbol.map(JSONValue.string) ?? .null }
                        out[key] = fb
                        walk(f.children, parent: f.id.uuidString)
                    }
                }
            }
            walk(PinnedOutline.reconciled(space.pinnedLayout ?? [], tabs: space.pinned.map(\.id)), parent: nil)

            // Today.
            let today = space.today.filter { !local.tabs.contains($0.id) }
            let todayPositions = positions(today.map { RecordKey(.tab, $0.id.uuidString) })
            for tab in today {
                addTab(tab, place: Place(spaceId: spaceID, section: .today,
                                         position: todayPositions[RecordKey(.tab, tab.id.uuidString)]!))
            }
        }

        // The archive: one list, newest first.
        let archive = snapshot.archive.filter { !local.tabs.contains($0.id) }
        let archivePositions = positions(archive.map { RecordKey(.tab, $0.id.uuidString) })
        for tab in archive {
            addTab(tab, place: Place(spaceId: SyncIDs.archiveSpace, section: .archive,
                                     position: archivePositions[RecordKey(.tab, tab.id.uuidString)]!))
        }

        // Favourites, in their order.
        // One kept to a Space that isn't synced stays here with it.
        let favourites = FavoriteRulesOrder.sorted(snapshot.favorites).filter { $0.spaceID.map { !local.spaces.contains($0) } ?? true }
        let favPositions = positions(favourites.map { RecordKey(.favourite, $0.id.uuidString) })
        for fav in favourites {
            let key = RecordKey(.favourite, fav.id.uuidString)
            var b = body(key)
            b["url"] = .string(fav.url.absoluteString)
            b["title"] = .string(fav.title)
            b["name"] = fav.customName.map(JSONValue.string) ?? .null
            b["position"] = .string(favPositions[key]!)
            if fav.spaceID != nil || b["spaceId"] != nil { b["spaceId"] = fav.spaceID.map { .string($0.uuidString) } ?? .null }
            out[key] = b
        }

        // Saved sites.
        for site in snapshot.saved ?? [] {
            let key = RecordKey(.saved, site.id.uuidString)
            var b = body(key)
            b["url"] = .string(site.url.absoluteString)
            b["title"] = .string(site.title)
            b["savedAt"] = .number(SyncTime.ms(site.savedAt))
            out[key] = b
        }

        // Settings.
        if let settings = snapshot.settings {
            for (name, value) in SyncedSettings.values(of: settings) {
                let key = RecordKey(.setting, name)
                var b = body(key)
                b["value"] = value
                out[key] = b
            }
        }

        return LocalRecords(records: out, frozen: local.keys)
    }
}

/// Favourites in the order they show (by `order`, then id so equal orders are stable).
enum FavoriteRulesOrder {
    static func sorted(_ favorites: [Favorite]) -> [Favorite] {
        favorites.sorted { ($0.order, $0.id.uuidString) < ($1.order, $1.id.uuidString) }
    }
}
