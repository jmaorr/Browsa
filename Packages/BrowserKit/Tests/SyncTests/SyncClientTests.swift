import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

/// The app's state owner, as a test sees it.
@MainActor
final class TestHost: SyncHost {
    var snapshot: BrowserSnapshot?
    /// What `state.json` on disk holds: written at the end of `syncApply`, as a real app's save would be.
    var durable: BrowserSnapshot?
    var updates: [SnapshotUpdate] = []
    var syncExclusions: SyncExclusions
    /// Called inside `syncApply` after applying and before saving ("crash before the save"), and after saving.
    var beforeSave: (@MainActor (TestHost) -> Void)?
    var afterSave: (@MainActor (TestHost) -> Void)?
    /// A log of saves, shared with the sync state's saves, to check their order.
    var saves: Recorder<String>?
    /// Makes `syncSnapshot` return nil, as an app whose state can't be read.
    var unreadable = false
    /// Makes the save in `syncApplyAndSave` fail.
    var saveFails = false

    init(_ snapshot: BrowserSnapshot?, exclusions: SyncExclusions = SyncExclusions()) {
        self.snapshot = snapshot
        self.durable = snapshot
        self.syncExclusions = exclusions
    }

    func syncSnapshot() -> BrowserSnapshot? { unreadable ? nil : snapshot }
    func syncApply(_ update: SnapshotUpdate) async {
        updates.append(update)
        snapshot = update.snapshot
        beforeSave?(self)
        await Task.yield()      // the save takes a moment
        durable = snapshot
        saves?.add("state")
        afterSave?(self)
    }

    func syncApplyAndSave(_ update: SnapshotUpdate) async -> Bool {
        guard saveFails else {
            await syncApply(update)
            return true
        }
        updates.append(update)
        snapshot = update.snapshot   // applied in memory, but the disk write failed
        return false
    }

    /// What this device holds that syncs.
    var records: [RecordKey: RecordBody] {
        snapshot.map { RecordMapper.records(from: $0, exclusions: syncExclusions).records } ?? [:]
    }
}

/// One device: a host, a history store and a client, against a server.
@MainActor
struct Device {
    let host: TestHost
    let history: HistoryStore
    let client: SyncClient
    let sleeps: Recorder<Duration>
    let tokens: Recorder<String>

    init(_ name: String, user: String, snapshot: BrowserSnapshot?, server: FakeSyncServer, state: SyncState? = nil,
         exclusions: SyncExclusions = SyncExclusions(), transport: (any SyncTransport)? = nil, url: URL? = nil,
         token: (@Sendable () async throws -> String)? = nil, log: @escaping @Sendable (String) -> Void = { _ in },
         saveDelay: Duration = .zero, persisted: Recorder<SyncState>? = nil, minimumSocketLife: Duration = .zero) {
        host = TestHost(snapshot, exclusions: exclusions)
        history = HistoryStore(fileURL: nil)
        let sleeps = Recorder<Duration>(), tokens = Recorder<String>()
        self.sleeps = sleeps
        self.tokens = tokens
        var config = SyncClient.Configuration(url: url ?? URL(string: "wss://sync.browsa.test/v1/sync")!)
        config.saveDelay = saveDelay
        config.minimumSocketLife = minimumSocketLife
        client = SyncClient(configuration: config,
                            transport: transport ?? FakeTransport(server: server), state: state ?? SyncState(accountID: user),
                            host: host, history: history,
                            tokenProvider: token ?? { tokens.add("user:\(user)"); return "user:\(user)" },
                            persist: { persisted?.add($0) },
                            sleep: { d in
                                if d < .seconds(10), d != saveDelay { sleeps.add(d) }   // backoff waits, not the keep-alive or saves
                                try await Task.sleep(for: d < .seconds(10) ? .milliseconds(2) : .seconds(3600))
                            },
                            random: { 0.5 }, log: log)
    }

    func edit(_ change: (inout BrowserSnapshot) -> Void) async {
        change(&host.snapshot!)
        await client.localChanged()
    }
}

