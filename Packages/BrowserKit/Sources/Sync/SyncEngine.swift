import Foundation
import BrowserCore
import Suggest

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
    /// The change ids of the seed's claim (the Spaces, favourites and settings sent as one all-or-nothing push
    /// to an empty account). Everything else in a seeded state goes as ordinary creates after it.
    public var seedClaim: Set<String> = []
    /// The next connection must fetch the account's whole state and rejoin (set when change detection refused a
    /// suspicious mass delete).
    public var needsRejoin = false
    /// Synced settings this version couldn't read (from a newer app), with the local value at the time. Until the
    /// local value changes, the account's value is kept rather than overwritten with this device's.
    public var unappliedSettings: [String: JSONValue] = [:]
    /// Settled navigations not yet sent: noted when the navigation commits, cleared when its page is sent, and
    /// sent at the next start if the app quit in between.
    public var pendingPages: [UUID: PendingPage] = [:]
    /// The `seq` of each history marker seen at first join, which this device chose not to apply to its own
    /// never-uploaded history. A later full catch-up brings the same marker again and must skip it too.
    public var skippedMarkerSeqs: [String: Int] = [:]

    public struct PendingPage: Equatable, Codable, Sendable {
        public var url: URL
        public var title: String
    }

    public init(accountID: String? = nil) { self.accountID = accountID }

    /// Signing out on purpose: stop syncing and drop what was waiting. Everything on the device stays. The
    /// shadow is kept, so signing back in to the same account rejoins by id rather than merging by name.
    public mutating func signOut() {
        outbox.removeAll()
        seeding = false
        seedClaim = []
        pendingPages = [:]
    }

    /// Signing in to a different account: nothing from the old one applies.
    public mutating func switchAccount(to id: String) {
        self = SyncState(accountID: id)
    }

    enum CodingKeys: String, CodingKey {
        case accountID, epoch, lastSeq, shadow, outbox, held, refused, history, seeding, provisionalSpaces
        case seedClaim, needsRejoin, unappliedSettings, pendingPages, skippedMarkerSeqs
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
        seedClaim = try c.decodeIfPresent(Set<String>.self, forKey: .seedClaim) ?? []
        needsRejoin = try c.decodeIfPresent(Bool.self, forKey: .needsRejoin) ?? false
        unappliedSettings = try c.decodeIfPresent([String: JSONValue].self, forKey: .unappliedSettings) ?? [:]
        pendingPages = try c.decodeIfPresent([UUID: PendingPage].self, forKey: .pendingPages) ?? [:]
        skippedMarkerSeqs = try c.decodeIfPresent([String: Int].self, forKey: .skippedMarkerSeqs) ?? [:]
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
        try c.encode(seedClaim.sorted(), forKey: .seedClaim)
        try c.encode(needsRejoin, forKey: .needsRejoin)
        try c.encode(unappliedSettings, forKey: .unappliedSettings)
        try c.encode(pendingPages, forKey: .pendingPages)
        try c.encode(skippedMarkerSeqs, forKey: .skippedMarkerSeqs)
    }

    private struct RefusedRow: Codable { var kind: RecordKind; var id: String; var body: RecordBody }

    /// What reading the saved state found.
    public enum Loaded: Equatable, Sendable {
        case loaded(SyncState)
        /// No file: this device hasn't synced (or was never signed in here).
        case missing
        /// A file that can't be read. Keep a copy of it (it may help) before starting afresh: the next connection
        /// then first-joins, matching by id before name and honouring the account's deletes.
        case unreadable(Data)
    }

    /// Removes the saved state, for when the account was deleted (or its deletion is pending): nothing of it
    /// should be used again. No file is fine.
    public static func forget(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Reads a saved state, telling a missing file from an unreadable one.
    public static func read(from url: URL) -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable(Data()) }
        guard let state = try? JSONDecoder().decode(SyncState.self, from: data) else { return .unreadable(data) }
        return .loaded(state)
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
    /// False when nothing on screen changes (this device's own ack came back with no repairs). The client then
    /// doesn't hand it to the host at all.
    public var changed = true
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
    /// Whether looks for changes made inside other calls (applying records, joining) guard by count. The client
    /// turns it off after its first look.
    public var guardingCounts = true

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
        /// The snapshot would delete more than `massDeleteCount` records and more than half of everything: it is
        /// more likely wrong (a fallback state, a bad file) than an edit. Nothing was queued; `needsRejoin` is set.
        case tooManyDeletes(Int)
    }

    /// The tripwire: more deletes than this, and more than half of everything synced, are refused.
    public static let massDeleteCount = 20
    /// A tab's `lastActive` is sent only when it moved at least this much (ms), unless asked for.
    public static let activityStep: Double = 60_000

    /// Finds what changed on this device since the base and puts it in the outbox. Nil snapshot means
    /// `state.json` is missing or unreadable. `lastActive` is sent coarsely: only when it moved a minute or more,
    /// or with `includingActivity` (when going to the background).
    @discardableResult
    ///
    /// The guard against a wrong state has two rules. Every Space going at once always trips it. More than
    /// `massDeleteCount` deletes and more than half of everything trips it only with `guardingCounts`, which the
    /// client passes for its first look after loading: a wrong state can only arrive at load, while a running app
    /// clearing its archive or closing many tabs means it.
    public mutating func capture(_ snapshot: BrowserSnapshot?, includingActivity: Bool = false,
                                 guardingCounts: Bool? = nil) -> Capture {
        let guardingCounts = guardingCounts ?? self.guardingCounts
        guard let shadow = state.shadow, let base, let snapshot else { return .rejoinNeeded }
        var current = RecordMapper.records(from: snapshot, base: base, exclusions: effectiveExclusions)
        current.frozen.formUnion(state.held)
        // Held records aren't in the snapshot; refused ones are, but unchanged they aren't sent again.
        for (k, body) in state.refused where current.records[k] != body { state.refused[k] = nil }
        if !includingActivity {
            for (k, body) in current.records where k.kind == .tab {
                guard let now = body["lastActive"]?.numberValue, let was = base[k]?["lastActive"]?.numberValue,
                      abs(now - was) < Self.activityStep else { continue }
                current.records[k]?["lastActive"] = .number(was)
            }
        }
        // A setting a newer app wrote that this version couldn't read keeps the account's value until it is
        // changed here.
        for (name, localValue) in state.unappliedSettings {
            let key = RecordKey(.setting, name)
            if current.records[key]?["value"] == localValue, let kept = base[key] { current.records[key] = kept }
            else { state.unappliedSettings[name] = nil }
        }
        guard case .changes(let changes) = SyncDiff.diff(base: base, current: current, refused: state.refused) else {
            return .rejoinNeeded
        }
        // Deletes as sent (a Space delete counts once, not once per tab it takes with it, so deleting one big
        // Space is still an edit), and separately: would every Space this account has go at once? A fallback or
        // wrong state looks like that, whatever the counts.
        let deletes = changes.filter(\.isDelete).count
        let baseSpaces = base.keys.filter { $0.kind == .space }
        let allSpacesGo = !baseSpaces.isEmpty && baseSpaces.allSatisfy { current.records[$0] == nil && !current.frozen.contains($0) }
        if (guardingCounts && deletes > Self.massDeleteCount && deletes * 2 > base.count) || allSpacesGo {
            state.needsRejoin = true
            return .tooManyDeletes(deletes)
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
        state.pendingPages[tabID] = nil
        guard base?[key]?["page"] != page else { return false }
        state.outbox.add([.set(key, ["page": page])], shadow: shadow)
        return true
    }

    /// A user-started navigation committed in this tab; it is sent when it settles (`sendPage`). Saved, so if the
    /// app quits before then it is sent at the next start.
    public mutating func notePendingPage(tabID: UUID, url: URL, title: String) {
        state.pendingPages[tabID] = SyncState.PendingPage(url: url, title: title)
    }

    /// Sends the pages noted but never sent, for tabs still at that address. Returns how many went.
    @discardableResult
    public mutating func sendPendingPages(_ snapshot: BrowserSnapshot) -> Int {
        let pending = state.pendingPages
        state.pendingPages = [:]
        let tabs = Dictionary((snapshot.spaces.flatMap { $0.pinned + $0.today } + snapshot.archive).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        var sent = 0
        for (id, page) in pending where tabs[id]?.url == page.url {
            if sendPage(tabID: id, url: page.url, title: tabs[id]?.title ?? page.title) { sent += 1 }
        }
        return sent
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
        let desiredBefore = desired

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

        // Nothing to show (this device's own ack, with no repairs and nothing refused): skip the rebuild.
        if rejections.isEmpty, remotePages.isEmpty, desired == desiredBefore {
            var update = SnapshotUpdate(snapshot: snapshot, report: BuildReport())
            update.changed = false
            return update
        }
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
        state.unappliedSettings = report.unappliedSettings
        return (built, report)
    }

    /// Takes changes out of the outbox that the server can never accept as sent (a push refused as too large):
    /// their records stay on this device as they are and aren't sent again until they change.
    public mutating func refuse(changeIds: Set<String>, snapshot: BrowserSnapshot) {
        let current = RecordMapper.records(from: snapshot, base: base ?? [:], exclusions: exclusions).records
        for entry in state.outbox.remove(changeIds: changeIds) {
            if let key = entry.key, let body = current[key] { state.refused[key] = body }
        }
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
    ///
    /// The seed itself (the all-or-nothing claim on the empty account) holds only the Spaces, favourites and
    /// settings, which keeps it far inside the server's limit of 10,000 changes and 4 MiB however many tabs there
    /// are. Everything else follows as ordinary creates in ordinary pushes once the claim is acknowledged.
    public mutating func seed(_ snapshot: BrowserSnapshot) {
        state.shadow = Shadow()
        state.outbox.removeAll()
        state.held = []
        let current = RecordMapper.records(from: snapshot, exclusions: exclusions)
        guard case .changes(let changes) = SyncDiff.diff(base: [:], current: current) else { return }
        let claimKinds: Set<RecordKind> = [.space, .favourite, .setting]
        state.outbox.add(changes.filter { claimKinds.contains($0.key.kind) }, shadow: state.shadow!)
        state.seedClaim = Set(state.outbox.entries.map(\.changeId))
        state.outbox.add(changes.filter { !claimKinds.contains($0.key.kind) }, shadow: state.shadow!)
        state.seeding = true
    }

    /// The seed was sent but its ack never came (the connection ended). `account` is the account's whole state
    /// from a fresh catch-up. Returns nil when the account is still empty (send the seed again). If the account
    /// holds this device's own claim, the seed landed: finish as ordinary changes. If it holds someone else's,
    /// forget the seed and run first join against it.
    public mutating func resumeSeed(account: [SyncRecord], snapshot: BrowserSnapshot) -> SnapshotUpdate? {
        let stateKinds = Set(RecordKind.stateKinds)
        guard account.contains(where: { stateKinds.contains($0.kind) }) else { return nil }
        let claimKeys = Set(state.outbox.entries.filter { state.seedClaim.contains($0.changeId) }.compactMap(\.key)
            .filter { $0.kind != .setting })   // settings ids are names, the same on every device
        let present = Set(account.filter { !$0.deleted }.map(\.key))
        guard !claimKeys.isDisjoint(with: present) else {
            state.shadow = nil
            state.outbox.removeAll()
            state.seeding = false
            state.seedClaim = []
            return firstJoin(account: account, snapshot: snapshot)
        }
        // Our claim landed. Edits made since go as ordinary changes; the claim itself is done.
        capture(snapshot)
        state.outbox.remove(changeIds: state.seedClaim)
        state.seedClaim = []
        state.seeding = false
        state.shadow = Shadow(records: account.filter { $0.kind != .history && $0.kind != .marker })
        let (built, report) = rebuild(onto: snapshot)
        return SnapshotUpdate(snapshot: built, report: report)
    }

    /// True first join, with no shadow: keep everything on both sides and match Spaces by name. `account` is the
    /// account's whole state (every catch-up page from 0).
    ///
    /// With no shadow this device can't tell what it synced before (`sync.json` was lost, say), so it uses what it
    /// can: records with the same id as the account's are the same records (the account's version wins, even if
    /// renamed), and anything the account holds as deleted is dropped here rather than uploaded again.
    public mutating func firstJoin(account: [SyncRecord], snapshot local: BrowserSnapshot) -> SnapshotUpdate {
        let shadow = Shadow(records: account.filter { $0.kind != .history && $0.kind != .marker })
        let deleted = Set(account.filter(\.deleted).map(\.key))
        let snapshot = FirstJoin.dropping(deleted, from: local)
        for marker in account where marker.kind == .marker { state.skippedMarkerSeqs[marker.id] = marker.seq }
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
        let localTabs = Set((local.spaces.flatMap { $0.pinned + $0.today } + local.archive).map(\.id))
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

    /// Whether a history marker should be applied to local history: not one this device chose to skip at first
    /// join (the same marker comes again with every full catch-up).
    public func shouldApplyMarker(_ marker: SyncRecord) -> Bool {
        guard let skipped = state.skippedMarkerSeqs[marker.id] else { return true }
        return marker.seq > skipped
    }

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

extension SnapshotUpdate {
    /// Applies this update onto the app's live state, in place (`SnapshotMerge.apply`): the one call a host's
    /// `syncApply` makes before saving. Pages that came from another device are applied (and their tabs'
    /// `interactionState` cleared); nothing else per device is touched.
    @MainActor @discardableResult
    public func apply(to spaces: inout [Space], archive: inout [BrowserTab], favorites: inout [Favorite],
                      saved: inout [SavedSite], settings: inout BrowserSettings) -> SnapshotMerge.Result {
        apply(to: &spaces, archive: &archive, favorites: &favorites, saved: &saved, settings: &settings, livePages: [])
    }

    /// The same, for an app that knows which tabs have a live page (`livePages`): their remote addresses wait in
    /// `SnapshotMerge.Result.deferredPages` until the app loads them, so the address bar never shows an address
    /// above another page.
    @MainActor @discardableResult
    public func apply(to spaces: inout [Space], archive: inout [BrowserTab], favorites: inout [Favorite],
                      saved: inout [SavedSite], settings: inout BrowserSettings,
                      livePages: Set<UUID>) -> SnapshotMerge.Result {
        SnapshotMerge.apply(snapshot, to: &spaces, archive: &archive, favorites: &favorites, saved: &saved,
                            settings: &settings, remotePages: Set(report.remotePages.keys), livePages: livePages)
    }
}
