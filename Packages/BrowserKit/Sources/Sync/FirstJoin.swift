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
    /// - local: this device's snapshot (already without what the account has deleted: see `dropping`).
    /// - account: the account's state, built from its records (`SnapshotBuilder.build` onto a snapshot with no
    ///   Spaces and this device's settings, so synced settings are the account's and the rest are this device's).
    public static func merge(local: BrowserSnapshot, account: BrowserSnapshot,
                             exclusions: SyncExclusions = SyncExclusions()) -> (BrowserSnapshot, IDRemap) {
        var remap = IDRemap()
        func norm(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        // Favourites: the same id is the same favourite; otherwise by normalised address. The account's order
        // first, new ones after.
        var favourites = FavoriteRulesOrder.sorted(account.favorites)
        let accountFavIDs = Set(favourites.map(\.id))
        for fav in FavoriteRulesOrder.sorted(local.favorites) where !accountFavIDs.contains(fav.id) {
            let key = URLNormalizer.key(for: fav.url)
            if let match = favourites.first(where: { URLNormalizer.key(for: $0.url) == key && ($0.spaceID == nil || $0.spaceID == fav.spaceID) }) {
                remap.favourites[fav.id] = match.id
            } else {
                favourites.append(fav)
            }
        }
        for i in favourites.indices { favourites[i].order = i }

        // Every tab id the account already has: a local tab with one of them is the same tab (the account's wins).
        let accountTabIDs = Set(account.spaces.flatMap { $0.pinned + $0.today }.map(\.id) + account.archive.map(\.id))
        // Folders likewise: a local folder the account has is the account's (its own tabs stay, where it was).
        let accountFolderIDs = Set(account.spaces.flatMap { PinnedOutline.folders($0.pinnedLayout ?? []).map(\.folder.id) })
        func localTree(_ space: SpaceRecord, tabs: [TabRecord]) -> [PinnedNode] {
            var tree = PinnedOutline.reconciled(space.pinnedLayout ?? [], tabs: tabs.map(\.id))
            for id in accountFolderIDs where PinnedOutline.folder(id, in: tree) != nil { tree = PinnedOutline.dissolving(id, in: tree) }
            return tree
        }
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
        // The same id first (a Space renamed elsewhere is still the same Space), then the name.
        let accountSpaceIDs = Set(spaces.map(\.id))
        let byID = local.spaces.filter { accountSpaceIDs.contains($0.id) }
        let others = local.spaces.filter { !accountSpaceIDs.contains($0.id) }
        for space in byID + others {
            if exclusions.spaceIDs.contains(space.id) { unmatched.append(space); continue }
            let sameID = spaces.firstIndex { $0.id == space.id }
            guard let i = sameID ?? spaces.firstIndex(where: { !matched.contains($0.id) && !accountSpaceIDs.contains(space.id)
                                                                   && norm($0.name) == norm(space.name) }) else {
                var s = space
                s.pinned = repoint(s.pinned)
                s.today = repoint(s.today)
                let tree = localTree(s, tabs: s.pinned)
                s.pinnedLayout = tree.contains { $0.folder != nil } ? tree : nil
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
            let localTree = localTree(space, tabs: localPinned)
            merged.pinned += localPinned
            let tree = accountTree + localTree
            merged.pinnedLayout = tree.contains { $0.folder != nil } ? PinnedOutline.reconciled(tree, tabs: merged.pinned.map(\.id)) : nil
            merged.today += repoint(space.today)
            merged.todayFolders = space.todayFolders
            spaces[i] = merged
        }
        // Keep the local order among the Spaces added, with excluded ones where they were relative to them.
        spaces += local.spaces.compactMap { l in unmatched.first { $0.id == l.id } }

        // A favourite kept to a Space follows it to the account's Space of the same name.
        for i in favourites.indices {
            if let s = favourites[i].spaceID, let to = remap.spaces[s] { favourites[i].spaceID = to }
        }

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

    /// The snapshot without the records the account holds as deleted: their Spaces (with their tabs), tabs,
    /// folders (what they held stays, where they were), favourites and saved sites.
    public static func dropping(_ deleted: Set<RecordKey>, from snapshot: BrowserSnapshot) -> BrowserSnapshot {
        guard !deleted.isEmpty else { return snapshot }
        func gone(_ kind: RecordKind, _ id: UUID) -> Bool { deleted.contains(RecordKey(kind, id.uuidString)) }
        var out = snapshot
        out.spaces = out.spaces.filter { !gone(.space, $0.id) }.map { space in
            var s = space
            s.pinned.removeAll { gone(.tab, $0.id) }
            s.today.removeAll { gone(.tab, $0.id) }
            var tree = PinnedOutline.reconciled(s.pinnedLayout ?? [], tabs: s.pinned.map(\.id))
            for entry in PinnedOutline.folders(tree) where gone(.folder, entry.folder.id) {
                tree = PinnedOutline.dissolving(entry.folder.id, in: tree)
            }
            s.pinnedLayout = tree.contains { $0.folder != nil } ? tree : nil
            return s
        }
        out.archive.removeAll { gone(.tab, $0.id) }
        out.favorites.removeAll { gone(.favourite, $0.id) }
        out.saved?.removeAll { gone(.saved, $0.id) }
        return out
    }
}
