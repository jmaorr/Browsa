import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

/// Tests for the fixes from the sync client review (co-review 6).
@MainActor @Suite struct ReviewFixesTests {
    let ex = Fx.agentExcluded

    func records(_ s: BrowserSnapshot) -> [RecordKey: RecordBody] { RecordMapper.records(from: s, exclusions: ex).records }

    func synced(_ snapshot: BrowserSnapshot) -> SyncEngine {
        let r = records(snapshot)
        var seq = 0
        var state = SyncState(accountID: "u")
        state.shadow = Shadow(records: r.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: r[$0]!) })
        state.lastSeq = seq
        return SyncEngine(state: state, exclusions: ex)
    }

    func accountRecords(_ s: BrowserSnapshot, tombstones: [RecordKey] = []) -> [SyncRecord] {
        let r = RecordMapper.records(from: s).records
        var seq = 0
        return r.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: r[$0]!) }
            + tombstones.map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, deleted: true, body: nil) }
    }

    func changes(_ engine: SyncEngine) -> [LocalChange] {
        engine.state.outbox.entries.compactMap { if case .record(let c) = $0.payload { c } else { nil } }
    }

    // MARK: 2. The tripwire

    @Test func aMassDeleteIsNotQueuedAndAsksForARejoin() {
        var big = Fx.rich()
        big.spaces[1].today += (100..<130).map { Fx.tab($0) }
        var engine = synced(big)
        // A fallback state with one empty Space: almost everything would be deleted.
        let fallback = Fx.snapshot(spaces: [Fx.space(500, "Personal")])
        let result = engine.capture(fallback)
        guard case .tooManyDeletes(let n) = result else { Issue.record("\(result)"); return }
        #expect(n > 0)
        #expect(engine.state.outbox.isEmpty)
        #expect(engine.state.needsRejoin)
    }

    @Test func anOrdinaryDeleteStillGoes() {
        var big = Fx.rich()
        big.spaces[1].today += (100..<130).map { Fx.tab($0) }
        var engine = synced(big)
        var fewer = big
        fewer.spaces[1].today.removeLast(5)
        #expect(engine.capture(fewer) == .added(5))
        // More than 20, but not more than half of everything: still a real edit.
        var many = big
        many.spaces[1].today.removeLast(25)
        var engine2 = synced(big)
        #expect(engine2.capture(many) == .added(25))
    }

    // MARK: 3 and 7. Seeding

    @Test func theSeedClaimsOnlySpacesFavouritesAndSettings() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        engine.seed(Fx.rich())
        let claim = engine.state.outbox.entries.filter { engine.state.seedClaim.contains($0.changeId) }
        #expect(!claim.isEmpty)
        #expect(claim.allSatisfy { [.space, .favourite, .setting].contains($0.key!.kind) })
        let rest = engine.state.outbox.entries.filter { !engine.state.seedClaim.contains($0.changeId) }
        #expect(rest.contains { $0.key?.kind == .tab } && rest.contains { $0.key?.kind == .folder })
        #expect(rest.allSatisfy { if case .record(let c) = $0.payload { c.isCreate } else { false } })
    }

    @Test func anUnfinishedSeedAgainstAnEmptyAccountIsSentAgain() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        engine.seed(Fx.rich())
        let before = engine.state.outbox
        let outcome = engine.resumeSeed(account: [], snapshot: Fx.rich())
        #expect(outcome == nil)
        #expect(engine.state.seeding && engine.state.outbox == before)
    }

    @Test func anUnfinishedSeedThatLandedIsFinishedAsOrdinaryChanges() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        engine.seed(Fx.rich())
        // The claim landed (only its ack was lost); then the user renamed a Space.
        let claimKeys = Set(engine.state.outbox.entries.filter { engine.state.seedClaim.contains($0.changeId) }.compactMap(\.key))
        let all = records(Fx.rich())
        var seq = 0
        let account = claimKeys.sorted().map { k -> SyncRecord in seq += 1; return SyncRecord(kind: k.kind, id: k.id, seq: seq, body: all[k]!) }
        var local = Fx.rich()
        local.spaces[1].name = "Office"
        let update = engine.resumeSeed(account: account, snapshot: local)
        #expect(update != nil)
        #expect(!engine.state.seeding && engine.state.seedClaim.isEmpty)
        #expect(update!.snapshot.spaces.map(\.name) == ["Home", "Office", "Agent"])
        let sent = changes(engine)
        #expect(sent.contains { $0.key == Fx.key(.space, 2) && !$0.isCreate })    // the rename, as an edit
        #expect(sent.contains { $0.key == Fx.key(.tab, 20) && $0.isCreate })       // what the claim didn't hold
        #expect(!sent.contains { $0.key == Fx.key(.space, 1) })                     // already there
    }

    @Test func anUnfinishedSeedBeatenByAnotherDeviceRunsFirstJoin() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        engine.seed(Fx.rich())
        let other = Fx.snapshot(spaces: [Fx.space(200, " home "), Fx.space(201, "Reading")])
        let update = engine.resumeSeed(account: accountRecords(other), snapshot: Fx.rich())
        #expect(update?.isFirstJoin == true)
        let names = update!.snapshot.spaces.map(\.name)
        #expect(names.filter { $0.trimmingCharacters(in: .whitespaces).lowercased() == "home" }.count == 1)
        #expect(!engine.state.seeding)
    }

    // MARK: 4. First join without sync.json

    @Test func firstJoinMatchesBySameIdBeforeName() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        var account = Fx.rich()
        account.spaces[0].name = "House"     // renamed elsewhere; same id
        let update = engine.firstJoin(account: accountRecords(account), snapshot: Fx.rich())
        let ids = update.snapshot.spaces.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(update.snapshot.spaces.first { $0.id == Fx.id(1) }?.name == "House")
        // Folders are matched by id too: no folder twice in the tree.
        let tree = update.snapshot.spaces.first { $0.id == Fx.id(1) }!.pinnedLayout ?? []
        let folderIDs = PinnedOutline.folders(tree).map(\.folder.id)
        #expect(Set(folderIDs).count == folderIDs.count)
        #expect(!changes(engine).contains { $0.key == Fx.key(.space, 1) })   // the old name isn't sent back
    }

    @Test func firstJoinDropsWhatTheAccountDeleted() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        var account = Fx.rich()
        account.spaces.remove(at: 1)                                     // Work deleted elsewhere
        account.spaces[0].today.removeAll { $0.id == Fx.id(23) }         // and tab 23
        account.favorites.removeAll { $0.id == Fx.id(71) }               // and a favourite
        let update = engine.firstJoin(account: accountRecords(account, tombstones: [Fx.key(.space, 2), Fx.key(.tab, 30), Fx.key(.tab, 23), Fx.key(.favourite, 71)]),
                                      snapshot: Fx.rich())
        #expect(!update.snapshot.spaces.contains { $0.id == Fx.id(2) })
        #expect(!update.snapshot.spaces.flatMap { $0.today }.contains { $0.id == Fx.id(23) })
        #expect(!update.snapshot.favorites.contains { $0.id == Fx.id(71) })
        let sent = changes(engine).map(\.key)
        #expect(!sent.contains(Fx.key(.space, 2)) && !sent.contains(Fx.key(.tab, 23)) && !sent.contains(Fx.key(.favourite, 71)))
    }

    @Test func readingTellsAMissingFileFromAnUnreadableOne() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "sync-read-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "sync.json")
        #expect(SyncState.read(from: file) == .missing)
        try Data("not json".utf8).write(to: file)
        #expect(SyncState.read(from: file) == .unreadable(Data("not json".utf8)))
        try SyncState(accountID: "u").save(to: file)
        #expect(SyncState.read(from: file) == .loaded(SyncState(accountID: "u")))
    }

    // MARK: 8. A setting from a newer app

    @Test func aSettingThisVersionCantReadIsNotOverwritten() {
        var engine = synced(Fx.rich())
        let update = engine.apply([SyncRecord(kind: .setting, id: "searchEngine", seq: 500, body: ["value": .string("futureSearchEngine")])], to: Fx.rich())
        #expect(update.snapshot.settings?.searchEngine == .duckDuckGo)     // unchanged here
        #expect(engine.capture(update.snapshot) == .added(0))              // and not sent back
        var changed = update.snapshot
        changed.settings?.searchEngine = .google                           // the user picks one here
        #expect(engine.capture(changed) == .added(1))
    }

    // MARK: 13. Coarse lastActive, and no rebuild for a plain ack

    @Test func lastActiveGoesAtMostOnceAMinuteUnlessAskedFor() {
        var engine = synced(Fx.rich())
        var s = Fx.rich()
        s.spaces[0].today[0].lastActive = s.spaces[0].today[0].lastActive.addingTimeInterval(30)
        #expect(engine.capture(s) == .added(0))
        #expect(engine.capture(s, includingActivity: true) == .added(1))
        var engine2 = synced(Fx.rich())
        s.spaces[0].today[0].lastActive = s.spaces[0].today[0].lastActive.addingTimeInterval(60)
        #expect(engine2.capture(s) == .added(1))
    }

    @Test func aPlainAckChangesNothingOnScreen() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].name = "Mine"
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        var body = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        body["name"] = .string("Mine")
        let update = engine.applyAck(results: [.init(changeId: entry.changeId, status: "applied", seq: 900)],
                                     records: [SyncRecord(kind: .space, id: Fx.id(1).uuidString, seq: 900, body: body)], to: local)
        #expect(!update.changed)
        // A repair in the ack does change things.
        var engine2 = synced(Fx.rich())
        engine2.capture(local)
        let e2 = engine2.state.outbox.entries[0]
        var tab = engine2.state.shadow!.entries[Fx.key(.tab, 21)]!.body
        tab["favouriteId"] = .null
        let repaired = engine2.applyAck(results: [.init(changeId: e2.changeId, status: "applied", seq: 900)],
                                        records: [SyncRecord(kind: .space, id: Fx.id(1).uuidString, seq: 900, body: body),
                                                  SyncRecord(kind: .tab, id: Fx.id(21).uuidString, seq: 901, body: tab)], to: local)
        #expect(repaired.changed)
    }

    // MARK: 12. Pages not yet sent

    @Test func aPendingPageIsSentAtTheNextStartIfTheTabIsStillThere() {
        var engine = synced(Fx.rich())
        engine.notePendingPage(tabID: Fx.id(20), url: URL(string: "https://later.example/")!, title: "Later")
        var local = Fx.rich()
        local.spaces[0].today[0].url = URL(string: "https://later.example/")
        // The app quit before the page was sent. At the next start:
        #expect(engine.sendPendingPages(local) == 1)
        #expect(engine.state.pendingPages.isEmpty)
        // A page whose tab has moved on since isn't sent.
        engine.notePendingPage(tabID: Fx.id(21), url: URL(string: "https://gone.example/")!, title: "Gone")
        #expect(engine.sendPendingPages(local) == 0)
        #expect(engine.state.pendingPages.isEmpty)
    }

    // MARK: 14. A clear marker skipped at first join stays skipped

    @Test func aMarkerSkippedAtFirstJoinIsSkippedOnLaterCatchUps() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        let marker = SyncRecord(kind: .marker, id: "clear-history", seq: 7, body: ["before": .number(1000)])
        _ = engine.firstJoin(account: accountRecords(Fx.snapshot(spaces: [Fx.space(1, "Home")])) + [marker], snapshot: Fx.rich())
        #expect(!engine.shouldApplyMarker(marker))
        let newer = SyncRecord(kind: .marker, id: "clear-history", seq: 40, body: ["before": .number(5000)])
        #expect(engine.shouldApplyMarker(newer))
    }
}

