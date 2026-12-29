import Foundation

/// Two copies of a list that were changed apart, made into one again, with what they were when they were last the same.
/// Only what one side took away since then goes; without a last time nothing does. When both changed the same thing, mine stays.
public enum ThreeWay {
    public static func value<T: Equatable>(base: T?, mine: T, theirs: T) -> T { mine == base ? theirs : mine }

    public static func list<Item: Identifiable & Equatable>(base: [Item], mine: [Item], theirs: [Item]) -> [Item] {
        func byID(_ l: [Item]) -> [Item.ID: Item] { Dictionary(l.map { ($0.id, $0) }) { a, _ in a } }
        let b = byID(base), m = byID(mine), t = byID(theirs)
        func kept(_ id: Item.ID) -> Item? {
            switch (m[id], t[id]) {
            case (let x?, let y?): return value(base: b[id], mine: x, theirs: y)
            // Taken away on the other side, unless it was changed here since.
            case (let x?, nil): return b[id] == x ? nil : x
            case (nil, let y?): return b[id] == y ? nil : y
            case (nil, nil): return nil
            }
        }
        // In my order when I changed it, otherwise in theirs; what only the other has goes after what it came after there.
        let same = Set(b.keys).intersection(m.keys).intersection(t.keys)
        let isMine = mine.map(\.id).filter(same.contains) != base.map(\.id).filter(same.contains)
        let first = (isMine ? mine : theirs).map(\.id), second = (isMine ? theirs : mine).map(\.id)
        var order: [Item.ID] = [], seen = Set<Item.ID>()
        for id in first where seen.insert(id).inserted { order.append(id) }
        var last: Item.ID?
        for id in second {
            if seen.insert(id).inserted { order.insert(id, at: last.flatMap { l in order.firstIndex(of: l).map { $0 + 1 } } ?? 0) }
            last = id
        }
        return order.compactMap(kept)
    }
}
