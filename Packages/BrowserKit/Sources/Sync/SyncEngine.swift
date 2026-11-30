import Foundation
import BrowserCore

/// Everything sync keeps on disk beside `state.json` (one JSON file, written by the app where it likes).
public struct SyncState: Equatable, Codable, Sendable {
    /// The account (Clerk user id) this state belongs to. Signing in to another account starts afresh.
    public var accountID: String?
    /// The server storage's epoch from the last `welcome`.
    public var epoch: String?
    /// The last `seq` applied.
    public var lastSeq: Int = 0
    /// What the server last acknowledged. Nil until this device has joined the account (or when it was lost),
    /// which makes the next connection a first join.
    public var shadow: Shadow?
    public var outbox = Outbox()
    /// Records the server can't place on this device yet; never treated as deleted here.
    public var held: Set<RecordKey> = []
    /// Records the server refused for good (with the body it refused), kept here and not sent again until
    /// they change.
    public var refused: [RecordKey: RecordBody] = [:]
    public var history = HistoryBaseline()
    /// The outbox holds a seed (the whole state for an empty account), sent as one all-or-nothing push.
    public var seeding = false
    /// Spaces made only because a rebuild left none (`SpaceRules.ensureRegularSpace`), not yet uploaded. They are
    /// uploaded only once the connection is live and they are still needed, so two devices catching up through
    /// the same gap don't each add a "Personal" Space to the account.
    public var provisionalSpaces: Set<UUID> = []

    public init(accountID: String? = nil) { self.accountID = accountID }

    /// Signing out on purpose: stop syncing and drop what was waiting. Everything on the device stays. The
    /// shadow is kept, so signing back in to the same account rejoins by id rather than merging by name.
    public mutating func signOut() {
        outbox.removeAll()
        seeding = false
    }

    /// Signing in to a different account: nothing from the old one applies.
    public mutating func switchAccount(to id: String) {
        self = SyncState(accountID: id)
    }

    enum CodingKeys: String, CodingKey {
        case accountID, epoch, lastSeq, shadow, outbox, held, refused, history, seeding, provisionalSpaces
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try c.decodeIfPresent(String.self, forKey: .accountID)
        epoch = try c.decodeIfPresent(String.self, forKey: .epoch)
        lastSeq = try c.decodeIfPresent(Int.self, forKey: .lastSeq) ?? 0
        shadow = try c.decodeIfPresent(Shadow.self, forKey: .shadow)
        outbox = try c.decodeIfPresent(Outbox.self, forKey: .outbox) ?? Outbox()
        held = try c.decodeIfPresent(Set<RecordKey>.self, forKey: .held) ?? []
        let refusedRows = try c.decodeIfPresent([RefusedRow].self, forKey: .refused) ?? []
        refused = Dictionary(refusedRows.map { (RecordKey($0.kind, $0.id), $0.body) }, uniquingKeysWith: { a, _ in a })
        history = try c.decodeIfPresent(HistoryBaseline.self, forKey: .history) ?? HistoryBaseline()
        seeding = try c.decodeIfPresent(Bool.self, forKey: .seeding) ?? false
        provisionalSpaces = try c.decodeIfPresent(Set<UUID>.self, forKey: .provisionalSpaces) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(accountID, forKey: .accountID)
        try c.encodeIfPresent(epoch, forKey: .epoch)
        try c.encode(lastSeq, forKey: .lastSeq)
        try c.encodeIfPresent(shadow, forKey: .shadow)
        try c.encode(outbox, forKey: .outbox)
        try c.encode(held.sorted(), forKey: .held)
        try c.encode(refused.keys.sorted().map { RefusedRow(kind: $0.kind, id: $0.id, body: refused[$0]!) }, forKey: .refused)
        try c.encode(history, forKey: .history)
        try c.encode(seeding, forKey: .seeding)
        try c.encode(provisionalSpaces.sorted { $0.uuidString < $1.uuidString }, forKey: .provisionalSpaces)
    }

    private struct RefusedRow: Codable { var kind: RecordKind; var id: String; var body: RecordBody }

