import Foundation

/// One history row as uploaded: visits added since the last upload, not totals (PROTOCOL.md, section 8).
public struct HistoryUpload: Hashable, Codable, Sendable {
    public var id: String
    public var url: String
    public var title: String?
    public var visits: Int
    public var lastVisitedAt: Double

    public init(id: String, url: String, title: String?, visits: Int, lastVisitedAt: Double) {
        self.id = id
        self.url = url
        self.title = title
        self.visits = visits
        self.lastVisitedAt = lastVisitedAt
    }
}

/// A change waiting for the server's `ack`, with the id that makes resending it safe.
public struct OutboxEntry: Hashable, Codable, Sendable {
    public enum Payload: Hashable, Codable, Sendable {
        case record(LocalChange)
        /// A history batch; the change id is the batch id.
        case history([HistoryUpload])
    }

    public var changeId: String
    public var payload: Payload
    /// The `seq` of the record this device had last applied when it made the change (0 if never seen).
    public var baseSeq: Int

    public init(changeId: String = UUID().uuidString, payload: Payload, baseSeq: Int = 0) {
        self.changeId = changeId
        self.payload = payload
        self.baseSeq = baseSeq
    }

    public var key: RecordKey? { if case .record(let c) = payload { c.key } else { nil } }

    /// The change as the protocol sends it.
    public var wire: JSONValue {
        switch payload {
        case .history(let entries):
            return .object([
                "changeId": .string(changeId), "kind": .string("history"), "id": .string(changeId), "op": .string("merge"),
                "entries": .array(entries.map { e in
                    .object(["id": .string(e.id), "url": .string(e.url), "title": e.title.map(JSONValue.string) ?? .null,
                             "visits": .number(Double(e.visits)), "lastVisitedAt": .number(e.lastVisitedAt)])
                }),
            ])
        case .record(let change):
            var o: [String: JSONValue] = [
                "changeId": .string(changeId), "kind": .string(change.key.kind.rawValue), "id": .string(change.key.id),
                "baseSeq": .number(Double(baseSeq)),
            ]
            switch change.op {
            case .delete:
                o["op"] = .string("delete")
            case .set(let fields, let create):
                o["op"] = .string("set")
                o["fields"] = .object(fields)
                if create { o["create"] = .bool(true) }
            }
            return .object(o)
        }
    }
}

/// This device's changes not yet acknowledged, in the order they were made. Saved beside `state.json`. A lost
/// session keeps it; only a sign-out the user chose clears it (client revisions, item 13).
public struct Outbox: Equatable, Codable, Sendable {
    public private(set) var entries: [OutboxEntry] = []

    public init(entries: [OutboxEntry] = []) { self.entries = entries }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }

    public mutating func append(_ entry: OutboxEntry) { entries.append(entry) }

    /// Adds record changes, each with a new change id and its `baseSeq` from the shadow.
    public mutating func add(_ changes: [LocalChange], shadow: Shadow) {
        for change in changes {
            entries.append(OutboxEntry(payload: .record(change), baseSeq: shadow.seq(of: change.key)))
        }
    }

    /// Takes out the entries whose change ids are given (acknowledged, ignored or rejected).
    @discardableResult
    public mutating func remove(changeIds: Set<String>) -> [OutboxEntry] {
        let removed = entries.filter { changeIds.contains($0.changeId) }
        entries.removeAll { changeIds.contains($0.changeId) }
        return removed
    }

    /// Takes out every entry for the given records (rejoin drops changes to records the server no longer has).
    public mutating func remove(keys: Set<RecordKey>) {
        entries.removeAll { $0.key.map(keys.contains) ?? false }
    }

    public mutating func removeAll() { entries.removeAll() }

    /// Record changes still waiting, by record, in order.
    public func changes(for key: RecordKey) -> [LocalChange] {
        entries.compactMap { if case .record(let c) = $0.payload, c.key == key { c } else { nil } }
    }
}
