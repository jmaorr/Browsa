import Foundation

/// A board several people change at once. Each thing on it carries when it was last changed and by whom; the latest
/// change to a thing wins, whatever order the changes arrive in, so every copy ends up the same. Different things
/// never get in each other's way. Kept with the board, so what was done apart is merged the next time.
public struct LiveBoard<Item: Codable & Equatable & Identifiable & Sendable>: Codable, Sendable where Item.ID == UUID {
    /// A count that only goes up, not a clock: two Macs rarely agree on the time.
    public struct Stamp: Codable, Comparable, Sendable {
        public var count: Int, peer: UUID
        public static func < (a: Stamp, b: Stamp) -> Bool { a.count != b.count ? a.count < b.count : a.peer.uuidString < b.peer.uuidString }
    }

    public enum Change: Codable, Sendable {
        case put(Item, Stamp), remove(UUID, Stamp), order([UUID], Stamp), title(String, Stamp)
    }

    private struct Entry: Codable, Sendable { var item: Item?; var stamp: Stamp }

    public let me: UUID
    private var count = 0
    private var entries: [UUID: Entry] = [:]
    private var order: [UUID] = []
    private var orderStamp: Stamp?
    public private(set) var title = ""
    private var titleStamp: Stamp?

    public init(me: UUID) { self.me = me }

    /// Back to front. What nobody has put in order yet comes last, the same way round for everyone.
    public var items: [Item] {
        let known = Set(order)
        let rest = entries.filter { !known.contains($0.key) && $0.value.item != nil }.sorted { ($0.value.stamp, $0.key.uuidString) < ($1.value.stamp, $1.key.uuidString) }
        return order.compactMap { entries[$0]?.item } + rest.compactMap(\.value.item)
    }

    /// Whether the last change to it was made here.
    public func isMine(_ id: UUID) -> Bool { entries[id].map { $0.stamp.peer == me } ?? true }

    private mutating func next() -> Stamp { count += 1; return Stamp(count: count, peer: me) }

    /// What you did since the last time, to send to the others.
    public mutating func changes(title new: String, items: [Item]) -> [Change] {
        var out: [Change] = []
        let ids = Set(items.map(\.id)), before = self.items.map(\.id)
        for item in items where entries[item.id]?.item != item {
            let s = next()
            entries[item.id] = Entry(item: item, stamp: s)
            out.append(.put(item, s))
        }
        for (id, e) in entries where e.item != nil && !ids.contains(id) {
            let s = next()
            entries[id] = Entry(item: nil, stamp: s)
            out.append(.remove(id, s))
        }
        // Only a change of place is one: adding and removing leave the rest as it was.
        if before.filter(ids.contains) + items.map(\.id).filter({ !before.contains($0) }) != items.map(\.id) || self.items.map(\.id) != items.map(\.id) {
            let s = next()
            order = items.map(\.id); orderStamp = s
            out.append(.order(order, s))
        }
        if new != title {
            let s = next()
            title = new; titleStamp = s
            out.append(.title(new, s))
        }
        return out
    }

    /// True when it changed something here.
    @discardableResult
    public mutating func apply(_ change: Change) -> Bool {
        func isNewer(_ s: Stamp, than old: Stamp?) -> Bool { old.map { s > $0 } ?? true }
        switch change {
        case .put(let item, let s):
            see(s)
            guard isNewer(s, than: entries[item.id]?.stamp) else { return false }
            entries[item.id] = Entry(item: item, stamp: s)
        case .remove(let id, let s):
            see(s)
            guard isNewer(s, than: entries[id]?.stamp) else { return false }
            entries[id] = Entry(item: nil, stamp: s)
        case .order(let ids, let s):
            see(s)
            guard isNewer(s, than: orderStamp) else { return false }
            order = ids; orderStamp = s
        case .title(let t, let s):
            see(s)
            guard isNewer(s, than: titleStamp) else { return false }
            title = t; titleStamp = s
        }
        return true
    }

    /// Capped, so a broken copy can't push everyone's count to the end.
    private mutating func see(_ s: Stamp) { count = max(count, min(s.count, 1 << 48)) }

    /// All of it, removals included, for someone who comes in.
    public var everything: [Change] {
        var out: [Change] = entries.map { id, e in e.item.map { .put($0, e.stamp) } ?? .remove(id, e.stamp) }
        if let orderStamp { out.append(.order(order, orderStamp)) }
        if let titleStamp { out.append(.title(title, titleStamp)) }
        return out
    }
}
