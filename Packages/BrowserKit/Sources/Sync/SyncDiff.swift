import Foundation

/// One edit this device wants the server to make, before it has a change id (sync/PROTOCOL.md, section 5).
public struct LocalChange: Hashable, Codable, Sendable {
    public enum Op: Hashable, Codable, Sendable {
        /// Write these fields. With `create`, `fields` is the whole record: the server makes it, or brings it
        /// back if it was deleted. The server refuses a plain set for an id it has never seen.
        case set(fields: RecordBody, create: Bool)
        case delete
    }

    public var key: RecordKey
    public var op: Op

    public init(_ key: RecordKey, _ op: Op) {
        self.key = key
        self.op = op
    }

    public static func create(_ key: RecordKey, _ body: RecordBody) -> LocalChange { LocalChange(key, .set(fields: body, create: true)) }
    public static func set(_ key: RecordKey, _ fields: RecordBody) -> LocalChange { LocalChange(key, .set(fields: fields, create: false)) }
    public static func delete(_ key: RecordKey) -> LocalChange { LocalChange(key, .delete) }

    public var isCreate: Bool { if case .set(_, true) = op { true } else { false } }
    public var isDelete: Bool { op == .delete }
}

/// Change detection: what this device changed, by comparing its records with what the server is believed to hold.
public enum SyncDiff {
    public enum Outcome: Equatable, Sendable {
        case changes([LocalChange])
        /// The shadow or the current state is missing or unreadable. Never answered with deletes: the caller
        /// must rejoin (fetch the account's state and merge) instead.
        case rejoinNeeded
    }

    /// Fields never compared: a tab's `page` is sent by explicit calls from the navigation layer, only when a
    /// navigation the user started has settled. It is still part of a create's full body.
    public static let undiffedFields: Set<String> = ["page"]

    /// - base: the shadow with the outbox laid over it (`Shadow.bodies(overlaying:)`). Nil if unreadable.
    /// - current: the records mapped from the snapshot now. Nil if the snapshot is unreadable.
    /// - refused: records the server refused for good; left alone until their content changes.
    public static func diff(base: [RecordKey: RecordBody]?, current: LocalRecords?,
                            refused: [RecordKey: RecordBody] = [:]) -> Outcome {
        guard let base, let current else { return .rejoinNeeded }
        var creates: [LocalChange] = []
        var sets: [LocalChange] = []
        var deletes: [RecordKey] = []

        for (key, body) in current.records {
            if let refusedBody = refused[key], refusedBody == body { continue }
            guard let old = base[key] else {
                creates.append(.create(key, body))
                continue
            }
            var fields: RecordBody = [:]
            for (field, value) in body where !undiffedFields.contains(field) && old[field] != value {
                fields[field] = value
            }
            if !fields.isEmpty { sets.append(.set(key, fields)) }
        }

        // Deletes: what the base has that the snapshot doesn't, unless it's frozen here. When a Space goes, the
        // server deletes its tabs and folders itself, so they aren't sent one by one (and if the Space delete
        // is refused as the last Space, they are still there).
        let deletedSpaces = Set(base.keys.filter { $0.kind == .space && current.records[$0] == nil && !current.frozen.contains($0) }.map(\.id))
        for key in base.keys where current.records[key] == nil && !current.frozen.contains(key) {
            if key.kind == .tab || key.kind == .folder,
               let place = Place(json: base[key]?["place"]), deletedSpaces.contains(place.spaceId) { continue }
            deletes.append(key)
        }

        return .changes(ordered(creates + sets, deletes: deletes, base: base, current: current.records))
    }

    /// Parents before children (Spaces, folders outermost first, favourites, then tabs), so a `place` never names
    /// something the server hasn't seen yet; deletes after, children first and Spaces last.
    static func ordered(_ writes: [LocalChange], deletes: [RecordKey], base: [RecordKey: RecordBody],
                        current: [RecordKey: RecordBody]) -> [LocalChange] {
        func depth(_ key: RecordKey, _ bodies: [RecordKey: RecordBody]) -> Int {
            var d = 0
            var parent = Place(json: bodies[key]?["place"])?.parentId
            var seen = Set<String>()
            while let p = parent, seen.insert(p).inserted {
                d += 1
                parent = Place(json: bodies[RecordKey(.folder, p)]?["place"])?.parentId
            }
            return d
        }
        let rank: [RecordKind: Int] = [.space: 0, .folder: 1, .favourite: 2, .tab: 3, .saved: 4, .setting: 5]
        let w = writes.sorted { a, b in
            let ra = rank[a.key.kind] ?? 9, rb = rank[b.key.kind] ?? 9
            if ra != rb { return ra < rb }
            if a.key.kind == .folder {
                let da = depth(a.key, current), db = depth(b.key, current)
                if da != db { return da < db }
            }
            return a.key.id < b.key.id
        }
        let deleteRank: [RecordKind: Int] = [.tab: 0, .folder: 1, .favourite: 2, .saved: 3, .setting: 4, .space: 5]
        let d = deletes.sorted { a, b in
            let ra = deleteRank[a.kind] ?? 9, rb = deleteRank[b.kind] ?? 9
            if ra != rb { return ra < rb }
            if a.kind == .folder {
                let da = depth(a, base), db = depth(b, base)
                if da != db { return da > db }
            }
            return a.id < b.id
        }
        return w + d.map(LocalChange.delete)
    }
}
