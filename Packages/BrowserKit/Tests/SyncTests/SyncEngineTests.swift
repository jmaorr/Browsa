import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

@MainActor @Suite struct SyncEngineTests {
    let ex = Fx.agentExcluded

    /// An engine that has synced `snapshot` completely: shadow = its records at seq 1...n.
    func synced(_ snapshot: BrowserSnapshot) -> SyncEngine {
        let records = RecordMapper.records(from: snapshot, exclusions: ex).records
        var seq = 0
        let shadow = Shadow(records: records.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: records[$0]!) })
        var state = SyncState(accountID: "user_1")
        state.shadow = shadow
        state.lastSeq = seq
        return SyncEngine(state: state, exclusions: ex)
    }

    func record(_ key: RecordKey, _ seq: Int, _ body: RecordBody?) -> SyncRecord {
        SyncRecord(kind: key.kind, id: key.id, seq: seq, deleted: body == nil, body: body)
    }

    func applied(_ entry: OutboxEntry, seq: Int) -> SyncEngine.Result {
        .init(changeId: entry.changeId, status: "applied", seq: seq)
    }

    @Test func remoteChangesDontEcho() {
        var engine = synced(Fx.rich())
        var body = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        body["name"] = .string("House")
        var tab = engine.state.shadow!.entries[Fx.key(.tab, 23)]!.body
        tab["page"] = .object(["url": .string("https://moved.example/"), "title": .string("Moved")])
        let update = engine.apply([record(Fx.key(.space, 1), 100, body), record(Fx.key(.tab, 23), 101, tab)], to: Fx.rich())
        #expect(update.snapshot.spaces[0].name == "House")
        #expect(update.report.remotePages == [Fx.id(23): URL(string: "https://moved.example/")!])
        let r1 = engine.capture(update.snapshot)
        #expect(r1 == .added(0))
        #expect(engine.state.outbox.isEmpty)
    }

    @Test func localEditsArentLostWhenRemoteRecordsArrive() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[1].name = "Office"           // edited here, not yet captured
        var body = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        body["name"] = .string("House")
        let update = engine.apply([record(Fx.key(.space, 1), 100, body)], to: local)
        #expect(update.snapshot.spaces.map(\.name) == ["House", "Office", "Agent"])
        #expect(engine.state.outbox.count == 1)
    }

    @Test func aPendingChangeStaysOnScreenWhileAnOlderRemoteCopyArrives() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].name = "Mine"
        engine.capture(local)
        var body = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        body["symbol"] = .string("leaf")
        let update = engine.apply([record(Fx.key(.space, 1), 100, body)], to: local)
        #expect(update.snapshot.spaces[0].name == "Mine" && update.snapshot.spaces[0].symbol == "leaf")
    }

    @Test func acksMoveChangesIntoTheShadow() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].name = "Mine"
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        var body = engine.state.shadow!.entries[Fx.key(.space, 1)]!.body
        body["name"] = .string("Mine")
        let update = engine.applyAck(results: [applied(entry, seq: 200)], records: [record(Fx.key(.space, 1), 200, body)], to: local)
        #expect(engine.state.outbox.isEmpty)
        #expect(engine.state.shadow!.entries[Fx.key(.space, 1)]?.seq == 200)
        #expect(update.snapshot.spaces[0].name == "Mine")
        #expect(update.report.remotePages.isEmpty)
    }

    @Test func refusingToDeleteTheLastSpaceBringsItBackWithItsTabs() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces.remove(at: 1)   // Work, with tab 30
        engine.capture(local)
        #expect(engine.state.outbox.entries.map(\.key) == [Fx.key(.space, 2)])
        let entry = engine.state.outbox.entries[0]
        let space = engine.state.shadow!.entries[Fx.key(.space, 2)]!
        let update = engine.applyAck(
            results: [.init(changeId: entry.changeId, status: "rejected", reason: "last_space", message: "The last Space can't be deleted.")],
            records: [record(Fx.key(.space, 2), space.seq, space.body)], to: local)
        #expect(update.snapshot.spaces.map(\.id).contains(Fx.id(2)))
        #expect(update.snapshot.spaces.first { $0.id == Fx.id(2) }?.today.map(\.id) == [Fx.id(30)])
        #expect(update.rejections == [.init(key: Fx.key(.space, 2), reason: "last_space", message: "The last Space can't be deleted.")])
        let r2 = engine.capture(update.snapshot)
        #expect(r2 == .added(0))
    }

    @Test func aRefusedFolderMoveIsUndone() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        // Folder 51 moves to the top level.
        local.spaces[0].pinnedLayout = [.tab(Fx.id(10)),
                                        .folder(PinnedFolder(id: Fx.id(50), name: "Work", isOpen: false, children: [.tab(Fx.id(11))])),
                                        .folder(PinnedFolder(id: Fx.id(51), name: "Inner", children: [.tab(Fx.id(12))])),
                                        local.spaces[0].pinnedLayout![2], .tab(Fx.id(13))]
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        #expect(entry.key == Fx.key(.folder, 51))
        let folder = engine.state.shadow!.entries[Fx.key(.folder, 51)]!
        let update = engine.applyAck(results: [.init(changeId: entry.changeId, status: "rejected", reason: "loop")],
                                     records: [record(Fx.key(.folder, 51), folder.seq, folder.body)], to: local)
        #expect(PinnedOutline.path(of: Fx.id(51), in: update.snapshot.spaces[0].pinnedLayout!) == [Fx.id(50)])
    }

    @Test func aRefusedNewTabStaysHereAndIsntResent() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[1].today.append(Fx.tab(31))
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        let update = engine.applyAck(results: [.init(changeId: entry.changeId, status: "rejected", reason: "too_large")], records: [], to: local)
        #expect(update.snapshot.spaces[1].today.map(\.id) == [Fx.id(30), Fx.id(31)])
        let r3 = engine.capture(update.snapshot)
        #expect(r3 == .added(0))
        var renamed = update.snapshot
        renamed.spaces[1].today[1].customTitle = "Smaller now"
        let r4 = engine.capture(renamed)
        #expect(r4 == .added(1))
    }

    @Test func remoteDeletesAreCountedForTheSafetyCopy() {
        var engine = synced(Fx.rich())
        let tabs = engine.state.shadow!.entries.keys.filter { $0.kind == .tab }
        let few = engine.apply(tabs.prefix(3).enumerated().map { record($0.element, 100 + $0.offset, nil) }, to: Fx.rich())
        #expect(!few.isLargeDelete)
        var many = Fx.rich()
        many.spaces[1].today = (100..<130).map { Fx.tab($0) }
        var big = synced(many)
        let deletes = big.state.shadow!.entries.keys.filter { $0.kind == .tab }.enumerated().map { record($0.element, 500 + $0.offset, nil) }
        let r5 = big.apply(deletes, to: many).isLargeDelete
        #expect(r5)
    }

    @Test func navigationSendsAPageAndOnlyForSyncedTabs() {
        var engine = synced(Fx.rich())
        let r6 = engine.sendPage(tabID: Fx.id(20), url: URL(string: "https://next.example/")!, title: "Next")
        #expect(r6)
        let again = engine.sendPage(tabID: Fx.id(20), url: URL(string: "https://next.example/")!, title: "Next")
        #expect(!again)   // already sent
        let neverSynced = engine.sendPage(tabID: Fx.id(22), url: URL(string: "https://x.example/")!, title: "X")
        #expect(!neverSynced)
        let r7 = engine.sendPage(tabID: Fx.id(23), url: URL(string: "http://localhost:8080/")!, title: "Local")
        #expect(!r7)
        #expect(engine.state.outbox.entries.count == 1)
        guard case .record(let change) = engine.state.outbox.entries[0].payload, case .set(let f, false) = change.op else { Issue.record(); return }
        #expect(f == ["page": .object(["url": .string("https://next.example/"), "title": .string("Next")])])
    }

    // MARK: Joining

    @Test func seedingAnEmptyAccountSendsEverythingAsCreates() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        let r8 = engine.capture(Fx.rich())
        #expect(r8 == .rejoinNeeded)
        engine.seed(Fx.rich())
        #expect(engine.state.seeding)
        let records = RecordMapper.records(from: Fx.rich(), exclusions: ex).records
        #expect(engine.state.outbox.count == records.count)
        #expect(engine.state.outbox.entries.allSatisfy { if case .record(let c) = $0.payload { c.isCreate } else { false } })
        #expect(engine.state.outbox.entries.first?.key?.kind == .space)
    }

    @Test func aRefusedSeedFallsBackToFirstJoin() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        engine.seed(Fx.rich())
        let results = engine.state.outbox.entries.map { SyncEngine.Result(changeId: $0.changeId, status: "rejected", reason: "not_empty") }
        _ = engine.applyAck(results: results, records: [], to: Fx.rich())
        #expect(engine.state.shadow == nil && engine.state.outbox.isEmpty && !engine.state.seeding)
    }

    /// The account as another device made it: Spaces "home " (matching Home) and "Reading", a favourite on
    /// github.com/ with another id, a tab of its own, and settings.
    func account() -> [SyncRecord] {
        let other = Fx.snapshot(
            spaces: [Fx.space(201, "Reading", today: [Fx.tab(211)]),
                     { var s = Fx.space(200, " home ", pinned: [Fx.tab(210, pinned: true)], today: [Fx.tab(212)]); s.symbol = "house"; return s }()],
            favourites: [Fx.favourite(270, "https://github.com/", order: 0)],
            archive: [Fx.tab(280, at: 1_764_450_000)],
            settings: { var s = BrowserSettings(); s.archiveAfterHours = 24; return s }())
        let records = RecordMapper.records(from: other).records
        var seq = 0
        return records.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: records[$0]!) }
    }

    @Test func firstJoinKeepsEverythingAndMatchesByName() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        let update = engine.firstJoin(account: account(), snapshot: Fx.rich())
        let s = update.snapshot
        // The account's order and look win; unmatched local Spaces follow; the Agent Space is kept.
        #expect(s.spaces.map(\.id) == [Fx.id(201), Fx.id(200), Fx.id(2), Fx.id(3)])
        #expect(s.spaces[1].name == " home " && s.spaces[1].symbol == "house")
        #expect(update.remap.spaces == [Fx.id(1): Fx.id(200)])
        // Local tabs after the account's in each section, per-device things kept.
        #expect(s.spaces[1].today.map(\.id) == [Fx.id(212), Fx.id(20), Fx.id(21), Fx.id(22), Fx.id(23)])
        #expect(s.spaces[1].pinned.first?.id == Fx.id(210))
        #expect(s.spaces[1].selectedTabID == Fx.id(20))
        #expect(PinnedOutline.folder(Fx.id(60), in: s.spaces[1].pinnedLayout!)?.live != nil)
        // Favourites by address; the local tab's favourite is repointed.
        #expect(s.favorites.map(\.id) == [Fx.id(270), Fx.id(71)])
        #expect(update.remap.favourites == [Fx.id(70): Fx.id(270)])
        #expect(s.spaces[1].today.first { $0.id == Fx.id(21) }?.favoriteID == Fx.id(270))
        // Archive union, newest first; settings: the account's win, this device's own stay.
        #expect(s.archive.map(\.id) == [Fx.id(280), Fx.id(80), Fx.id(81)])
        #expect(s.settings?.archiveAfterHours == 24 && s.settings?.allowLocalCertificateErrors == true)
        // Ids pointing at the old Space are repointed.
        #expect(s.selectedSpaceID == Fx.id(200))
        // The account says "no Space for outside links", and the account's settings win.
        #expect(s.settings?.externalLinksSpaceID == nil)
        #expect(update.isFirstJoin)
        // What goes up: creates for everything local, nothing deleted, nothing about the account's records.
        let changes = engine.state.outbox.entries.compactMap { if case .record(let c) = $0.payload { c } else { nil } }
        #expect(!changes.contains { $0.isDelete })
        #expect(changes.contains { $0.key == Fx.key(.space, 2) && $0.isCreate })
        #expect(changes.contains { $0.key == Fx.key(.tab, 20) && $0.isCreate })
        #expect(!changes.contains { $0.key == Fx.key(.space, 1) })
        #expect(!changes.contains { $0.key == Fx.key(.favourite, 70) })
        let r9 = engine.capture(s)
        #expect(r9 == .added(0))
    }

    /// Folders in Today stay on the device, so nothing else brings them along when a Space joins the account's of
    /// the same name and becomes a new Space here.
    @Test func firstJoinKeepsTodayFolders() {
        var engine = SyncEngine(state: SyncState(accountID: "u"), exclusions: ex)
        var local = Fx.rich()
        let folder = PinnedFolder(id: Fx.id(90), name: "Trip", color: "teal")
        local.spaces[0].todayFolders = [folder]
        local.spaces[0].today[0].todayFolderID = folder.id
        let inIt = local.spaces[0].today[0].id
        var live = local.spaces.map(Space.init), archive: [BrowserTab] = [], favourites: [Favorite] = [], saved: [SavedSite] = [], settings = BrowserSettings()
        let joined = engine.firstJoin(account: account(), snapshot: local).snapshot
        SnapshotMerge.apply(joined, to: &live, archive: &archive, favorites: &favourites, saved: &saved, settings: &settings)
        let home = live.first { $0.id == Fx.id(200) }
        #expect(home?.todayFolders.map(\.id) == [folder.id])
        #expect(home?.today.first { $0.id == inIt }?.todayFolderID == folder.id)
    }

    @Test func rejoinDropsWhatTheServerLostAndUploadsWhatNeverSynced() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[1].today.append(Fx.tab(31))   // never synced
        local.spaces[0].name = "Edited offline"    // an edit since the shadow
        // The server's state: tab 23 and Space 2 (with tab 30) are gone; tab 20 moved on to another page.
        var server = engine.state.shadow!.entries
        server[Fx.key(.tab, 23)] = nil
        server[Fx.key(.space, 2)] = nil
        server[Fx.key(.tab, 30)] = nil
        server[Fx.key(.tab, 20)]!.body["page"] = .object(["url": .string("https://later.example/"), "title": .string("Later")])
        var seq = 0
        let account = server.keys.sorted().map { k -> SyncRecord in seq += 1; return SyncRecord(kind: k.kind, id: k.id, seq: seq, body: server[k]!.body) }
        let update = engine.rejoin(account: account, snapshot: local)
        let s = update.snapshot
        #expect(!s.spaces.contains { $0.id == Fx.id(2) })
        #expect(!s.spaces[0].today.contains { $0.id == Fx.id(23) })
        #expect(s.spaces[0].name == "Edited offline")
        #expect(s.spaces[0].today.first?.url == URL(string: "https://later.example/"))
        // Tab 31 was in a Space the server deleted: it goes with it (its create is dropped too, as Space 2 is gone).
        let keys = engine.state.outbox.entries.compactMap(\.key)
        #expect(keys.contains(Fx.key(.space, 1)))
        #expect(!keys.contains(Fx.key(.tab, 23)))
        let r10 = engine.capture(s)
        #expect(r10 == .added(0))
    }

    @Test func rejoinUploadsANeverSyncedTabInASurvivingSpace() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].today.append(Fx.tab(32))
        let account = engine.state.shadow!.entries.keys.sorted().enumerated().map { i, k in
            SyncRecord(kind: k.kind, id: k.id, seq: i + 1, body: engine.state.shadow!.entries[k]!.body)
        }
        let update = engine.rejoin(account: account, snapshot: local)
        #expect(update.snapshot.spaces[0].today.contains { $0.id == Fx.id(32) })
        let sent: [LocalChange] = engine.state.outbox.entries.compactMap { if case .record(let c) = $0.payload { c } else { nil } }
        #expect(sent == [.create(Fx.key(.tab, 32), RecordMapper.records(from: local, exclusions: ex).records[Fx.key(.tab, 32)]!)])
    }

    // MARK: History

    @Test func historyGoesUpAsAdditionsAndServerTotalsKeepPendingVisits() {
        var engine = synced(Fx.rich())
        let url = URL(string: "https://example.com/a")!
        let t = Date(timeIntervalSince1970: 1_764_000_000)
        var row = HistoryStore.SyncRow(key: "example.com/a", url: url, title: "A", visitCount: 3, lastVisit: t)
        let r11 = engine.queueHistory([row])
        #expect(r11 == 1)
        guard case .history(let first) = engine.state.outbox.entries.last!.payload else { Issue.record(); return }
        #expect(first == [HistoryUpload(id: "example.com/a", url: url.absoluteString, title: "A", visits: 3, lastVisitedAt: 1_764_000_000_000)])
        let none = engine.queueHistory([row])
        #expect(none == 0)   // nothing new
        // Two more visits here; meanwhile the server says the total is 10 (another device added 7).
        row.visitCount = 5
        row.lastVisit = t.addingTimeInterval(60)
        let server = SyncRecord(kind: .history, id: "example.com/a", seq: 50,
                                body: ["url": .string(url.absoluteString), "title": .string("A"), "visitCount": .number(10), "lastVisitedAt": .number(1_764_000_030_000)])
        let merged = engine.mergeHistory([server], local: [row])
        #expect(merged.first?.visitCount == 12)
        #expect(merged.first?.lastVisit == t.addingTimeInterval(60))
        engine.queueHistory(merged)
        guard case .history(let second) = engine.state.outbox.entries.last!.payload else { Issue.record(); return }
        #expect(second.first?.visits == 2)
    }

    @Test func markersBecomeRemovals() {
        let clear = SyncRecord(kind: .marker, id: "clear-history", seq: 3, body: ["before": .number(1_000)])
        let one = SyncRecord(kind: .marker, id: "remove-history:example.com/a", seq: 4, body: ["before": .number(2_000)])
        #expect(HistorySync.removal(for: clear) == .init(key: nil, before: Date(timeIntervalSince1970: 1)))
        #expect(HistorySync.removal(for: one) == .init(key: "example.com/a", before: Date(timeIntervalSince1970: 2)))
    }

    @Test func stateSurvivesSavingAndLoading() throws {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].name = "Saved"
        engine.capture(local)
        engine.state.refused[Fx.key(.tab, 9)] = ["x": .bool(true)]
        engine.queueHistory([.init(key: "k", url: URL(string: "https://k.example")!, title: "K", visitCount: 1, lastVisit: .now)])
        let data = try JSONEncoder().encode(engine.state)
        #expect(try JSONDecoder().decode(SyncState.self, from: data) == engine.state)
        #expect(SyncState.read(from: URL(fileURLWithPath: "/nonexistent/sync.json")) == .missing)
    }
}

