import Foundation
import BrowserCore

/// History is sent as additions, not totals, in batches (PROTOCOL.md, section 8; design revisions, item 8). This
/// remembers, per address, what the last upload covered, so the next batch holds only what's new.
public struct HistoryBaseline: Equatable, Codable, Sendable {
    public struct Row: Equatable, Codable, Sendable {
        /// The local visit count the last upload (or the last merge of server totals) accounted for.
        public var visits: Int
        public var lastVisitedAt: Double
        public var title: String
    }
    public var rows: [String: Row] = [:]
    public init() {}
}

public enum HistorySync {
    public static let maxEntries = 1000

    /// Batches of what changed since the baseline: visits added, the latest visit time and title. Each batch gets
    /// its own id when it goes into the outbox. Returns the new baseline (advanced as soon as a batch is in the
    /// outbox, which keeps and resends it until acknowledged).
    public static func batches(_ rows: [HistoryStore.SyncRow], baseline: HistoryBaseline,
                               maxEntries: Int = maxEntries) -> (batches: [[HistoryUpload]], baseline: HistoryBaseline) {
        var next = baseline
        var entries: [HistoryUpload] = []
        for row in rows.sorted(by: { $0.key < $1.key }) {
            let ms = SyncTime.ms(row.lastVisit)
            let before = baseline.rows[row.key]
            let added = max(row.visitCount - (before?.visits ?? 0), 0)
            let changed = before == nil || added > 0 || ms > (before?.lastVisitedAt ?? -.infinity) || row.title != before?.title
            guard changed else { continue }
            entries.append(HistoryUpload(id: row.key, url: row.url.absoluteString, title: row.title.isEmpty ? nil : row.title,
                                         visits: added, lastVisitedAt: ms))
            next.rows[row.key] = .init(visits: row.visitCount, lastVisitedAt: ms, title: row.title)
        }
        let chunks = stride(from: 0, to: entries.count, by: maxEntries).map { Array(entries[$0..<min($0 + maxEntries, entries.count)]) }
        return (chunks, next)
    }

    /// Server rows (totals from every device) merged into local rows. A local row keeps the visits it hasn't
    /// uploaded yet on top of the server's total; the baseline moves to the server's total, so those visits are
    /// still sent next time and nothing is counted twice.
    public static func merge(server records: [SyncRecord], local: [String: HistoryStore.SyncRow],
                             baseline: HistoryBaseline) -> (rows: [HistoryStore.SyncRow], baseline: HistoryBaseline) {
        var next = baseline
        var out: [HistoryStore.SyncRow] = []
        for record in records where record.kind == .history && !record.deleted {
            guard let body = record.body, let url = body["url"]?.stringValue.flatMap(URL.init(string:)),
                  let total = body["visitCount"]?.numberValue.map({ Int($0) }),
                  let last = body["lastVisitedAt"]?.numberValue else { continue }
            let title = body["title"]?.stringValue ?? ""
            let mine = local[record.id]
            let pending = max((mine?.visitCount ?? 0) - (baseline.rows[record.id]?.visits ?? 0), 0)
            let localLast = mine.map { SyncTime.ms($0.lastVisit) } ?? -.infinity
            let later = last >= localLast
            let row = HistoryStore.SyncRow(key: record.id, url: later ? url : mine!.url,
                                           title: later && !title.isEmpty ? title : (mine?.title ?? title),
                                           visitCount: total + pending, lastVisit: SyncTime.date(max(last, localLast)))
            out.append(row)
            // The server lowers times more than 5 minutes ahead of its clock; what this device already sent stays
            // the baseline, so a clamped time coming back doesn't look like something new to upload.
            next.rows[record.id] = .init(visits: total, lastVisitedAt: max(last, baseline.rows[record.id]?.lastVisitedAt ?? last),
                                         title: later ? row.title : title)
        }
        return (out, next)
    }

    /// A clear or remove marker as what to forget locally: every row (`key` nil) or one, at or before `before`.
    public struct Removal: Equatable, Sendable {
        public var key: String?
        public var before: Date
    }

    public static func removal(for marker: SyncRecord) -> Removal? {
        guard marker.kind == .marker, let before = marker.body?["before"]?.numberValue else { return nil }
        if marker.id == SyncIDs.clearHistory { return Removal(key: nil, before: SyncTime.date(before)) }
        if marker.id.hasPrefix(SyncIDs.removeHistoryPrefix) {
            return Removal(key: String(marker.id.dropFirst(SyncIDs.removeHistoryPrefix.count)), before: SyncTime.date(before))
        }
        return nil
    }

    /// The baseline after rows were removed: forgotten rows start again from nothing.
    public static func baseline(_ baseline: HistoryBaseline, removing keys: [String]) -> HistoryBaseline {
        var next = baseline
        for k in keys { next.rows[k] = nil }
        return next
    }
}
