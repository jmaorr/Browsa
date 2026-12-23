import Foundation
import BrowserCore
import Suggest

/// What rebuilding a snapshot did that the app needs to act on.
public struct BuildReport: Equatable, Sendable {
    /// Tabs that were in a Space (pinned or Today) and no longer are: deleted, archived or gone with their Space.
    /// If one is on screen, the app closes it and picks the successor by its usual close rule.
    public var removedOpenTabIDs: Set<UUID> = []
    /// Tabs whose address now comes from another device. Load it when the tab is next shown (or follow it if
    /// it's on screen); the load that results must not be sent back (see `PageSender.noteRemotePage`).
    public var remotePages: [UUID: URL] = [:]
    /// Records that couldn't be placed yet (their Space or folder hasn't arrived, or isn't on this device).
    /// They're kept in the shadow and never treated as deleted.
    public var held: Set<RecordKey> = []
    /// A Space made because none was left (`SpaceRules.ensureRegularSpace`).
    public var createdSpaceID: UUID?
    /// Spaces that exist only because none was left, not uploaded yet (see `SyncState.provisionalSpaces`).
    public var provisionalSpaces: Set<UUID> = []
    /// Synced settings whose value this version couldn't read, with the local value left in place.
    public var unappliedSettings: [String: JSONValue] = [:]
    /// Tabs that lost a favourite to a lower-id tab in the same Space.
    public var releasedFavouriteTabIDs: Set<UUID> = []

    public init() {}
}