    /// Reads a saved state. Nil when the file is missing or can't be read: then the next connection rejoins or
    /// first-joins; it never treats the device's tabs as deleted.
    public static func load(from url: URL) -> SyncState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SyncState.self, from: data)
    }

    public func save(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// What applying something from the server did, for the app.
public struct SnapshotUpdate: Sendable {
    /// The snapshot to show and save.
    public var snapshot: BrowserSnapshot
    public var report: BuildReport
    /// More than `SyncEngine.largeDeleteThreshold` records are being deleted: save a dated copy of `state.json`
    /// before saving this (client revisions, item 12).
    public var isLargeDelete = false
    /// First join merged this device into the account: keep a copy of `state.json` and `history.json` as they
    /// were, in `Browser/before-sync/` (design, first join, step 1), before saving this.
    public var isFirstJoin = false
    /// Ids that changed in a first join, for what the app keeps outside the snapshot.
    public var remap = IDRemap()
    /// Changes the server refused: `reason` (`last_space`, `loop`, `too_large`, `invalid`...) and a message to show.
    public var rejections: [Rejection] = []

    public struct Rejection: Equatable, Sendable {
        public var key: RecordKey?
        public var reason: String
        public var message: String?
    }
}

/// The client's rules on plain values: change detection, applying records, acks, joins, history. Main actor
/// because rebuilding a snapshot uses the shared `SpaceRules`. `SyncClient` drives it; tests use it directly.
@MainActor
public struct SyncEngine {
    public var state: SyncState
    public var exclusions: SyncExclusions
    /// Whether the connection has finished catching up. Until it has, provisional Spaces stay on this device.
    public var isLive = true

    public static let largeDeleteThreshold = 20

    /// Reasons after which the server's copy wins and the local edit is undone. For every other rejection
    /// (`too_large`, `invalid`, `quota`) the local version stays on this device, unsent until it changes again.
    static let undoneReasons: Set<String> = ["last_space", "loop"]
    /// Reasons after which the change is simply dropped: `unknown_record` (a plain set for something the server
    /// doesn't have; if this device still has it, the next look for changes sends it as a create).
    static let droppedReasons: Set<String> = ["unknown_record"]

    public init(state: SyncState, exclusions: SyncExclusions = SyncExclusions()) {
        self.state = state
        self.exclusions = exclusions
    }

    /// The shadow with the outbox laid over it: what the server will hold once the outbox is through.
    public var base: [RecordKey: RecordBody]? { state.shadow?.bodies(overlaying: state.outbox) }

    /// What the snapshot should be built from: the base, with this device's version of anything the server
    /// refused (which stays here).
    var desired: [RecordKey: RecordBody] {
        var d = base ?? [:]
        for (k, v) in state.refused { d[k] = v }
        return d
    }

    /// The exclusions, plus provisional Spaces while not live.
    var effectiveExclusions: SyncExclusions {
        var e = exclusions
        if !isLive { e.spaceIDs.formUnion(state.provisionalSpaces) }
        return e
    }

    // MARK: Local changes

    public enum Capture: Equatable, Sendable {
        case added(Int)
        /// No shadow (never joined, or lost) or no snapshot: rejoin, never deletes.
        case rejoinNeeded
    }

    /// Finds what changed on this device since the base and puts it in the outbox. Nil snapshot means
    /// `state.json` is missing or unreadable.
    @discardableResult
    public mutating func capture(_ snapshot: BrowserSnapshot?) -> Capture {
        guard let shadow = state.shadow, let base, let snapshot else { return .rejoinNeeded }
        var current = RecordMapper.records(from: snapshot, base: base, exclusions: effectiveExclusions)
        current.frozen.formUnion(state.held)
        // Held records aren't in the snapshot; refused ones are, but unchanged they aren't sent again.
        for (k, body) in state.refused where current.records[k] != body { state.refused[k] = nil }
        guard case .changes(let changes) = SyncDiff.diff(base: base, current: current, refused: state.refused) else {
            return .rejoinNeeded
        }
        state.outbox.add(changes, shadow: shadow)
        if isLive { state.provisionalSpaces = [] }   // uploaded now, if still there
        return .added(changes.count)
    }

    /// A tab's page, sent when a navigation the user started has settled (design, "Tabs that navigate"). Nil when
    /// the tab isn't one the server has or will have (a device-only tab, say): it is created with its page when
    /// it becomes syncable.
    @discardableResult
    public mutating func sendPage(tabID: UUID, url: URL, title: String) -> Bool {
        let key = RecordKey(.tab, tabID.uuidString)
        guard let shadow = state.shadow, base?[key] != nil, !exclusions.excludes(tabID: tabID, url: url) else { return false }
        let page: JSONValue = .object(["url": .string(url.absoluteString), "title": .string(title)])
        guard base?[key]?["page"] != page else { return false }
        state.outbox.add([.set(key, ["page": page])], shadow: shadow)
        return true
    }

    // MARK: Records from the server

    /// Applies records from the server (a catch-up page, live `changes`, or an `ack`), after first capturing any
    /// local edits so they aren't lost. `own` marks an ack's records: this device's own page changes coming back
    /// are not "remote pages".
    public mutating func apply(_ records: [SyncRecord], to snapshot: BrowserSnapshot, own: Bool = false,
                               removing changeIds: Set<String> = [], rejections: [SnapshotUpdate.Rejection] = [],
                               refusing: Set<String> = []) -> SnapshotUpdate {
        capture(snapshot)
        let current = RecordMapper.records(from: snapshot, base: base ?? [:], exclusions: exclusions).records

        // Out of the outbox: acknowledged, ignored and rejected changes. A refused change's record stays on this
        // device as it is here, rather than vanishing or being rolled back.
        let removed = state.outbox.remove(changeIds: changeIds)
        var refusedNow = Set<RecordKey>()
        for entry in removed where refusing.contains(entry.changeId) {
            guard let key = entry.key, let body = current[key] else { continue }
            state.refused[key] = body
            refusedNow.insert(key)
        }

        var shadow = state.shadow ?? Shadow()
        var remotePages = Set<UUID>()
        var deletes = 0
        for record in records where record.kind != .history && record.kind != .marker {
            let before = shadow.entries[record.key]
            guard shadow.apply(record) else { continue }
            if record.deleted, before != nil { deletes += 1 }
            if !own, record.kind == .tab, !record.deleted, record.body?["page"] != before?.body["page"],
               let id = UUID(uuidString: record.id),
               !state.outbox.changes(for: record.key).contains(where: { if case .set(let f, _) = $0.op { f["page"] != nil } else { false } }) {
                remotePages.insert(id)
            }
            // Another device's version of a refused record replaces this device's.
            if !refusedNow.contains(record.key) { state.refused[record.key] = nil }
        }
        state.shadow = shadow

        let (built, report) = rebuild(onto: snapshot, remotePages: remotePages)
        var update = SnapshotUpdate(snapshot: built, report: report)
        update.isLargeDelete = deletes > Self.largeDeleteThreshold
        update.rejections = rejections
        return update
    }

    /// Rebuilds the snapshot from what's desired, keeping track of held records and provisional Spaces.
    mutating func rebuild(onto snapshot: BrowserSnapshot, remotePages: Set<UUID> = []) -> (BrowserSnapshot, BuildReport) {
        let (built, report) = SnapshotBuilder.build(from: desired, onto: snapshot, exclusions: exclusions,
                                                    remotePages: remotePages, provisional: state.provisionalSpaces)
        state.held = report.held
        state.provisionalSpaces = report.provisionalSpaces
        return (built, report)
    }

    // MARK: Acks

    /// One result in an `ack`.
    public struct Result: Equatable, Sendable, Decodable {
        public var changeId: String
        public var status: String
        public var seq: Int?
        public var reason: String?
        public var message: String?
        public var overwrote: [String]?
        public var duplicate: Bool?
    }

    /// Applies an `ack` (or one chunk of one): results leave the outbox, records go into the shadow, and a
    /// rejected change is undone by rebuilding from what the server has.
    public mutating func applyAck(results: [Result], records: [SyncRecord], to snapshot: BrowserSnapshot) -> SnapshotUpdate {
        let keysByChange = Dictionary(state.outbox.entries.map { ($0.changeId, $0.key) }, uniquingKeysWith: { a, _ in a })
        let rejected = results.filter { $0.status == "rejected" }
        let rejections = rejected.map { SnapshotUpdate.Rejection(key: keysByChange[$0.changeId] ?? nil, reason: $0.reason ?? "", message: $0.message) }
        // A refused seed: the account wasn't empty after all. Forget the seed and the shadow it started; the
        // server follows with the account's state (a `page` marked `reset`), and first join runs against that.
        if state.seeding, results.contains(where: { $0.reason == "not_empty" }) {
            state.outbox.removeAll()
            state.shadow = nil
            state.seeding = false
            return SnapshotUpdate(snapshot: snapshot, report: BuildReport())
        }
        if state.seeding, !results.isEmpty { state.seeding = false }
        // `unknown_record`: the server doesn't have this record, whatever the shadow says. Forget it there, so if
        // this device still has it the next look for changes sends it as a create.
        for r in results where Self.droppedReasons.contains(r.reason ?? "") {
            if let key = keysByChange[r.changeId] ?? nil { state.shadow?.remove(key) }
        }
        return apply(records, to: snapshot, own: true, removing: Set(results.map(\.changeId)), rejections: rejections,
                     refusing: Set(rejected.filter { r in
                         !Self.undoneReasons.contains(r.reason ?? "") && !Self.droppedReasons.contains(r.reason ?? "")
                     }.map(\.changeId)))
    }

    // MARK: Joining

    /// The account is empty: this device's whole state becomes the seed (sent as one push marked `seed`).
    public mutating func seed(_ snapshot: BrowserSnapshot) {
        state.shadow = Shadow()
        state.outbox.removeAll()
        state.held = []
        let current = RecordMapper.records(from: snapshot, exclusions: exclusions)
        if case .changes(let changes) = SyncDiff.diff(base: [:], current: current) {
            state.outbox.add(changes, shadow: state.shadow!)
        }
        state.seeding = true
    }

    /// True first join, with no shadow: keep everything on both sides and match Spaces by name. `account` is the
    /// account's whole state (every catch-up page from 0).
    public mutating func firstJoin(account: [SyncRecord], snapshot: BrowserSnapshot) -> SnapshotUpdate {
        let shadow = Shadow(records: account.filter { $0.kind != .history && $0.kind != .marker })
        var accountView = snapshot
        accountView.spaces = []
        accountView.favorites = []
        accountView.archive = []
        accountView.saved = nil
        let (accountSnapshot, _) = SnapshotBuilder.build(from: shadow.bodies, onto: accountView, exclusions: exclusions,
                                                         ensuringASpace: false)
        let (merged, remap) = FirstJoin.merge(local: snapshot, account: accountSnapshot, exclusions: exclusions)
        state.shadow = shadow
        state.outbox.removeAll()
        state.seeding = false
        state.refused = [:]
        capture(merged)
        let (built, report) = rebuild(onto: merged)
        var update = SnapshotUpdate(snapshot: built, report: report)
        let localTabs = Set((snapshot.spaces.flatMap { $0.pinned + $0.today } + snapshot.archive).map(\.id))
        for tab in accountSnapshot.spaces.flatMap({ $0.pinned + $0.today }) where !localTabs.contains(tab.id) {
            if let url = tab.url { update.report.remotePages[tab.id] = url }
        }
        update.isFirstJoin = true
        update.remap = remap
        return update
    }

    /// Rejoin with a shadow, after any `resync` (or signing back in to the same account): match by id. Records the
    /// shadow says were synced and the server no longer has are deleted here and their outbox changes dropped;
    /// records never synced are uploaded; edits made here since the shadow are kept and sent.
    public mutating func rejoin(account: [SyncRecord], snapshot: BrowserSnapshot) -> SnapshotUpdate {
        guard let old = state.shadow else { return firstJoin(account: account, snapshot: snapshot) }
        capture(snapshot)
        let fresh = Shadow(records: account.filter { $0.kind != .history && $0.kind != .marker })
        let gone = Set(old.entries.keys).subtracting(fresh.entries.keys)
        state.outbox.remove(keys: gone)
        // Changes that are no longer creates for records the server doesn't have would be refused: drop them.
        var created = Set<RecordKey>()
        var keep: [OutboxEntry] = []
        for entry in state.outbox.entries {
            if case .record(let c) = entry.payload {
                if c.isCreate { created.insert(c.key) }
                else if !c.isDelete, fresh.entries[c.key] == nil, !created.contains(c.key) { continue }
                var e = entry
                e.baseSeq = fresh.seq(of: c.key)
                keep.append(e)
            } else {
                keep.append(entry)
            }
        }
        state.outbox = Outbox(entries: keep)
        state.shadow = fresh
        state.seeding = false
        var remotePages = Set<UUID>()
        for (key, entry) in fresh.entries where key.kind == .tab && old.entries[key]?.body["page"] != entry.body["page"] {
            if let id = UUID(uuidString: key.id) { remotePages.insert(id) }
        }
        let (built, report) = rebuild(onto: snapshot, remotePages: remotePages)
        var update = SnapshotUpdate(snapshot: built, report: report)
        update.isLargeDelete = gone.count > Self.largeDeleteThreshold
        return update
    }

    // MARK: History

    /// Puts what changed in history since the last upload into the outbox, as batches.
    @discardableResult
    public mutating func queueHistory(_ rows: [HistoryStore.SyncRow]) -> Int {
        let (batches, baseline) = HistorySync.batches(rows, baseline: state.history)
        for batch in batches { state.outbox.append(OutboxEntry(payload: .history(batch))) }
        state.history = baseline
        return batches.count
    }

    /// "Clear history" on this device (after the app cleared its own store).
    public mutating func clearHistory(at time: Date) {
        state.outbox.append(OutboxEntry(payload: .record(.set(RecordKey(.marker, SyncIDs.clearHistory), ["before": .number(SyncTime.ms(time))]))))
        state.history = HistoryBaseline()
    }

    /// Removing one entry from history on this device.
    public mutating func removeHistory(key: String, at time: Date) {
        state.outbox.append(OutboxEntry(payload: .record(.set(RecordKey(.marker, SyncIDs.removeHistoryPrefix + key),
                                                                ["before": .number(SyncTime.ms(time))]))))
        state.history = HistorySync.baseline(state.history, removing: [key])
    }

    /// Server history rows merged into the local rows, to write back with `HistoryStore.applySyncRows`.
    public mutating func mergeHistory(_ records: [SyncRecord], local: [HistoryStore.SyncRow]) -> [HistoryStore.SyncRow] {
        let (rows, baseline) = HistorySync.merge(server: records, local: Dictionary(local.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }),
                                                 baseline: state.history)
        state.history = baseline
        return rows
    }
}
