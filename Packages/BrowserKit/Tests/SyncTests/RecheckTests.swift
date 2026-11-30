import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

/// Fixes from the re-check (co-review 8).
@MainActor @Suite(.serialized) struct RecheckTests {
    let ex = Fx.agentExcluded
    let server = FakeSyncServer()

    func synced(_ snapshot: BrowserSnapshot) -> SyncEngine {
        let r = RecordMapper.records(from: snapshot, exclusions: ex).records
        var seq = 0
        var state = SyncState(accountID: "u")
        state.shadow = Shadow(records: r.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: r[$0]!) })
        return SyncEngine(state: state, exclusions: ex)
    }

    // MARK: A. The count rule guards only the first look after loading

    @Test func clearingABigArchiveSyncsAsDeletes() {
        var s = Fx.rich()
        s.archive = (3000..<3300).map { Fx.tab($0) }
        var engine = synced(s)
        var cleared = s
        cleared.archive = []
        #expect(engine.capture(cleared, guardingCounts: false) == .added(300))
    }

    @Test func clearingTabsOnASmallAccountSyncs() {
        var s = Fx.snapshot(spaces: [Fx.space(1, "Home", today: (100..<130).map { Fx.tab($0) })])
        s.favorites = []
        var engine = synced(s)
        var closed = s
        closed.spaces[0].today = []
        #expect(engine.capture(closed, guardingCounts: false) == .added(30))
    }

    @Test func aFallbackStateAtTheFirstLookStillTrips() {
        var engine = synced(Fx.rich())
        let fallback = Fx.snapshot(spaces: [Fx.space(500, "Personal"), Fx.space(501, "Work")])
        // The Space rule is always on, counted or not.
        if case .tooManyDeletes = engine.capture(fallback, guardingCounts: false) {} else { Issue.record("should trip") }
        // A wrong state that keeps the Spaces but drops most tabs trips only when counts are guarded.
        var big = Fx.rich()
        big.spaces[1].today += (100..<140).map { Fx.tab($0) }
        var engine2 = synced(big)
        var gutted = big
        gutted.spaces[1].today = []
        if case .tooManyDeletes = engine2.capture(gutted, guardingCounts: true) {} else { Issue.record("should trip") }
    }

    @Test func theClientGuardsCountsOnlyOnItsFirstLookOrWhenTold() async {
        let mac = Device("mac", user: "g1", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("g1").count == mac.host.records.count }
        await mac.edit { $0.archive = (3000..<3060).map { Fx.tab($0) } }
        await eventually([mac], "archive up") { server.liveRecords("g1")[Fx.key(.tab, 3059)] != nil }
        // Clear Archive: 60 deletes, most of the account. The running app meant it.
        mac.host.snapshot!.archive = []
        await mac.client.localChanged(intendedBulkDelete: true)
        await eventually([mac], "archive cleared") { server.liveRecords("g1")[Fx.key(.tab, 3059)] == nil }
        #expect(mac.host.snapshot!.archive.isEmpty)
    }

    // MARK: B1. lastActive never goes backwards

    @Test func aRemoteChangeNeverLowersLastActive() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        let recent = local.spaces[0].today[0].lastActive.addingTimeInterval(3600)   // used an hour later, sent coarsely
        local.spaces[0].today[0].lastActive = recent
        engine.capture(local)
        engine.state.outbox.removeAll()                                            // as if it went and came back older
        var space = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        space["name"] = .string("Changed elsewhere")
        let update = engine.apply([SyncRecord(kind: .space, id: Fx.id(1).uuidString, seq: 900, body: space)], to: local)
        #expect(update.snapshot.spaces[0].today[0].lastActive == recent)

        // And the in-place merge never lowers it either.
        let tab = BrowserTab(id: Fx.id(20), url: URL(string: "https://a.example"), lastActive: recent)
        let live = Space(id: Fx.id(1), name: "Home", today: [tab])
        var spaces = [live], archive: [BrowserTab] = [], f: [Favorite] = [], sv: [SavedSite] = [], st = BrowserSettings()
        var snap = BrowserSnapshot(spaces: [live.record], selectedSpaceID: nil, favorites: [], archive: [], settings: st, saved: [])
        snap.spaces[0].today[0].lastActive = recent.addingTimeInterval(-600)
        SnapshotMerge.apply(snap, to: &spaces, archive: &archive, favorites: &f, saved: &sv, settings: &st)
        #expect(tab.lastActive == recent)
    }

    // MARK: History batches are saved at once

    @Test func aQueuedHistoryBatchIsSavedAtOnce() async {
        let persisted = Recorder<SyncState>()
        let mac = Device("mac", user: "h1", snapshot: Fx.rich(), server: server, exclusions: ex, saveDelay: .seconds(3600),
                         persisted: persisted)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("h1").count == mac.host.records.count }
        await mac.history.recordVisit(url: URL(string: "https://h.example/")!, title: "H", source: .typed)
        await mac.client.uploadHistory()
        await mac.client.settled()
        #expect(persisted.all.contains { $0.history.rows["h.example"] != nil })
    }

    // MARK: Forgetting a deleted account

    @Test func forgettingTheAccountClearsTheSavedState() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "sync-forget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "sync.json")
        var state = SyncState(accountID: "gone")
        state.shadow = Shadow()
        try state.save(to: file)
        try SyncState.forget(at: file)
        #expect(SyncState.read(from: file) == .missing)
        try SyncState.forget(at: file)   // nothing there: fine

        let persisted = Recorder<SyncState>()
        let mac = Device("mac", user: "f1", snapshot: Fx.rich(), server: server, exclusions: ex, persisted: persisted)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("f1").count == mac.host.records.count }
        await mac.client.forgetAccount()
        await mac.client.settled()
        let after = await mac.client.state
        #expect(after.shadow == nil && after.outbox.isEmpty && after.accountID == nil)
        #expect(persisted.all.last == after)
        #expect(await mac.client.status == .stopped(.signedOut))
    }
}