@MainActor @Suite struct FinalRulesTests {
    let ex = Fx.agentExcluded

    func synced(_ snapshot: BrowserSnapshot) -> SyncEngine {
        let records = RecordMapper.records(from: snapshot, exclusions: ex).records
        var seq = 0
        let shadow = Shadow(records: records.keys.sorted().map { seq += 1; return SyncRecord(kind: $0.kind, id: $0.id, seq: seq, body: records[$0]!) })
        var state = SyncState(accountID: "u")
        state.shadow = shadow
        return SyncEngine(state: state, exclusions: ex)
    }

    // MARK: Settings

    @Test func aBraveKeyNeverLeavesTheDevice() {
        var s = Fx.rich()
        s.settings!.searchEngine = .brave(apiKey: "BSA-secret-key")
        let records = RecordMapper.records(from: s, exclusions: ex).records
        #expect(records[RecordKey(.setting, "searchEngine")]?["value"] == .string("brave"))
        let all = String(decoding: try! JSONEncoder().encode(records.map(\.value)), as: UTF8.self)
        #expect(!all.contains("BSA-secret-key"))
    }

    @Test func aRemoteBraveKeepsThisDevicesOwnKey() {
        var mine = BrowserSettings()
        mine.searchEngine = .brave(apiKey: "local-key")
        SyncedSettings.apply("searchEngine", .string("brave"), to: &mine)
        #expect(mine.searchEngine == .brave(apiKey: "local-key"))
        var other = BrowserSettings()
        SyncedSettings.apply("searchEngine", .string("brave"), to: &other)
        #expect(other.searchEngine == .brave(apiKey: ""))
        SyncedSettings.apply("searchEngine", .string("duckDuckGo"), to: &mine)
        #expect(mine.searchEngine == .duckDuckGo)
    }

