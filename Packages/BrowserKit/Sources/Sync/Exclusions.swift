import Foundation
import BrowserCore

/// What stays on this device and is never sent (sync/PROTOCOL.md, "What is never sent"). The app passes it in;
/// nothing here looks anything up.
public struct SyncExclusions: Sendable {
    /// Spaces that never sync: the Mac's Agent Space (the Private Space is never in a snapshot at all).
    public var spaceIDs: Set<UUID>
    /// Tabs that never sync whatever their address: tabs on the Mac's Chromium engine, say.
    public var tabIDs: Set<UUID>
    /// Whether an address only means something on this device. Defaults to `isDeviceOnlyAddress`; the app can
    /// widen it.
    public var isDeviceOnly: @Sendable (URL) -> Bool

    public init(spaceIDs: Set<UUID> = [], tabIDs: Set<UUID> = [],
                isDeviceOnly: @escaping @Sendable (URL) -> Bool = SyncExclusions.isDeviceOnlyAddress) {
        self.spaceIDs = spaceIDs
        self.tabIDs = tabIDs
        self.isDeviceOnly = isDeviceOnly
    }

    /// `browsa://`, `file://`, `about:`, extension pages, data and blob addresses, and anything on a local host
    /// (`localhost`, private and link-local addresses, `.local` names; see `LocalNetwork`).
    public static func isDeviceOnlyAddress(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return true }
        guard let host = url.host(), !host.isEmpty else { return true }
        return LocalNetwork.contains(host: host)
    }

    /// Whether a tab stays on this device: excluded by id, no address yet (a blank new tab), or a device-only address.
    public func excludes(tabID: UUID, url: URL?) -> Bool {
        guard !tabIDs.contains(tabID), let url else { return true }
        return isDeviceOnly(url)
    }
}

/// The parts of a snapshot that stay on this device, worked out once so the mapper and the builder agree.
struct LocalOnly {
    /// Excluded Spaces present in the snapshot.
    var spaces: Set<UUID> = []
    /// Tabs that stay here: by id or address, inside a Live Folder, or in an excluded Space.
    var tabs: Set<UUID> = []
    /// Live Folders and every folder inside one, and every folder in an excluded Space.
    var folders: Set<UUID> = []
    /// Favourites kept to an excluded Space.
    var favourites: Set<UUID> = []

    init(_ snapshot: BrowserSnapshot, _ exclusions: SyncExclusions) {
        for space in snapshot.spaces {
            let tree = PinnedOutline.reconciled(space.pinnedLayout ?? [], tabs: space.pinned.map(\.id))
            if exclusions.spaceIDs.contains(space.id) {
                spaces.insert(space.id)
                tabs.formUnion((space.pinned + space.today).map(\.id))
                folders.formUnion(PinnedOutline.folders(tree).map(\.folder.id))
                continue
            }
            for entry in PinnedOutline.folders(tree) where entry.folder.live != nil {
                folders.insert(entry.folder.id)
                folders.formUnion(PinnedOutline.folders(entry.folder.children).map(\.folder.id))
                tabs.formUnion(PinnedOutline.tabIDs(entry.folder.children))
                tabs.formUnion(entry.folder.live?.items.map(\.tabID) ?? [])
            }
            for tab in space.pinned + space.today where exclusions.excludes(tabID: tab.id, url: tab.url) {
                tabs.insert(tab.id)
            }
        }
        favourites = Set(snapshot.favorites.filter { $0.spaceID.map(spaces.contains) ?? false }.map(\.id))
        for tab in snapshot.archive where exclusions.excludes(tabID: tab.id, url: tab.url) { tabs.insert(tab.id) }
    }

    var keys: Set<RecordKey> {
        Set(spaces.map { RecordKey(.space, $0.uuidString) } + tabs.map { RecordKey(.tab, $0.uuidString) }
            + folders.map { RecordKey(.folder, $0.uuidString) } + favourites.map { RecordKey(.favourite, $0.uuidString) })
    }
}
