import Foundation
import CryptoKit

// "Share pinned tabs across Spaces" (Mac, Settings › Tabs & Windows). Each Space still keeps its own
// pinned tabs, so a shared pin signs in with its Space's profile and keeps its own page and history,
// the way a favourite opens its own tab in each Space. What's shared is the set of pins and how they're
// arranged: pinning, unpinning, reordering, folders and renames in one Space happen in every Space.
//
// The tabs that stand for the same pin carry the same `BrowserTab.pinKey`. The first tab is the pin's
// root (its key is its own id); the copy in another Space has an id worked out from the key and that
// Space's id (`copyID`). Because the copy's id is always the same, two Macs that both share pins and
// sync with each other make the same copies, and a copy that arrives from the other Mac is recognised
// as one instead of being shared again. Folders work the same way: each Space's copy of a folder has
// its own id (`copyID` of the first one's), because sync keeps folders by id.
//
// Live Folders aren't shared: they fill themselves per Space, and the GitHub one follows the Space's
// sign-in. They stay where they were in each Space and are left out of everything here.
//
// `reconcile` is pure: the Mac reads its Spaces into `SpaceInput`s, calls it after every change, and
// applies what comes back.

public enum SharedPins {
    public struct Pin: Equatable, Sendable {
        public var id: UUID
        public var key: UUID?
        public var url: URL?
        public var title: String
        public var customTitle: String?

        public init(id: UUID, key: UUID? = nil, url: URL?, title: String = "", customTitle: String? = nil) {
            self.id = id
            self.key = key
            self.url = url
            self.title = title
            self.customTitle = customTitle
        }
    }

    public struct SpaceInput: Equatable, Sendable {
        public var id: UUID
        /// The Space's pinned tabs.
        public var pins: [Pin]
        /// `Space.pinnedTree`: the pinned layout with every pinned tab in it.
        public var tree: [PinnedNode]

        public init(id: UUID, pins: [Pin], tree: [PinnedNode]) {
            self.id = id
            self.pins = pins
            self.tree = tree
        }
    }

    public struct SpaceOutput: Equatable, Sendable {
        public var id: UUID
        /// The Space's pinned tabs in sidebar order, every one with its key. Ids not among the input's
        /// pins are new copies to make.
        public var pins: [Pin]
        /// The pinned layout to set, by tab id, with the Space's own Live Folders where they were.
        public var tree: [PinnedNode]
        /// Pinned tabs to take away: the pin was unpinned or closed for good in another Space.
        public var removed: [UUID]
    }

    /// What every Space agreed on after the last pass. Kept between passes (not saved), so the next one
    /// can tell which Space changed. Nil at launch and when sharing is switched on: then every Space's
    /// pins are put together.
    public struct Shared: Equatable, Sendable {
        /// The layout by pin key, without Live Folders.
        public var tree: [PinnedNode]
        /// The names given to pins (`BrowserTab.customTitle`), by key. Nil for the page's own title.
        public var names: [UUID: String?]
        /// The Spaces that took part. A Space that didn't (a new one) gets the pins and changes nothing.
        public var spaceIDs: Set<UUID>
    }