@MainActor @Suite struct ReviewSmallFixesTests {
    // 15. Redirects are refused, so the token can't follow one to another host.
    @Test func theSocketRequestRefusesRedirects() async {
        let refuser = RedirectRefuser()
        let task = URLSession.shared.dataTask(with: URL(string: "https://sync.browsa.test/v1/sync")!)
        let response = HTTPURLResponse(url: URL(string: "https://sync.browsa.test/v1/sync")!, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "https://elsewhere.example/"])!
        let next = await refuser.urlSession(.shared, task: task, willPerformHTTPRedirection: response,
                                            newRequest: URLRequest(url: URL(string: "https://elsewhere.example/")!))
        #expect(next == nil)
    }

    // 16. The fallback keeps to its bounds when it can, and says it was used.
    @Test func theFallbackRespectsItsBoundsAndSaysSo() {
        let told = Recorder<String>()
        let previous = Position.onFallback
        Position.onFallback = { told.add($0) }
        defer { Position.onFallback = previous }
        let keys = Position.fallback("a0", "a5", count: 3)
        #expect(keys.count == 3 && keys.allSatisfy { $0 > "a0" && $0 < "a5" })
        #expect(keys == keys.sorted())
        #expect(told.all.count == 1)
    }

    // 6. The one call a host makes keeps its live objects.
    @Test func applyingAnUpdateKeepsLiveObjects() {
        let tab = BrowserTab(id: Fx.id(20), url: URL(string: "https://site20.example/"))
        tab.openerID = Fx.id(1)
        let space = Space(id: Fx.id(1), name: "Home", today: [tab])
        var spaces = [space], archive: [BrowserTab] = [], favourites: [Favorite] = [], saved: [SavedSite] = []
        var settings = BrowserSettings()
        var snapshot = BrowserSnapshot(spaces: [space.record], selectedSpaceID: nil, favorites: [], archive: [], settings: settings, saved: [])
        snapshot.spaces[0].today[0].url = URL(string: "https://moved.example/")
        var report = BuildReport()
        report.remotePages = [Fx.id(20): URL(string: "https://moved.example/")!]
        let update = SnapshotUpdate(snapshot: snapshot, report: report)
        let result = update.apply(to: &spaces, archive: &archive, favorites: &favourites, saved: &saved, settings: &settings)
        #expect(spaces[0] === space && space.today[0] === tab)
        #expect(tab.url == URL(string: "https://moved.example/") && tab.openerID == Fx.id(1))
        #expect(result.remotePageTabIDs == [Fx.id(20)])
    }
}
