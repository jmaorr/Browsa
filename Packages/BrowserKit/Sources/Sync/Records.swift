import Foundation

// The shapes the sync server speaks (sync/PROTOCOL.md, section 2). Bodies are kept as plain JSON so a field
// this version of Browsa doesn't know about (written by a newer one) survives being read and written back.

/// Any JSON value. Numbers are doubles, as in JavaScript, which holds every millisecond time and `seq` exactly.
public enum JSONValue: Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public var stringValue: String? { if case .string(let s) = self { s } else { nil } }
    public var numberValue: Double? { if case .number(let n) = self { n } else { nil } }
    public var boolValue: Bool? { if case .bool(let b) = self { b } else { nil } }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { o } else { nil } }
    public var isNull: Bool { self == .null }

    public subscript(key: String) -> JSONValue? { objectValue?[key] }

    /// Any Encodable value as JSON (for settings, whose values are Codable types).
    public static func encoding<T: Encodable>(_ value: T) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Decodes this JSON as a Codable type.
    public func decoded<T: Decodable>(as type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

extension JSONValue: Codable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            // Whole numbers as integers, so times and seqs read naturally on the wire.
            if n.rounded() == n, abs(n) < 9_007_199_254_740_992 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// A record's body: its fields by name.
public typealias RecordBody = [String: JSONValue]

/// The kinds of record (sync/PROTOCOL.md, "Kinds"). Kept as a string so a kind added later still round-trips.
public struct RecordKind: RawRepresentable, Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ raw: String) { rawValue = raw }

    public static let space = RecordKind("space")
    public static let tab = RecordKind("tab")
    public static let folder = RecordKind("folder")
    public static let favourite = RecordKind("favourite")
    public static let saved = RecordKind("saved")
    public static let setting = RecordKind("setting")
    public static let history = RecordKind("history")
    public static let marker = RecordKind("marker")

    /// The kinds that make up a browser snapshot (everything but history and markers).
    public static let stateKinds: [RecordKind] = [.space, .folder, .favourite, .tab, .saved, .setting]

    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: any Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(rawValue) }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    public var description: String { rawValue }
}

/// Which record: its kind and id. Ids are unique per kind.
public struct RecordKey: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public var kind: RecordKind
    public var id: String
    public init(_ kind: RecordKind, _ id: String) {
        self.kind = kind
        self.id = id
    }
    public static func < (a: Self, b: Self) -> Bool { (a.kind.rawValue, a.id) < (b.kind.rawValue, b.id) }
    public var description: String { "\(kind)/\(id)" }
}

/// A record as the server sends it.
public struct SyncRecord: Codable, Hashable, Sendable {
    public var kind: RecordKind
    public var id: String
    public var seq: Int
    public var deleted: Bool
    /// Nil for a tombstone.
    public var body: RecordBody?
    /// For each body field, the `seq` of the change that last wrote it. Absent for history and markers.
    public var fieldSeqs: [String: Int]?

    public init(kind: RecordKind, id: String, seq: Int, deleted: Bool = false, body: RecordBody?,
                fieldSeqs: [String: Int]? = nil) {
        self.kind = kind
        self.id = id
        self.seq = seq
        self.deleted = deleted
        self.body = body
        self.fieldSeqs = fieldSeqs
    }

    public var key: RecordKey { RecordKey(kind, id) }
}

/// Where a tab or folder sits: one value, written and merged whole (PROTOCOL.md, "place").
public struct Place: Hashable, Codable, Sendable {
    public enum Section: String, Codable, Sendable { case pinned, today, archive }
    public var spaceId: String
    public var section: Section
    public var parentId: String?
    public var position: String

    public init(spaceId: String, section: Section, parentId: String? = nil, position: String) {
        self.spaceId = spaceId
        self.section = section
        self.parentId = parentId
        self.position = position
    }

    public var json: JSONValue {
        .object(["spaceId": .string(spaceId), "section": .string(section.rawValue),
                 "parentId": parentId.map(JSONValue.string) ?? .null, "position": .string(position)])
    }

    public init?(json: JSONValue?) {
        guard let o = json?.objectValue, let space = o["spaceId"]?.stringValue,
              let section = o["section"]?.stringValue.flatMap(Section.init(rawValue:)),
              let position = o["position"]?.stringValue else { return nil }
        self.init(spaceId: space, section: section, parentId: o["parentId"]?.stringValue, position: position)
    }
}

/// Reserved ids and field names shared by the mapper and the builder.
public enum SyncIDs {
    /// The archive is one list on every device, not one per Space, so archived tabs name this Space id in
    /// their `place`. No real Space has it (real ids are UUIDs), and the server accepts a Space it hasn't seen.
    public static let archiveSpace = "archive"
    /// The `marker` id for clearing all history.
    public static let clearHistory = "clear-history"
    /// The `marker` id prefix for removing one history entry.
    public static let removeHistoryPrefix = "remove-history:"
}

/// Milliseconds since 1970, as the protocol counts time. Rounded, so a date read back from it maps to the same number.
public enum SyncTime {
    public static func ms(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1000).rounded() }
    public static func date(_ ms: Double) -> Date { Date(timeIntervalSince1970: ms / 1000) }
}