    /// The id of the copy of pin `key` in `space`. The same on every device.
    public static func copyID(of key: UUID, in space: UUID) -> UUID {
        var bytes = [UInt8]()
        withUnsafeBytes(of: key.uuid) { bytes.append(contentsOf: $0) }
        withUnsafeBytes(of: space.uuid) { bytes.append(contentsOf: $0) }
        bytes.append(contentsOf: Array("browsa.sharedpin".utf8))
        var d = Array(SHA256.hash(data: bytes).prefix(16))
        d[6] = (d[6] & 0x0F) | 0x50 // version 5 style: name-based
        d[8] = (d[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7],
                           d[8], d[9], d[10], d[11], d[12], d[13], d[14], d[15]))
    }

    /// The address two pins have to share to be put together when their keys don't say: without the
    /// part after #, a trailing / or the case of the host.
    static func matchKey(_ url: URL?) -> String? {
        guard let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        c.fragment = nil
        c.host = c.host?.lowercased()
        var s = c.string ?? url.absoluteString
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    public static func reconcile(_ spaces: [SpaceInput], shared: Shared?, active: UUID?) -> (spaces: [SpaceOutput], shared: Shared) {
        guard !spaces.isEmpty else { return ([], Shared(tree: [], names: [:], spaceIDs: [])) }
        // The Space in front leads: its arrangement wins, and its unkeyed pins are matched first.
        let order = spaces.sorted { a, b in (a.id == active ? 0 : 1) < (b.id == active ? 0 : 1) }.map(\.id)
        var inputs = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0) })
        let live = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, liveTabIDs(in: $0.tree)) })

        // Every copy that could have been made, by its id: what it's a copy of.
        var candidates = Set<UUID>()
        for s in spaces {
            for p in s.pins where !live[s.id]!.contains(p.id) { candidates.insert(p.key ?? p.id) }
            for entry in PinnedOutline.folders(s.tree) where entry.folder.live == nil { candidates.insert(entry.folder.id) }
        }
        var copies: [UUID: UUID] = [:]
        for c in candidates { for s in spaces { copies[copyID(of: c, in: s.id)] = c } }

        // 1. Every shared pin gets a key.
        assignKeys(&inputs, order: order, live: live, copies: copies)

        // 2. Each Space's arrangement by key, without its Live Folders. A folder's key is the id of the
        // first of its copies, as a pin's is; each Space's copy has its own id, as sync needs.
        var keyTrees: [UUID: [PinnedNode]] = [:]
        var folderIDs: [UUID: [UUID: UUID]] = [:] // space -> folder key -> folder id
        for id in order {
            let input = inputs[id]!
            let keyOf = Dictionary(input.pins.compactMap { p in p.key.map { (p.id, $0) } }, uniquingKeysWith: { a, _ in a })
            var folders: [UUID: UUID] = [:]
            keyTrees[id] = byKey(input.tree, keyOf: keyOf, folderKey: { fid in
                var key = copies[fid] ?? fid
                if folders[key] != nil { key = fid } // two copies of one folder: the second is its own
                folders[key] = fid
                return key
            })
            folderIDs[id] = folders
        }

        // 3. What's shared now.
        var tree: [PinnedNode]
        var source: UUID?
        if let shared {
            let members = order.filter { shared.spaceIDs.contains($0) }
            let changed = members.filter { keyTrees[$0]! != shared.tree }
            let had = Set(PinnedOutline.tabIDs(shared.tree))
            var removed = Set<UUID>()
            for id in changed { removed.formUnion(had.subtracting(PinnedOutline.tabIDs(keyTrees[id]!))) }
            source = changed.first
            tree = source.map { keyTrees[$0]! } ?? shared.tree
            for key in removed { tree = PinnedOutline.removing(key, from: tree).0 }
            let hadFolders = Set(PinnedOutline.folders(shared.tree).map(\.folder.id))
            // Pins added in the other Spaces that changed, and in Spaces that are new (a Space synced
            // from a Mac that doesn't share pins brings its own).
            for id in order where id != source && (changed.contains(id) || !shared.spaceIDs.contains(id)) {
                tree = adding(from: keyTrees[id]!, into: tree, skipping: had.union(removed), skippingFolders: hadFolders)
            }
        } else {
            source = order[0]
            tree = keyTrees[order[0]]!
            for id in order.dropFirst() {
                tree = adding(from: keyTrees[id]!, into: tree, skipping: [], skippingFolders: [])
            }
        }
        let keys = PinnedOutline.tabIDs(tree)

        // Where a new copy starts, and what it's called: the pin in the Space that led, or the first that has it.
        let lookOrder = [source].compactMap { $0 } + order
        var template: [UUID: Pin] = [:]
        for id in lookOrder {
            for p in inputs[id]!.pins { if let k = p.key, template[k] == nil { template[k] = p } }
        }
        var names: [UUID: String?] = [:]
        for key in keys {
            let holders = lookOrder.compactMap { id in inputs[id]!.pins.first { $0.key == key } }
            if let old = shared?.names[key] {
                names[key] = holders.first { $0.customTitle != old }?.customTitle ?? old
            } else {
                names[key] = holders.first?.customTitle ?? nil
            }
        }

        // 4. Each Space's pins and layout.
        var outputs: [SpaceOutput] = []
        for s in spaces {
            let input = inputs[s.id]!
            let held = Dictionary(input.pins.compactMap { p in p.key.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
            var pinFor: [UUID: Pin] = [:] // by key
            for key in keys {
                if var p = held[key] {
                    p.customTitle = names[key] ?? nil
                    pinFor[key] = p
                } else {
                    let t = template[key]
                    pinFor[key] = Pin(id: copyID(of: key, in: s.id), key: key, url: t?.url, title: t?.title ?? "",
                                      customTitle: names[key] ?? nil)
                }
            }
            let folders = folderIDs[s.id] ?? [:]
            var idTree = byID(tree, pin: { pinFor[$0]!.id }, folder: { folders[$0] ?? copyID(of: $0, in: s.id) })
            // Its own Live Folders go back where they were (the folders they're in keep their ids here).
            for entry in liveFolders(in: input.tree) {
                idTree = PinnedOutline.inserting(entry.node, at: entry.place, in: idTree)
            }
            var all = Dictionary(input.pins.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for p in pinFor.values { all[p.id] = p }
            let ordered = PinnedOutline.tabIDs(idTree).compactMap { all[$0] }
            let kept = Set(ordered.map(\.id))
            outputs.append(SpaceOutput(id: s.id, pins: ordered, tree: idTree,
                                       removed: input.pins.map(\.id).filter { !kept.contains($0) }))
        }
        return (outputs, Shared(tree: tree, names: names, spaceIDs: Set(spaces.map(\.id))))
    }

    // MARK: Keys

    private static func assignKeys(_ inputs: inout [UUID: SpaceInput], order: [UUID], live: [UUID: Set<UUID>],
                                   copies: [UUID: UUID]) {
        // Keys already given out, and where, for matching by address.
        var byAddress: [String: [(space: UUID, key: UUID)]] = [:]
        for id in order {
            var seen = Set<UUID>()
            var input = inputs[id]!
            for i in input.pins.indices {
                if live[id]!.contains(input.pins[i].id) { input.pins[i].key = nil; continue }
                // A key twice in one Space: the second one is a pin of its own.
                if let k = input.pins[i].key, !seen.insert(k).inserted { input.pins[i].key = nil }
                if let k = input.pins[i].key, let a = matchKey(input.pins[i].url) {
                    byAddress[a, default: []].append((id, k))
                }
            }
            inputs[id] = input
        }
        for id in order {
            var input = inputs[id]!
            var used = Set(input.pins.compactMap(\.key))
            for i in input.pins.indices where input.pins[i].key == nil && !live[id]!.contains(input.pins[i].id) {
                let pin = input.pins[i]
                // A copy made here, on this device or another.
                var key = copies[pin.id].flatMap { used.contains($0) ? nil : $0 }
                // The same page pinned in another Space.
                if key == nil, let a = matchKey(pin.url) {
                    key = byAddress[a]?.first { $0.space != id && !used.contains($0.key) }?.key
                }
                let k = key ?? pin.id
                input.pins[i].key = k
                used.insert(k)
                if let a = matchKey(pin.url) { byAddress[a, default: []].append((id, k)) }
            }
            inputs[id] = input
        }
    }

    // MARK: Trees

    private static func liveTabIDs(in tree: [PinnedNode]) -> Set<UUID> {
        var out = Set<UUID>()
        for entry in PinnedOutline.folders(tree) where entry.folder.live != nil {
            out.formUnion(PinnedOutline.tabIDs(entry.folder.children))
        }
        return out
    }

    /// Every Live Folder that isn't inside another one, in sidebar order, with the folder it's in
    /// (nil for the top level) and its index there.
    private static func liveFolders(in tree: [PinnedNode], parent: UUID? = nil) -> [(place: PinnedPlace, node: PinnedNode)] {
        var out: [(place: PinnedPlace, node: PinnedNode)] = []
        for (i, node) in tree.enumerated() {
            guard case .folder(let f) = node else { continue }
            if f.live != nil {
                out.append((PinnedPlace(parent: parent, index: i), node))
            } else {
                out += liveFolders(in: f.children, parent: f.id)
            }
        }
        return out
    }

    /// `tree` with tab ids swapped for keys and Live Folders left out.
    private static func byKey(_ tree: [PinnedNode], keyOf: [UUID: UUID], folderKey: (UUID) -> UUID) -> [PinnedNode] {
        tree.compactMap { node in
            switch node {
            case .tab(let id): return keyOf[id].map(PinnedNode.tab)
            case .folder(let f):
                guard f.live == nil else { return nil }
                var k = PinnedFolder(id: folderKey(f.id), name: f.name, isOpen: f.isOpen, color: f.color, symbol: f.symbol, strength: f.strength)
                k.children = byKey(f.children, keyOf: keyOf, folderKey: folderKey)
                return .folder(k)
            }
        }
    }

    private static func byID(_ tree: [PinnedNode], pin: (UUID) -> UUID, folder: (UUID) -> UUID) -> [PinnedNode] {
        tree.map { node in
            switch node {
            case .tab(let key): return .tab(pin(key))
            case .folder(let f):
                var out = PinnedFolder(id: folder(f.id), name: f.name, isOpen: f.isOpen, color: f.color, symbol: f.symbol, strength: f.strength)
                out.children = byID(f.children, pin: pin, folder: folder)
                return .folder(out)
            }
        }
    }

    /// Adds to `tree` the pins and folders of `other` that it doesn't have, except `skipping` (pins
    /// that were shared before, or taken away) and `skippingFolders`. Each goes at the end of the
    /// nearest folder `tree` has of the ones it was in, or at the end of the top level.
    static func adding(from other: [PinnedNode], into tree: [PinnedNode], skipping: Set<UUID>,
                       skippingFolders: Set<UUID>) -> [PinnedNode] {
        var tree = tree
        func walk(_ nodes: [PinnedNode], parent: UUID?) {
            for node in nodes {
                switch node {
                case .tab(let key):
                    guard !skipping.contains(key), PinnedOutline.node(key, in: tree) == nil else { continue }
                    tree = PinnedOutline.inserting(node, at: end(of: parent), in: tree)
                case .folder(let f):
                    if PinnedOutline.folder(f.id, in: tree) == nil {
                        guard !skippingFolders.contains(f.id) else { continue }
                        var empty = f
                        empty.children = []
                        tree = PinnedOutline.inserting(.folder(empty), at: end(of: parent), in: tree)
                    }
                    walk(f.children, parent: f.id)
                }
            }
        }
        func end(of parent: UUID?) -> PinnedPlace {
            if let parent, let f = PinnedOutline.folder(parent, in: tree) {
                return PinnedPlace(parent: parent, index: f.children.count)
            }
            return PinnedPlace(parent: nil, index: tree.count)
        }
        walk(other, parent: nil)
        return tree
    }
}