/// Rebuilds the synced parts of a snapshot from records: applying remote records, acks, repairs and rejections
/// is always "update the shadow, then rebuild from it (with the outbox laid over)", so a refused change is undone
/// by the same path that applies one from another device, and nothing echoes back.
///
/// Everything per device is kept from the old snapshot: selection, whether a sidebar or folder is open, each tab's
/// `interactionState` and `windowKey`, profiles, per-device settings. So is everything that stays on this
/// device, where it was: excluded Spaces, Live Folders and their tabs, tabs at device-only addresses.
@MainActor
public enum SnapshotBuilder {
    /// - records: what the server holds once the outbox is through (`Shadow.bodies(overlaying:)`), live only.
    /// - remotePages: tabs whose `page` changed in what just arrived; only these (and tabs new to this device)
    ///   take their address from the records. Every other tab keeps its own address, which this device sends
    ///   by explicit calls when a navigation settles.
    public static func build(from records: [RecordKey: RecordBody], onto old: BrowserSnapshot,
                             exclusions: SyncExclusions = SyncExclusions(),
                             remotePages: Set<UUID> = [], ensuringASpace: Bool = true,
                             provisional: Set<UUID> = []) -> (BrowserSnapshot, BuildReport) {
        var report = BuildReport()
        let local = LocalOnly(old, exclusions)

        // Old tabs by id, wherever they were.
        var oldTabs: [UUID: TabRecord] = [:]
        for tab in old.spaces.flatMap({ $0.pinned + $0.today }) + old.archive where oldTabs[tab.id] == nil { oldTabs[tab.id] = tab }
        let oldSpaces = Dictionary(old.spaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var oldFolders: [UUID: PinnedFolder] = [:]
        for s in old.spaces {
            for entry in PinnedOutline.folders(s.pinnedLayout ?? []) { oldFolders[entry.folder.id] = entry.folder }
        }

        // Sort the records out by kind.
        var spaceRecords: [(id: UUID, body: RecordBody)] = []
        var folderPlaces: [UUID: (place: Place, body: RecordBody)] = [:]
        var tabPlaces: [UUID: (place: Place, body: RecordBody)] = [:]
        var favourites: [(id: UUID, body: RecordBody)] = []
        var saved: [SavedSite] = []
        var settings: [String: JSONValue] = [:]
        for (key, body) in records {
            switch key.kind {
            case .space:
                if let id = UUID(uuidString: key.id), !exclusions.spaceIDs.contains(id) { spaceRecords.append((id, body)) }
                else { report.held.insert(key) }
            case .folder:
                if let id = UUID(uuidString: key.id), let place = Place(json: body["place"]) { folderPlaces[id] = (place, body) }
                else { report.held.insert(key) }
            case .tab:
                if let id = UUID(uuidString: key.id), let place = Place(json: body["place"]) { tabPlaces[id] = (place, body) }
                else { report.held.insert(key) }
            case .favourite:
                if let id = UUID(uuidString: key.id), body["url"]?.stringValue.flatMap(URL.init(string:)) != nil { favourites.append((id, body)) }
                else { report.held.insert(key) }
            case .saved:
                if let id = UUID(uuidString: key.id), let url = body["url"]?.stringValue.flatMap(URL.init(string:)) {
                    saved.append(SavedSite(id: id, url: url, title: body["title"]?.stringValue ?? "",
                                           savedAt: SyncTime.date(body["savedAt"]?.numberValue ?? 0)))
                } else { report.held.insert(key) }
            case .setting:
                if let v = body["value"] { settings[key.id] = v }
            default:
                break
            }
        }

        let shownSpaces = Set(spaceRecords.map(\.id.uuidString))
        let favouriteIDs = Set(favourites.map(\.id))

        // Which folders can be shown: pinned, in a Space shown here, every folder above them too, no loops, and
        // none of them something this device keeps to itself.
        var folderOK: [UUID: Bool] = [:]
        func folderPlaceable(_ id: UUID, _ seen: Set<UUID> = []) -> Bool {
            if let known = folderOK[id] { return known }
            guard !seen.contains(id), !local.folders.contains(id), let (place, _) = folderPlaces[id],
                  place.section == .pinned, shownSpaces.contains(place.spaceId) else { folderOK[id] = false; return false }
            var ok = true
            if let parent = place.parentId {
                ok = UUID(uuidString: parent).map { folderPlaceable($0, seen.union([id])) } ?? false
            }
            folderOK[id] = ok
            return ok
        }
        for id in folderPlaces.keys where !folderPlaceable(id) { report.held.insert(RecordKey(.folder, id.uuidString)) }

        // A tab record as this device keeps it.
        func tabRecord(_ id: UUID, place: Place, body: RecordBody) -> TabRecord {
            let before = oldTabs[id]
            let page = body["page"]?.objectValue
            let remoteURL = page?["url"]?.stringValue.flatMap(URL.init(string:))
            let remoteTitle = page?["title"]?.stringValue ?? ""
            var tab = before ?? BrowserTab(id: id, url: remoteURL, title: remoteTitle, lastActive: .distantPast).record
            if before != nil, remotePages.contains(id), page != nil {
                if tab.url != remoteURL {
                    // A restore must not bring the old page back (client revisions, item 5).
                    tab.interactionState = nil
                    if let remoteURL { report.remotePages[id] = remoteURL }
                }
                tab.url = remoteURL
                tab.title = remoteTitle
            } else if before == nil, let remoteURL {
                report.remotePages[id] = remoteURL
            }
            tab.isPinned = place.section == .pinned
            // The later time wins, as on the server: a local time not sent yet (it's sent coarsely) is kept.
            // Never lowered: the later of the two wins, as on the server (times are sent coarsely, so the record
            // is often behind this device). The one exception is a local time from a clock running fast, which
            // the server lowered to its own clock plus 5 minutes: that one follows the record.
            if let ms = body["lastActive"]?.numberValue {
                let remote = SyncTime.date(ms)
                if before == nil || remote > tab.lastActive || LastActive.isFromAFastClock(tab.lastActive) {
                    tab.lastActive = remote
                }
            }
            // A favourite this device doesn't have counts as none.
            tab.favoriteID = body["favouriteId"]?.stringValue.flatMap(UUID.init(uuidString:)).flatMap { favouriteIDs.contains($0) ? $0 : nil }
            tab.customTitle = body["customTitle"]?.stringValue
            return tab
        }

        // Tabs grouped by where they go.
        var pinnedByParent: [String: [String: [(UUID, Place, RecordBody)]]] = [:]   // space -> parent ("" top) -> tabs and folders
        var todayBySpace: [String: [(UUID, Place, RecordBody)]] = [:]
        var archived: [(UUID, Place, RecordBody)] = []
        for (id, (place, body)) in tabPlaces {
            if local.tabs.contains(id) { continue }   // stays as this device has it
            switch place.section {
            case .archive:
                archived.append((id, place, body))
            case .today:
                if shownSpaces.contains(place.spaceId) { todayBySpace[place.spaceId, default: []].append((id, place, body)) }
                else { report.held.insert(RecordKey(.tab, id.uuidString)) }
            case .pinned:
                if let parent = place.parentId {
                    guard let pid = UUID(uuidString: parent), folderPlaceable(pid), let fp = folderPlaces[pid]?.place else {
                        report.held.insert(RecordKey(.tab, id.uuidString)); continue
                    }
                    pinnedByParent[fp.spaceId, default: [:]][parent, default: []].append((id, place, body))
                } else if shownSpaces.contains(place.spaceId) {
                    pinnedByParent[place.spaceId, default: [:]]["", default: []].append((id, place, body))
                } else {
                    report.held.insert(RecordKey(.tab, id.uuidString))
                }
            }
        }
        var foldersByParent: [String: [String: [(UUID, Place, RecordBody)]]] = [:]
        for (id, (place, body)) in folderPlaces where folderOK[id] == true {
            let space = place.parentId.flatMap { UUID(uuidString: $0) }.flatMap { folderPlaces[$0]?.place.spaceId } ?? place.spaceId
            foldersByParent[space, default: [:]][place.parentId ?? "", default: []].append((id, place, body))
        }

        func sortedEntries(_ items: [(UUID, Place, RecordBody)]) -> [(UUID, Place, RecordBody)] {
            items.sorted { ($0.1.position, $0.0.uuidString) < ($1.1.position, $1.0.uuidString) }
        }

        // Spaces.
        var newSpaces: [SpaceRecord] = []
        let orderedSpaces = spaceRecords.sorted {
            ($0.body["position"]?.stringValue ?? "", $0.id.uuidString) < ($1.body["position"]?.stringValue ?? "", $1.id.uuidString)
        }
        for (id, body) in orderedSpaces {
            let sid = id.uuidString
            let before = oldSpaces[id]
            var space = before ?? Space(id: id, name: "").record
            space.name = body["name"]?.stringValue ?? space.name
            space.symbol = body["symbol"]?.stringValue ?? space.symbol
            space.colorIndex = body["colorIndex"]?.numberValue.map { Int($0) } ?? space.colorIndex
            space.themeHue = body["themeHue"]?.numberValue
            space.themeShade = body["themeShade"]?.numberValue
            space.appearance = body["appearance"]?.stringValue
            space.themeGrain = body["themeGrain"]?.numberValue
            space.themeMix = body["themeMix"]?.stringValue.flatMap(ThemePoint.points)

            // Pinned tree from the records.
            var pinnedTabs: [UUID: TabRecord] = [:]
            func children(_ parent: String) -> [PinnedNode] {
                let items = (foldersByParent[sid]?[parent] ?? []).map { ($0, true) } + (pinnedByParent[sid]?[parent] ?? []).map { ($0, false) }
                let sorted = items.sorted { ($0.0.1.position, $0.0.0.uuidString) < ($1.0.1.position, $1.0.0.uuidString) }
                return sorted.map { entry, isFolder in
                    let (nid, place, b) = entry
                    if isFolder {
                        return .folder(PinnedFolder(id: nid, name: b["name"]?.stringValue ?? oldFolders[nid]?.name ?? "Folder",
                                                    isOpen: oldFolders[nid]?.isOpen ?? true, children: children(nid.uuidString),
                                                    color: b["color"]?.stringValue, symbol: b["symbol"]?.stringValue))
                    }
                    pinnedTabs[nid] = tabRecord(nid, place: place, body: b)
                    return .tab(nid)
                }
            }
            var tree = children("")

            // Put back what this device keeps to itself, next to what it sat beside.
            if let before {
                let oldTree = PinnedOutline.reconciled(before.pinnedLayout ?? [], tabs: before.pinned.map(\.id))
                let oldByID = Dictionary(before.pinned.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                func keep(_ node: PinnedNode) -> Bool {
                    switch node {
                    case .tab(let t): local.tabs.contains(t)
                    case .folder(let f): local.folders.contains(f.id)
                    }
                }
                func restore(_ nodes: [PinnedNode], parent: UUID?) {
                    for (i, node) in nodes.enumerated() {
                        if keep(node) {
                            let parentThere = parent == nil || PinnedOutline.folder(parent!, in: tree) != nil
                            let anchor = nodes[..<i].reversed().first { PinnedOutline.place(of: $0.id, in: tree) != nil }
                            let place: PinnedPlace
                            if let anchor, let at = PinnedOutline.place(of: anchor.id, in: tree) {
                                place = PinnedPlace(parent: at.parent, index: at.index + 1)
                            } else if parentThere {
                                place = PinnedPlace(parent: parent, index: 0)
                            } else {
                                place = PinnedPlace(parent: nil, index: tree.count)
                            }
                            tree = PinnedOutline.inserting(node, at: place, in: tree)
                            for t in PinnedOutline.tabIDs([node]) { if let r = oldByID[t] { pinnedTabs[t] = r } }
                        } else if case .folder(let f) = node {
                            restore(f.children, parent: f.id)
                        }
                    }
                }
                restore(oldTree, parent: nil)
            }
            space.pinned = PinnedOutline.tabIDs(tree).compactMap { pinnedTabs[$0] }
            space.pinnedLayout = tree.contains { $0.folder != nil } ? tree : nil

            // Today.
            var today = sortedEntries(todayBySpace[sid] ?? []).map { tabRecord($0.0, place: $0.1, body: $0.2) }
            if let before {
                today = anchored(today, old: before.today, keep: { local.tabs.contains($0.id) }, id: \.id)
            }
            space.today = today
            newSpaces.append(space)
        }

        // Excluded Spaces stay where they were.
        for (i, space) in old.spaces.enumerated() where local.spaces.contains(space.id) {
            newSpaces.insert(space, at: min(i, newSpaces.count))
        }

        // A provisional Space (made earlier because none was left, never uploaded) stays as this device has it
        // while it's still the only one, or once something has been put in it; otherwise it goes.
        let synced = newSpaces.filter { !local.spaces.contains($0.id) }
        for (i, space) in old.spaces.enumerated() where provisional.contains(space.id) && !synced.contains(where: { $0.id == space.id }) {
            guard synced.isEmpty || !(space.pinned.isEmpty && space.today.isEmpty) else { continue }
            newSpaces.insert(space, at: min(i, newSpaces.count))
            report.provisionalSpaces.insert(space.id)
        }

        // There must always be an ordinary Space.
        var live = newSpaces.filter { !local.spaces.contains($0.id) }.map(Space.init)
        if ensuringASpace, let made = SpaceRules.ensureRegularSpace(in: &live) {
            newSpaces.insert(made.record, at: 0)
            report.createdSpaceID = made.id
            report.provisionalSpaces.insert(made.id)
        }

        // The lower tab id keeps a favourite two tabs in one Space name (client revisions, item 4).
        for s in newSpaces.indices where !local.spaces.contains(newSpaces[s].id) {
            var owner: [UUID: UUID] = [:]
            for tab in (newSpaces[s].pinned + newSpaces[s].today) {
                guard let fav = tab.favoriteID else { continue }
                if let other = owner[fav] { owner[fav] = min(other.uuidString, tab.id.uuidString) == other.uuidString ? other : tab.id }
                else { owner[fav] = tab.id }
            }
            func release(_ tabs: inout [TabRecord]) {
                for t in tabs.indices {
                    if let fav = tabs[t].favoriteID, owner[fav] != tabs[t].id {
                        tabs[t].favoriteID = nil
                        report.releasedFavouriteTabIDs.insert(tabs[t].id)
                    }
                }
            }
            release(&newSpaces[s].pinned)
            release(&newSpaces[s].today)
        }

        // The archive.
        var archive = sortedEntries(archived).map { tabRecord($0.0, place: $0.1, body: $0.2) }
        for i in archive.indices { archive[i].isPinned = false }
        archive = anchored(archive, old: old.archive, keep: { local.tabs.contains($0.id) }, id: \.id)

        // Favourites in order, numbered 0, 1, 2…
        let orderedFavourites = favourites.sorted {
            ($0.body["position"]?.stringValue ?? "", $0.id.uuidString) < ($1.body["position"]?.stringValue ?? "", $1.id.uuidString)
        }
        let newFavourites = orderedFavourites.filter { !local.favourites.contains($0.id) }.enumerated().map { i, f in
            Favorite(id: f.id, url: URL(string: f.body["url"]!.stringValue!)!, title: f.body["title"]?.stringValue ?? "",
                     customName: f.body["name"]?.stringValue, order: i,
                     spaceID: f.body["spaceId"]?.stringValue.flatMap(UUID.init(uuidString:)))
        }
            // Kept to a Space this device doesn't sync: it was never sent.
            + old.favorites.filter { $0.spaceID.map(local.spaces.contains) ?? false }

        // Settings: the synced ones from the records, the rest as they were.
        var newSettings = old.settings ?? BrowserSettings()
        for (key, value) in settings where !SyncedSettings.apply(key, value, to: &newSettings) {
            if let local = SyncedSettings.values(of: newSettings)[key] { report.unappliedSettings[key] = local }
        }

        var snapshot = old
        snapshot.spaces = newSpaces
        snapshot.archive = archive
        snapshot.favorites = newFavourites
        snapshot.saved = saved.sorted { $0.savedAt != $1.savedAt ? $0.savedAt > $1.savedAt : $0.id.uuidString < $1.id.uuidString }
        snapshot.settings = (old.settings == nil && settings.isEmpty) ? nil : newSettings
        if let selected = snapshot.selectedSpaceID, !newSpaces.contains(where: { $0.id == selected }) {
            snapshot.selectedSpaceID = newSpaces.first { !local.spaces.contains($0.id) }?.id
        }

        let openBefore = Set(old.spaces.flatMap { $0.pinned + $0.today }.map(\.id))
        let openAfter = Set(newSpaces.flatMap { $0.pinned + $0.today }.map(\.id))
        report.removedOpenTabIDs = openBefore.subtracting(openAfter)
        return (snapshot, report)
    }

    /// `items` with each old item that `keep` says stays put back in, just after the old item before it that's
    /// still there (or at the start).
    static func anchored<T, ID: Hashable>(_ items: [T], old: [T], keep: (T) -> Bool, id: (T) -> ID) -> [T] {
        var out = items
        for (i, item) in old.enumerated() where keep(item) {
            var at = 0
            for j in stride(from: i - 1, through: 0, by: -1) {
                if let k = out.firstIndex(where: { id($0) == id(old[j]) }) { at = k + 1; break }
            }
            out.insert(item, at: at)
        }
        return out
    }
}