final class Recorder<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.withLock { items.append(item) } }
    var all: [T] { lock.withLock { items } }
}

/// Waits until `condition` holds, letting both sides work. Fails the test after about two seconds.
@MainActor
func eventually(_ devices: [Device], _ what: String = "", _ condition: @MainActor () -> Bool,
                sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<400 {
        for d in devices { await d.client.settled() }
        if condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("timed out waiting: \(what)", sourceLocation: sourceLocation)
}

@MainActor @Suite(.serialized) struct SyncClientTests {
    let server = FakeSyncServer()
    let ex = Fx.agentExcluded

    func phone() -> BrowserSnapshot {
        Fx.snapshot(spaces: [Fx.space(300, "HOME", today: [Fx.tab(301, "https://phone.example/")]), Fx.space(302, "Travel")],
                    favourites: [Fx.favourite(370, "https://github.com", order: 0)])
    }

    @Test func seedThenASecondDeviceJoinsAndBothConverge() async {
        let mac = Device("mac", user: "u1", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("u1").count == mac.host.records.count && mac.host.records.count > 0 }
        #expect(server.received.contains { $0.text.contains("\"seed\":true") })

        let iphone = Device("iphone", user: "u1", snapshot: phone(), server: server)
        await iphone.client.start()
        await eventually([mac, iphone], "converged") { mac.host.records == iphone.host.records && server.liveRecords("u1") == mac.host.records }
        let s = iphone.host.snapshot!
        // The phone's "HOME" matched the Mac's "Home"; its tab is kept after the Mac's.
        #expect(s.spaces.map(\.name) == ["Home", "Work", "Travel"])
        #expect(s.spaces[0].today.last?.id == Fx.id(301))
        #expect(iphone.host.updates.first { $0.isFirstJoin }?.remap.spaces == [Fx.id(300): Fx.id(1)])
        // And the Mac got the phone's things.
        #expect(mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(301) })
        #expect(mac.host.snapshot!.spaces.contains { $0.name == "Travel" })
        // The Mac kept what never syncs.
        #expect(mac.host.snapshot!.spaces.contains { $0.id == Fx.id(3) })
        #expect(mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(22) })
        let status = await iphone.client.status
        #expect(status == .upToDate(pending: 0))
    }

    func pair() async -> (Device, Device) {
        let mac = Device("mac", user: "u2", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("u2").count == mac.host.records.count && mac.host.records.count > 0 }
        let iphone = Device("iphone", user: "u2", snapshot: Fx.snapshot(spaces: [Fx.space(400, "Scratch")]), server: server)
        await iphone.client.start()
        await eventually([mac, iphone], "paired") { mac.host.records == iphone.host.records }
        return (mac, iphone)
    }

    @Test func concurrentEditsDeletesAndReordersConverge() async {
        let (mac, iphone) = await pair()
        await mac.edit { $0.spaces[0].name = "House" }
        await iphone.edit { $0.spaces[1].today.append(Fx.tab(500, "https://new.example/")) }
        await eventually([mac, iphone], "edits") {
            mac.host.records == iphone.host.records && mac.host.snapshot!.spaces[1].today.contains { $0.id == Fx.id(500) }
        }
        #expect(iphone.host.snapshot!.spaces[0].name == "House")

        // Delete on the phone; the Mac closes it.
        await iphone.edit { $0.spaces[0].today.removeAll { $0.id == Fx.id(20) } }
        await eventually([mac, iphone], "delete") { !mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(20) } }
        #expect(mac.host.updates.contains { $0.report.removedOpenTabIDs.contains(Fx.id(20)) })

        // Reorder on the Mac.
        await mac.edit { s in
            let last = s.spaces[0].today.removeLast()
            s.spaces[0].today.insert(last, at: 0)
        }
        await eventually([mac, iphone], "reorder") { mac.host.records == iphone.host.records }
        #expect(iphone.host.snapshot!.spaces[0].today.first?.id == Fx.id(23))
        // The reorder was one change to one record.
        let pushes = server.received.filter { $0.text.contains("\"type\":\"push\"") }.last!.text
        #expect(pushes.components(separatedBy: "changeId").count - 1 == 1)
    }

    @Test func aRemotePageArrivesFlaggedAndClearsTheRestoreState() async {
        let (mac, iphone) = await pair()
        await iphone.client.sendPage(tabID: Fx.id(20), url: URL(string: "https://next.example/")!, title: "Next")
        await eventually([mac, iphone], "page") { mac.host.snapshot!.spaces[0].today.first { $0.id == Fx.id(20) }?.url?.host() == "next.example" }
        let tab = mac.host.snapshot!.spaces[0].today.first { $0.id == Fx.id(20) }!
        #expect(tab.interactionState == nil && tab.title == "Next")
        #expect(mac.host.updates.contains { $0.report.remotePages[Fx.id(20)] == URL(string: "https://next.example/") })
        // The phone's own page coming back in its ack isn't a remote page for it.
        #expect(!iphone.host.updates.contains { $0.report.remotePages[Fx.id(20)] != nil && !$0.isFirstJoin })
    }

    @Test func aFailedSaveStopsSyncAndKeepsNothingOfTheChange() async {
        let persisted = Recorder<SyncState>()
        let mac = Device("mac", user: "u1", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("u1").count == mac.host.records.count && mac.host.records.count > 0 }
        let iphone = Device("iphone", user: "u1", snapshot: phone(), server: server, persisted: persisted)
        iphone.host.saveFails = true
        await iphone.client.start()
        var status = await iphone.client.status
        for _ in 0..<400 where status != .stopped(.saveFailed) {
            await iphone.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            status = await iphone.client.status
        }
        #expect(status == .stopped(.saveFailed))
        #expect(!iphone.host.updates.isEmpty)
        // Nothing of the join was kept: no shadow was ever saved.
        #expect(persisted.all.allSatisfy { $0.shadow == nil })
        #expect(await iphone.client.state.shadow == nil)
    }

    @Test func reconnectsAtOnceAfterTheSocketsMaximumLifeAndSendsWhatWaited() async {
        let (mac, iphone) = await pair()
        let before = mac.tokens.all.count
        server.close("u2", code: 4001)
        await mac.edit { $0.spaces[1].name = "Office" }
        await eventually([mac, iphone], "after 4001") { iphone.host.snapshot!.spaces.contains { $0.name == "Office" } }
        #expect(mac.tokens.all.count == before + 1)    // a fresh token for the new connection
        #expect(mac.sleeps.all.isEmpty)                // no backoff for 4001
        // The token went only in the Authorization header.
        #expect(server.connectHeaders.allSatisfy { $0.keys.sorted() == ["Authorization"] && $0["Authorization"]!.hasPrefix("Bearer ") })
    }

    @Test func backoffGrowsAndResetsOnlyAfterWelcome() async {
        let mac = Device("mac", user: "u3", snapshot: Fx.rich(), server: server, exclusions: ex)
        server.refuseNext = [503, 401, 503]
        await mac.client.start()
        await eventually([mac], "connected") { server.liveRecords("u3").count > 0 }
        #expect(mac.sleeps.all == [.milliseconds(750), .milliseconds(1500), .milliseconds(3000)])
        server.close("u3", code: 1011)
        await eventually([mac], "reconnected") { mac.tokens.all.count == 5 }
        #expect(mac.sleeps.all.last == .milliseconds(750))   // started again from the first step
    }

    @Test func accountDeletedAndUnsupportedVersionStop() async {
        let mac = Device("mac", user: "u4", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("u4").count > 0 }
        server.deleteAccount("u4")
        var status = await mac.client.status
        for _ in 0..<200 where status != .stopped(.accountDeleted) {
            try? await Task.sleep(for: .milliseconds(5))
            status = await mac.client.status
        }
        #expect(status == .stopped(.accountDeleted))
        #expect(mac.host.snapshot!.spaces.count == 3)    // data on the device stays

        let other = Device("other", user: "u4", snapshot: Fx.rich(), server: server, exclusions: ex)
        await other.client.start()
        status = await other.client.status
        for _ in 0..<200 where status != .stopped(.accountDeleted) {
            try? await Task.sleep(for: .milliseconds(5))
            status = await other.client.status
        }
        #expect(status == .stopped(.accountDeleted))     // HTTP 410 at the handshake
    }

    @Test func aDeviceTooFarBehindRejoinsAndDropsWhatTheServerLost() async {
        let (mac, iphone) = await pair()
        await iphone.client.stop()
        await mac.edit { $0.spaces[0].today.removeAll { $0.id == Fx.id(21) } }
        await eventually([mac], "deleted") { server.liveRecords("u2")[Fx.key(.tab, 21)] == nil }
        let lastSeq = await iphone.client.state.lastSeq
        server.prune("u2", horizon: lastSeq + 1)
        await iphone.edit { $0.spaces[0].today.append(Fx.tab(600, "https://offline.example/")) }
        await iphone.client.start()
        await eventually([mac, iphone], "rejoined") { mac.host.records == iphone.host.records && mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(600) } }
        #expect(!iphone.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(21) })
    }

    @Test func aChangedEpochRejoinsToo() async {
        let (mac, iphone) = await pair()
        await iphone.client.stop()
        server.replaceStorage("u2")
        await iphone.client.start()
        await eventually([mac, iphone], "epoch") { iphone.host.records == server.liveRecords("u2") }
        var state = await iphone.client.state
        for _ in 0..<200 where state.epoch != server.account("u2").epoch {
            await iphone.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            state = await iphone.client.state
        }
        #expect(state.epoch == server.account("u2").epoch)
    }

    @Test func twoDevicesSeedingAtOnceEndUpMerged() async {
        let mac = Device("mac", user: "u5", snapshot: Fx.rich(), server: server, exclusions: ex)
        let iphone = Device("iphone", user: "u5", snapshot: phone(), server: server)
        // Both see an empty account; the phone's seed lands first, the Mac's is refused and it merges instead.
        await iphone.client.start()
        await mac.client.start()
        await eventually([mac, iphone], "merged") {
            mac.host.records == iphone.host.records && mac.host.snapshot!.spaces.contains { $0.name == "Travel" }
                && iphone.host.snapshot!.spaces.contains { $0.name == "Work" }
        }
    }

    @Test func historyGoesUpInBatchesAndComesDownMerged() async {
        let (mac, iphone) = await pair()
        let url = URL(string: "https://read.example/story")!
        await mac.history.recordVisit(url: url, title: "Story", source: .typed, at: Date(timeIntervalSince1970: 1_764_000_000))
        await mac.history.recordVisit(url: url, title: "Story", source: .link, at: Date(timeIntervalSince1970: 1_764_000_100))
        await iphone.history.recordVisit(url: url, title: "Story", source: .typed, at: Date(timeIntervalSince1970: 1_764_000_050))
        await mac.client.uploadHistory()
        await eventually([mac], "mac upload") { server.account("u2").history["read.example/story"]?.visits == 2 }
        await iphone.client.uploadHistory()
        await eventually([mac, iphone], "merged") { server.account("u2").history["read.example/story"]?.visits == 3 }
        // The Mac learns the total when the phone's batch is broadcast.
        var macRows = await mac.history.syncRows()
        for _ in 0..<200 where macRows.first?.visitCount != 3 {
            await mac.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            macRows = await mac.history.syncRows()
        }
        #expect(macRows.first?.visitCount == 3)
        // Clearing on the phone clears the Mac too.
        await iphone.history.clearAll()
        await iphone.client.clearHistory(at: Date(timeIntervalSince1970: 1_764_000_200))
        for _ in 0..<200 where !macRows.isEmpty {
            await mac.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            macRows = await mac.history.syncRows()
        }
        #expect(macRows.isEmpty)
    }

    @Test func aChosenSignOutClearsTheOutboxAndALostSessionKeepsIt() async {
        let (mac, _) = await pair()
        await mac.client.stop()
        await mac.edit { $0.spaces[0].name = "Waiting" }
        await mac.client.settled()
        let waiting = await mac.client.state.outbox.count
        #expect(waiting == 1)
        await mac.client.signOut()
        await mac.client.settled()
        let after = await mac.client.state
        #expect(after.outbox.isEmpty && after.shadow != nil)
    }

    @Test func aLostSessionStopsAndKeepsTheOutbox() async {
        var state = SyncState(accountID: "u6")
        state.shadow = Shadow()
        state.outbox.add([.create(Fx.key(.space, 1), ["name": .string("Kept")])], shadow: Shadow())
        let mac = Device("mac", user: "u6", snapshot: Fx.rich(), server: server, state: state, exclusions: ex,
                         token: { throw SyncClient.SessionLost() })
        await mac.client.start()
        await mac.client.settled()
        let status = await mac.client.status
        #expect(status == .stopped(.sessionLost))
        #expect(await mac.client.state.outbox.count == 1)
    }

    @Test func anUnsupportedVersionStopsForGood() async {
        let mac = Device("mac", user: "u7", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("u7").count > 0 }
        server.close("u7", code: 4400)
        var status = await mac.client.status
        for _ in 0..<200 where status != .stopped(.unsupportedVersion) {
            try? await Task.sleep(for: .milliseconds(5))
            status = await mac.client.status
        }
        #expect(status == .stopped(.unsupportedVersion))
    }

    // MARK: The final server rules

    func pushes(_ user: String) -> [String] {
        server.received.filter { $0.user == user && $0.text.contains("\"type\":\"push\"") }.map(\.text)
    }

    @Test func acksAndChangesInPartsAndOnePushAtATime() async {
        server.pageLimit = 50
        let (mac, iphone) = await pair()
        await mac.edit { $0.spaces[1].today += (1000..<1120).map { Fx.tab($0) } }
        await eventually([mac, iphone], "120 tabs") { iphone.host.snapshot!.spaces[1].today.count == 121 }
        let before = pushes("u2").count
        await mac.edit { $0.spaces.remove(at: 1) }   // the Space and its 121 tabs: an ack and changes in parts
        await eventually([mac, iphone], "space gone") {
            !iphone.host.snapshot!.spaces.contains { $0.id == Fx.id(2) } && mac.host.records == iphone.host.records
                && server.liveRecords("u2")[Fx.key(.tab, 1000)] == nil
        }
        #expect(pushes("u2").count == before + 1)
        #expect(iphone.host.updates.filter { $0.report.removedOpenTabIDs.contains(Fx.id(1000)) }.count == 1)
        var status = await mac.client.status
        for _ in 0..<200 where status != .upToDate(pending: 0) {
            await mac.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            status = await mac.client.status
        }
        #expect(status == .upToDate(pending: 0))
    }

    @Test func rateLimitedPushesWaitAndGoAgain() async {
        server.rateCapacity = 10
        server.rateRefill = 40
        let (mac, iphone) = await pair()
        await mac.edit { $0.spaces[1].today += (1200..<1220).map { Fx.tab($0) } }
        await mac.client.settled()
        await mac.edit { $0.spaces[1].today += (1220..<1240).map { Fx.tab($0) } }   // the bucket is empty now
        await eventually([mac, iphone], "40 tabs") { iphone.host.snapshot!.spaces[1].today.count == 41 && mac.host.records == iphone.host.records }
        #expect(server.received.count > 0)
        #expect(mac.sleeps.all.contains { $0 > .zero })   // it waited as asked
        let outbox = await mac.client.state.outbox.count
        #expect(outbox == 0)
    }

    @Test func theOldestSocketIsReplacedAndReconnectsWithBackoff() async {
        server.socketCap = 2
        let (mac, iphone) = await pair()
        let intruder = try! server.connect(headers: ["Authorization": "Bearer user:u2"])   // a third socket
        await eventually([mac, iphone], "mac back") { mac.tokens.all.count >= 2 }
        #expect(mac.sleeps.all.count >= 1)   // 4004 waits like a dropped connection
        server.disconnected(intruder)
        await mac.edit { $0.spaces[0].name = "After 4004" }
        await eventually([mac, iphone], "still syncing") { iphone.host.snapshot!.spaces[0].name == "After 4004" }
    }

    @Test func aStorageLimitKeepsTheChangeHereAndSaysSo() async {
        let (mac, iphone) = await pair()
        server.quota = [.tab: server.account("u2").rows.keys.filter { $0.kind == .tab }.count + 1]
        await mac.edit { $0.spaces[1].today += [Fx.tab(1300), Fx.tab(1301)] }
        await eventually([mac, iphone], "one in, one refused") {
            iphone.host.snapshot!.spaces[1].today.count == 2 && mac.host.updates.contains { $0.rejections.contains { $0.reason == "quota" } }
        }
        var status = await mac.client.status
        for _ in 0..<200 where status != .storageFull(pending: 0) {
            await mac.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            status = await mac.client.status
        }
        #expect(status == .storageFull(pending: 0))
        #expect(mac.host.snapshot!.spaces[1].today.count == 3)   // the refused tab stays on the Mac
        let sent = pushes("u2").count
        await mac.client.localChanged()
        await mac.client.settled()
        #expect(pushes("u2").count == sent)                      // and isn't sent again
    }

    @Test func aTabNamingAnUnknownFavouriteSettlesOnNone() async {
        let (mac, iphone) = await pair()
        await mac.edit { s in
            var t = Fx.tab(1400)
            t.favoriteID = Fx.id(999)
            s.spaces[1].today.append(t)
        }
        await eventually([mac, iphone], "settled") {
            mac.host.records == iphone.host.records && iphone.host.snapshot!.spaces[1].today.contains { $0.id == Fx.id(1400) }
        }
        #expect(server.liveRecords("u2")[Fx.key(.tab, 1400)]?["favouriteId"] == .null)
        let outbox = await mac.client.state.outbox.count
        #expect(outbox == 0)
    }

    @Test func twoDevicesCatchingUpThroughAGapDontBothAddPersonal() async {
        let (mac, iphone) = await pair()
        let third = Device("ipad", user: "u2", snapshot: Fx.snapshot(spaces: [Fx.space(800, "Pad")]), server: server)
        await third.client.start()
        await eventually([mac, iphone, third], "three") { third.host.records == mac.host.records }
        await mac.client.stop()
        await iphone.client.stop()
        // The iPad replaces every Space with a new one, then renames it, so a catch-up sees the deletes first.
        // (As a person would: add the new Space first, then delete the others; deleting every Space at once
        // would trip the mass-delete guard.)
        await third.edit { s in s.spaces.append(Fx.space(801, "Fresh")) }
        await third.client.settled()
        await third.edit { s in s.spaces = s.spaces.filter { $0.id == Fx.id(801) } }
        await eventually([third], "replaced") { server.liveRecords("u2").keys.filter { $0.kind == .space }.count == 1 }
        await third.edit { s in s.spaces[0].name = "Fresh, renamed" }
        await eventually([third], "renamed") { server.liveRecords("u2")[Fx.key(.space, 801)]?["name"] == .string("Fresh, renamed") }
        server.pageLimit = 1
        await mac.client.start()
        await iphone.client.start()
        await eventually([mac, iphone, third], "caught up") {
            mac.host.records == third.host.records && iphone.host.records == third.host.records
        }
        #expect(mac.host.updates.contains { $0.report.createdSpaceID != nil } || iphone.host.updates.contains { $0.report.createdSpaceID != nil })
        #expect(server.liveRecords("u2").keys.filter { $0.kind == .space }.count == 1)
        #expect(mac.host.snapshot!.spaces.filter { $0.id != Fx.id(3) }.map(\.name) == ["Fresh, renamed"])
    }
}