    @Test func additionalSearchEnginesRoundTripThroughSync() {
        let engines: [SearchEngine] = [
            .ecosia, .bing, .brave(apiKey: ""), .kagi, .startpage, .qwant, .swisscows,
        ]
        for engine in engines {
            var original = BrowserSettings()
            original.searchEngine = engine
            let value = SyncedSettings.values(of: original)["searchEngine"]
            #expect(value == .string(engine.identifier))
            var restored = BrowserSettings()
            if let value {
                #expect(SyncedSettings.apply("searchEngine", value, to: &restored))
                #expect(restored.searchEngine == engine)
            }
        }
    }

    @Test func archiveAfterIsHoursOrNever() {
        var s = BrowserSettings()
        s.archiveAfterHours = ArchiveRules.never
        #expect(SyncedSettings.values(of: s)["archiveAfterHours"] == .string("never"))
        s.archiveAfterHours = 6
        #expect(SyncedSettings.values(of: s)["archiveAfterHours"] == .number(6))
        var other = BrowserSettings()
        SyncedSettings.apply("archiveAfterHours", .string("never"), to: &other)
        #expect(other.archiveAfterHours == ArchiveRules.never)
        // A period this device's picker doesn't list is kept and honoured.
        SyncedSettings.apply("archiveAfterHours", .number(3), to: &other)
        #expect(other.archiveAfterHours == 3)
    }

