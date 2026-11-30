import Foundation
import BrowserCore
import Suggest

/// Ids that changed when this device joined an account, for the app to repoint what it keeps outside the
/// snapshot: Space Routing rules, Live Folder owners, the Agent Space id (the snapshot itself is already
/// repointed: tabs' favourites, the Space for outside links, the selected Space).
public struct IDRemap: Equatable, Sendable {
    /// Old local Space id to the account's Space id, for Spaces matched by name.
    public var spaces: [UUID: UUID] = [:]
    /// Old local favourite id to the account's favourite id, for favourites matched by address.
    public var favourites: [UUID: UUID] = [:]
    public init() {}
}

/// True first join: signing in on a device that already has data, against an account that has data, with no
/// shadow at all (design, "Signing in on a device that already has data"). Keeps everything on both sides.
@MainActor
public enum FirstJoin {
    /// - local: this device's snapshot.
    /// - account: the account's state, built from its records (`SnapshotBuilder.build` onto a snapshot with no
    ///   Spaces and this device's settings, so synced settings are the account's and the rest are this device's).
    public static func merge(local: BrowserSnapshot, account: BrowserSnapshot,
                             exclusions: SyncExclusions = SyncExclusions()) -> (BrowserSnapshot, IDRemap) {
        var remap = IDRemap()
        func norm(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        // Favourites by normalised address; the account's order first, new ones after.
        var favourites = FavoriteRulesOrder.sorted(account.favorites)
        let accountFavIDs = Set(favourites.map(\.id))
        for fav in FavoriteRulesOrder.sorted(local.favorites) {
            let key = URLNormalizer.key(for: fav.url)
            if let match = favourites.first(where: { URLNormalizer.key(for: $0.url) == key }) {
                if match.id != fav.id { remap.favourites[fav.id] = match.id }
            } else if !accountFavIDs.contains(fav.id) {
                favourites.append(fav)
            }
        }
        for i in favourites.indices { favourites[i].order = i }

        // Every tab id the account already has: a local tab with one of them is the same tab (the account's wins).
        let accountTabIDs = Set(account.spaces.flatMap { $0.pinned + $0.today }.map(\.id) + account.archive.map(\.id))
        func repoint(_ tabs: [TabRecord]) -> [TabRecord] {
            tabs.filter { !accountTabIDs.contains($0.id) }.map { tab in
                var t = tab
                if let f = t.favoriteID, let to = remap.favourites[f] { t.favoriteID = to }
                return t
            }
        }

        // Spaces by name, ignoring case and surrounding spaces. The account's attributes and order win; this
        // device's tabs go after the account's in each section.
        var spaces = account.spaces
        var matched = Set<UUID>()
        var unmatched: [SpaceRecord] = []
        for space in local.spaces {
            if exclusions.spaceIDs.contains(space.id) { unmatched.append(space); continue }
            guard let i = spaces.firstIndex(where: { !matched.contains($0.id) && norm($0.name) == norm(space.name) }) else {
                var s = space
                s.pinned = repoint(s.pinned)
                s.today = repoint(s.today)
                unmatched.append(s)
                continue
            }
            matched.insert(spaces[i].id)
            if spaces[i].id != space.id { remap.spaces[space.id] = spaces[i].id }
            var merged = spaces[i]
            merged.selectedTabID = space.selectedTabID
            merged.isSidebarOpen = space.isSidebarOpen
            merged.profileID = space.profileID
            let localPinned = repoint(space.pinned)
            let accountTree = PinnedOutline.reconciled(merged.pinnedLayout ?? [], tabs: merged.pinned.map(\.id))
            let localTree = PinnedOutline.reconciled(space.pinnedLayout ?? [], tabs: localPinned.map(\.id))
            merged.pinned += localPinned
            let tree = accountTree + localTree
            merged.pinnedLayout = tree.contains { $0.folder != nil } ? PinnedOutline.reconciled(tree, tabs: merged.pinned.map(\.id)) : nil
            merged.today += repoint(space.today)
            spaces[i] = merged
        }
        spaces += unmatched

        // Archives combined, newest first, to the usual limit.
        var seen = Set<UUID>()
        let archive = (account.archive + repoint(local.archive))
            .sorted { $0.lastActive > $1.lastActive }
            .filter { seen.insert($0.id).inserted }
            .prefix(ArchiveRules.limit)

        var savedSeen = Set<UUID>()
        let saved = ((account.saved ?? []) + (local.saved ?? []))
            .filter { savedSeen.insert($0.id).inserted }
            .sorted { $0.savedAt > $1.savedAt }

        var out = local
        out.spaces = spaces
        out.favorites = favourites
        out.archive = Array(archive)
        out.saved = saved.isEmpty && local.saved == nil ? nil : saved
        out.settings = account.settings ?? local.settings
        if let s = out.settings?.externalLinksSpaceID, let to = remap.spaces[s] { out.settings?.externalLinksSpaceID = to }
        if let s = out.selectedSpaceID, let to = remap.spaces[s] { out.selectedSpaceID = to }
        return (out, remap)
    }
}
