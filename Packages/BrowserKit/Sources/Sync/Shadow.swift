import Foundation

/// The records as the server last acknowledged them: the shadow that change detection compares against
/// (client revisions, item 1). Kept beside `state.json`. It holds only live records; a tombstone removes the
/// record from it.
public struct Shadow: Equatable, Sendable {
    public struct Entry: Equatable, Codable, Sendable {
        public var seq: Int
        public var body: RecordBody
        public var fieldSeqs: [String: Int]?
    }

    public private(set) var entries: [RecordKey: Entry] = [:]
    /// The highest `seq` of anything applied to it, tombstones included, per key; so an older copy arriving later
    /// is skipped even when the record has since been deleted.
    public private(set) var seenSeqs: [RecordKey: Int] = [:]

    public init(records: [SyncRecord] = []) {
        for r in records { apply(r) }
    }

    /// Applies one record from the server. Returns false when it's no newer than what the shadow has.
    @discardableResult
    public mutating func apply(_ record: SyncRecord) -> Bool {
        let key = record.key
        if let seen = seenSeqs[key], seen >= record.seq { return false }
        seenSeqs[key] = record.seq
        if record.deleted || record.body == nil {
            entries[key] = nil
        } else {
            entries[key] = Entry(seq: record.seq, body: record.body!, fieldSeqs: record.fieldSeqs)
        }
        return true
    }

    /// Forgets a record (rejoin drops what the server no longer has).
    public mutating func remove(_ key: RecordKey) {
        entries[key] = nil
    }

    public var bodies: [RecordKey: RecordBody] { entries.mapValues(\.body) }

    /// The `seq` this device last saw for a record, for `baseSeq`. 0 if never.
    public func seq(of key: RecordKey) -> Int { seenSeqs[key] ?? 0 }

    /// What the server will hold once the outbox has gone through: the shadow with each pending change laid over
    /// it, in order. This is the base for change detection, so a change already waiting isn't found twice.
    public func bodies(overlaying outbox: Outbox) -> [RecordKey: RecordBody] {
        var out = bodies
        for entry in outbox.entries {
            guard case .record(let change) = entry.payload else { continue }
            switch change.op {
            case .delete:
                out[change.key] = nil
            case .set(let fields, let create):
                if create {
                    out[change.key] = fields
                } else if var body = out[change.key] {
                    for (k, v) in fields { body[k] = v }
                    out[change.key] = body
                }
            }
        }
        return out
    }
}

extension Shadow: Codable {
    private struct Row: Codable {
        var kind: RecordKind
        var id: String
        var seq: Int
        var body: RecordBody?
        var fieldSeqs: [String: Int]?
    }

    // Saved as a flat list of rows (live records with bodies, and the seqs of deleted ones).
    public init(from decoder: any Decoder) throws {
        let rows = try decoder.singleValueContainer().decode([Row].self)
        for row in rows {
            let key = RecordKey(row.kind, row.id)
            seenSeqs[key] = row.seq
            if let body = row.body { entries[key] = Entry(seq: row.seq, body: body, fieldSeqs: row.fieldSeqs) }
        }
    }

    public func encode(to encoder: any Encoder) throws {
        let rows = seenSeqs.keys.sorted().map { key in
            Row(kind: key.kind, id: key.id, seq: seenSeqs[key]!, body: entries[key]?.body, fieldSeqs: entries[key]?.fieldSeqs)
        }
        var c = encoder.singleValueContainer()
        try c.encode(rows)
    }
}