    // MARK: Rejections

    @Test func aQuotaRefusalKeepsTheChangeHereAndDoesntRetry() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].name = "Renamed"
        local.spaces[1].today.append(Fx.tab(31))
        engine.capture(local)
        let entries = engine.state.outbox.entries
        let space = engine.state.shadow!.entries[Fx.key(.space, 1)]!
        let update = engine.applyAck(
            results: entries.map { .init(changeId: $0.changeId, status: "rejected", reason: "quota") },
            records: [SyncRecord(kind: .space, id: Fx.id(1).uuidString, seq: space.seq, body: space.body)], to: local)
        #expect(update.snapshot.spaces[0].name == "Renamed")
        #expect(update.snapshot.spaces[1].today.contains { $0.id == Fx.id(31) })
        #expect(update.rejections.allSatisfy { $0.reason == "quota" })
        let again = engine.capture(update.snapshot)
        #expect(again == .added(0))
    }

    @Test func unknownRecordDropsThePlainSetAndTheNextLookSendsACreate() {
        var engine = synced(Fx.rich())
        // The server lost tab 23 (the shadow still thinks it has it): a plain set is refused.
        var local = Fx.rich()
        local.spaces[0].today[3].customTitle = "Mine"
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        let update = engine.applyAck(results: [.init(changeId: entry.changeId, status: "rejected", reason: "unknown_record")],
                                     records: [], to: local)
        #expect(engine.state.outbox.entries.compactMap { if case .record(let c) = $0.payload { c } else { nil } }
            .contains { $0.key == Fx.key(.tab, 23) && $0.isCreate })
        #expect(update.snapshot.spaces[0].today.contains { $0.id == Fx.id(23) })
    }

    @Test func aClampedTimeComingBackIsNotAConflict() {
        var engine = synced(Fx.rich())
        var local = Fx.rich()
        local.spaces[0].today[0].lastActive = Date(timeIntervalSince1970: 1_900_000_000)   // a clock far ahead
        engine.capture(local)
        let entry = engine.state.outbox.entries[0]
        var body = engine.state.shadow!.entries[Fx.key(.tab, 20)]!.body
        body["lastActive"] = .number(1_800_000_000_000)   // what the server kept: its clock plus 5 minutes
        let update = engine.applyAck(results: [.init(changeId: entry.changeId, status: "applied", seq: 900)],
                                     records: [SyncRecord(kind: .tab, id: Fx.id(20).uuidString, seq: 900, body: body)], to: local)
        #expect(update.snapshot.spaces[0].today[0].lastActive == Date(timeIntervalSince1970: 1_800_000_000))
        let again = engine.capture(update.snapshot)
        #expect(again == .added(0))
    }

    @Test func aClampedVisitTimeDoesntCauseAnotherUpload() {
        var engine = synced(Fx.rich())
        let url = URL(string: "https://example.com/a")!
        let row = HistoryStore.SyncRow(key: "example.com/a", url: url, title: "A", visitCount: 1, lastVisit: Date(timeIntervalSince1970: 1_900_000_000))
        engine.queueHistory([row])
        let server = SyncRecord(kind: .history, id: "example.com/a", seq: 5, body: [
            "url": .string(url.absoluteString), "title": .string("A"), "visitCount": .number(1), "lastVisitedAt": .number(1_800_000_000_000)])
        let merged = engine.mergeHistory([server], local: [row])
        let batches = engine.queueHistory(merged)
        #expect(batches == 0)
    }

    // MARK: Provisional Spaces

    @Test func aSpaceMadeDuringCatchUpIsntSentUntilLiveAndOnlyIfStillNeeded() {
        var engine = synced(Fx.rich())
        engine.isLive = false
        // Every Space is deleted in this page: a "Personal" Space is made so the app has one.
        let tombstones = engine.state.shadow!.entries.keys.filter { $0.kind == .space || $0.kind == .tab || $0.kind == .folder }
            .enumerated().map { SyncRecord(kind: $0.element.kind, id: $0.element.id, seq: 1000 + $0.offset, deleted: true, body: nil) }
        let page1 = engine.apply(tombstones, to: Fx.rich())
        let personal = try! #require(page1.report.createdSpaceID)
        #expect(engine.state.provisionalSpaces == [personal])
        #expect(!engine.state.outbox.entries.contains { $0.key == RecordKey(.space, personal.uuidString) })
        // The next page brings a Space: the empty Personal Space goes, and nothing was ever sent for it.
        let work = Fx.space(700, "Work 2")
        let page2 = engine.apply([SyncRecord(kind: .space, id: work.id.uuidString, seq: 2000, body: ["name": .string("Work 2"), "position": .string("a0")])],
                                 to: page1.snapshot)
        #expect(!page2.snapshot.spaces.contains { $0.id == personal })
        engine.isLive = true
        engine.capture(page2.snapshot)
        #expect(!engine.state.outbox.entries.contains { $0.key == RecordKey(.space, personal.uuidString) })
        #expect(engine.state.provisionalSpaces.isEmpty)
    }

    @Test func aProvisionalSpaceStillNeededOnceLiveIsUploaded() {
        var engine = synced(Fx.rich())
        engine.isLive = false
        let tombstones = engine.state.shadow!.entries.keys.filter { $0.kind == .space }
            .enumerated().map { SyncRecord(kind: .space, id: $0.element.id, seq: 1000 + $0.offset, deleted: true, body: nil) }
        let page = engine.apply(tombstones, to: Fx.rich())
        let personal = try! #require(page.report.createdSpaceID)
        engine.capture(page.snapshot)
        #expect(!engine.state.outbox.entries.contains { $0.key == RecordKey(.space, personal.uuidString) })
        engine.isLive = true
        engine.capture(page.snapshot)
        #expect(engine.state.outbox.entries.contains { $0.key == RecordKey(.space, personal.uuidString) })
    }
}
