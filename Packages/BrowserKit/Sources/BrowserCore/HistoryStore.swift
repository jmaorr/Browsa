import Foundation
import Suggest

/// Visit history with incremental frecency. Persists to a JSON file in Application Support.
///
/// v0 keeps everything in memory, which is fine up to tens of thousands of URLs. When that stops
/// being true, swap the storage for GRDB + FTS5 behind the same `HistoryIndex` API (see the plan).
public actor HistoryStore: HistoryIndex {
    struct Record: Codable {
        var url: URL { didSet { searchText = nil } }
        var title: String { didSet { searchText = nil } }
        var frecency: Double
        var lastUpdate: Date
        var visitCount: Int
        var isBookmark: Bool
        /// Made the first time the page is searched, and again after it changes. Never saved.
        var searchText: SearchText?

        private enum CodingKeys: String, CodingKey { case url, title, frecency, lastUpdate, visitCount, isBookmark }
    }

    /// Read from the file the first time it's needed, on this actor: reading it while the app starts would hold
    /// up the first window.
    private var stored: [String: Record]?
    private var records: [String: Record] {
        get { loadIfNeeded(); return stored! }
        _modify { loadIfNeeded(); yield &stored! }
    }
    /// Something changed since the file was written.
    private var isDirty = false
    private let fileURL: URL?
    private let frecency = Frecency()
    private var saveTask: Task<Void, Never>?

    /// - Parameter fileURL: nil keeps history in memory only (private mode, previews).
    public init(fileURL: URL?) {
        self.fileURL = fileURL
    }

    private func loadIfNeeded() {
        guard stored == nil else { return }
        stored = fileURL.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    public static func defaultFileURL() -> URL {
        let dir = AppFolders.support.appending(path: "Browser", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "history.json")
    }

    // MARK: Writing

    public func recordVisit(url: URL, title: String, source: Frecency.VisitSource, at now: Date = .now) {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https" else { return }
        let key = URLNormalizer.key(for: url)
        var r = records[key] ?? Record(url: url, title: title, frecency: 0, lastUpdate: now,
                                       visitCount: 0, isBookmark: false)
        r.frecency = frecency.adding(source, to: r.frecency, lastUpdate: r.lastUpdate, now: now)
        r.lastUpdate = now
        r.visitCount += 1
        r.url = url
        if !title.isEmpty { r.title = title }
        records[key] = r
        scheduleSave()
    }

    public func updateTitle(url: URL, title: String) {
        let key = URLNormalizer.key(for: url)
        guard !title.isEmpty, records[key] != nil else { return }
        records[key]?.title = title
        scheduleSave()
    }

    public func setBookmarked(_ url: URL, _ value: Bool) {
        let key = URLNormalizer.key(for: url)
        if records[key] == nil {
            records[key] = Record(url: url, title: "", frecency: 0, lastUpdate: .now, visitCount: 0, isBookmark: value)
        } else {
            records[key]?.isBookmark = value
        }
        scheduleSave()
    }

    /// A page from another browser's history or bookmarks, for `importVisits`.
    public struct ImportedVisit: Sendable {
        public var url: URL
        public var title: String
        public var visitCount: Int
        public var lastVisit: Date
        public var isBookmark: Bool
        public init(url: URL, title: String, visitCount: Int, lastVisit: Date, isBookmark: Bool) {
            self.url = url
            self.title = title
            self.visitCount = visitCount
            self.lastVisit = lastVisit
            self.isBookmark = isBookmark
        }
    }

    /// Brings in another browser's history and bookmarks. An imported page starts with a damped
    /// score from its visit count, dated to its last visit, so it suggests well without crowding
    /// out what's visited here. Returns how many pages were new.
    @discardableResult
    public func importVisits(_ items: [ImportedVisit]) -> Int {
        var added = 0
        for item in items {
            guard let scheme = item.url.scheme, scheme == "http" || scheme == "https" else { continue }
            let key = URLNormalizer.key(for: item.url)
            let score = (item.isBookmark ? 1.6 : 0) + min(Double(item.visitCount), 30) * 0.6
            if var r = records[key] {
                r.frecency += frecency.decayed(score, from: item.lastVisit, to: r.lastUpdate)
                r.visitCount += item.visitCount
                r.isBookmark = r.isBookmark || item.isBookmark
                if r.title.isEmpty { r.title = item.title }
                records[key] = r
            } else {
                records[key] = Record(url: item.url, title: item.title, frecency: score, lastUpdate: item.lastVisit,
                                      visitCount: item.visitCount, isBookmark: item.isBookmark)
                added += 1
            }
        }
        scheduleSave()
        return added
    }

    public func clearAll() {
        records.removeAll()
        scheduleSave()
    }

    // MARK: Sync
    //
    // Browsa Sync (the `Sync` target) uploads what changed since its last upload and merges in what other devices
    // added. It needs to read the rows as they are and to write totals back. Frecency and the bookmark flag stay
    // local: each device works them out.

    /// One history row as sync sees it, keyed by `URLNormalizer.key`.
    public struct SyncRow: Equatable, Sendable {
        public var key: String
        public var url: URL
        public var title: String
        public var visitCount: Int
        public var lastVisit: Date
        public init(key: String, url: URL, title: String, visitCount: Int, lastVisit: Date) {
            self.key = key
            self.url = url
            self.title = title
            self.visitCount = visitCount
            self.lastVisit = lastVisit
        }
    }

    /// Every visited row (rows only bookmarked, never visited, are left out).
    public func syncRows() -> [SyncRow] {
        records.compactMap { key, r in
            r.visitCount > 0 ? SyncRow(key: key, url: r.url, title: r.title, visitCount: r.visitCount, lastVisit: r.lastUpdate) : nil
        }
    }

    /// Writes rows merged with other devices' visits. A row new here starts with a damped score from its visit
    /// count, as an imported page does; a known row gains score only for the visits it gained.
    public func applySyncRows(_ rows: [SyncRow]) {
        for row in rows {
            if var r = records[row.key] {
                let gained = max(row.visitCount - r.visitCount, 0)
                if gained > 0 {
                    r.frecency += frecency.decayed(min(Double(gained), 30) * 0.6, from: row.lastVisit, to: max(r.lastUpdate, row.lastVisit))
                }
                if row.lastVisit > r.lastUpdate {
                    r.frecency = frecency.decayed(r.frecency, from: r.lastUpdate, to: row.lastVisit)
                    r.lastUpdate = row.lastVisit
                    r.url = row.url
                    if !row.title.isEmpty { r.title = row.title }
                }
                r.visitCount = row.visitCount
                records[row.key] = r
            } else {
                records[row.key] = Record(url: row.url, title: row.title, frecency: min(Double(row.visitCount), 30) * 0.6,
                                          lastUpdate: row.lastVisit, visitCount: row.visitCount, isBookmark: false)
            }
        }
        scheduleSave()
    }

    /// Forgets rows last visited at or before `before`: every row, or only the one with `key`. Rows that are also
    /// bookmarks keep their bookmark flag with no visits. Returns the keys removed.
    @discardableResult
    public func removeSyncRows(before: Date, key: String? = nil) -> [String] {
        let victims = records.filter { k, r in (key == nil || k == key) && r.lastUpdate <= before && r.visitCount > 0 }.map(\.key)
        for k in victims {
            if records[k]?.isBookmark == true {
                records[k]?.visitCount = 0
                records[k]?.frecency = 0
            } else {
                records[k] = nil
            }
        }
        if !victims.isEmpty { scheduleSave() }
        return victims
    }

    // MARK: HistoryIndex

    public func candidates(matching query: String, limit: Int) async -> [HistoryEntry] {
        guard let q = SearchText.Query(query) else { return [] }
        let now = Date.now
        for key in records.keys where records[key]?.searchText == nil {
            if let r = records[key] { records[key]?.searchText = SearchText(url: r.url, title: r.title) }
        }
        // Only the rows that are kept become entries.
        return records.values
            .compactMap { r in
                r.searchText?.matches(q, url: r.url, title: r.title) == true
                    ? (record: r, score: frecency.decayed(r.frecency, from: r.lastUpdate, to: now)) : nil
            }
            .sorted { $0.score > $1.score }
            .prefix(limit)
            .map { HistoryEntry(url: $0.record.url, title: $0.record.title, frecency: $0.score, isBookmark: $0.record.isBookmark) }
    }

    public func topSites(limit: Int) async -> [HistoryEntry] {
        let now = Date.now
        // Top sites are per host: collapse github.com/a and github.com/b into github.com.
        var byHost: [String: HistoryEntry] = [:]
        for r in records.values {
            guard let host = r.url.host() else { continue }
            let score = frecency.decayed(r.frecency, from: r.lastUpdate, to: now)
            let hostKey = URLNormalizer.displayHost(r.url)
            let existing = byHost[hostKey]?.frecency ?? 0
            var root = URLComponents()
            root.scheme = r.url.scheme
            root.host = host
            byHost[hostKey] = HistoryEntry(url: root.url ?? r.url,
                                           title: existing > 0 ? (byHost[hostKey]?.title ?? "") : r.title,
                                           frecency: existing + score)
        }
        return byHost.values.sorted { $0.frecency > $1.frecency }.prefix(limit).map { $0 }
    }

    // MARK: Persistence

    private func scheduleSave() {
        guard fileURL != nil else { return }
        isDirty = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    /// Writes the file if anything changed since the last time. The app calls this with every save of its own.
    public func saveNow() {
        guard isDirty, let fileURL, let data = try? JSONEncoder().encode(records) else { return }
        if (try? data.write(to: fileURL, options: .atomic)) != nil { isDirty = false }
    }
}
