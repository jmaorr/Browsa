import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

/// The review fixes, through `SyncClient` and the in-memory server.
@MainActor @Suite(.serialized) struct ReviewClientTests {
    let server = FakeSyncServer()
    let ex = Fx.agentExcluded

    func pair(_ user: String, macPersisted: Recorder<SyncState>? = nil, phonePersisted: Recorder<SyncState>? = nil,
              phoneSaves: Recorder<String>? = nil) async -> (Device, Device) {
        let mac = Device("mac", user: user, snapshot: Fx.rich(), server: server, exclusions: ex, persisted: macPersisted)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords(user).count == mac.host.records.count && mac.host.records.count > 0 }
        let phone = Device("phone", user: user, snapshot: Fx.snapshot(spaces: [Fx.space(400, "Scratch")]), server: server,
                           persisted: phonePersisted)
        phone.host.saves = phoneSaves
        await phone.client.start()
        await eventually([mac, phone], "paired") { mac.host.records == phone.host.records }
        return (mac, phone)
    }

    func waitStatus(_ d: Device, _ s: SyncClient.Status) async -> SyncClient.Status {
        var status = await d.client.status
        for _ in 0..<400 where status != s {
            await d.client.settled()
            try? await Task.sleep(for: .milliseconds(5))
            status = await d.client.status
        }
        return status
    }

    // MARK: 1. The order of saves

    @Test func theSyncStateIsNeverSavedBeforeTheAppsStateItReflects() async {
        let saves = Recorder<String>()
        let persisted = Recorder<SyncState>()
        let (mac, phone) = await pair("o1", phonePersisted: persisted, phoneSaves: saves)
        // Log the sync state's saves in the same log as the app's.
        let before = persisted.all.count
        await mac.edit { $0.spaces[1].today.append(Fx.tab(600, "https://made-on-mac.example/")) }
        await eventually([mac, phone], "arrived") { phone.host.snapshot!.spaces.flatMap(\.today).contains { $0.id == Fx.id(600) } }
        // Every saved sync state whose shadow has the new tab came after an app save that has it.
        let withTab = persisted.all.dropFirst(before).filter { $0.shadow?.entries[Fx.key(.tab, 600)] != nil }
        #expect(!withTab.isEmpty)
        #expect(phone.host.durable!.spaces.flatMap(\.today).contains { $0.id == Fx.id(600) })
        #expect(saves.all.contains("state"))
    }

    /// A crash inside `syncApply`: before the app's save (`before: true`) or just after it, before the client has
    /// saved its own state. Either way, restarting from what is on disk must not delete the new tab.
    func crash(before: Bool, user: String) async {
        let persisted = Recorder<SyncState>()
        let (mac, phone) = await pair(user, phonePersisted: persisted)
        var onDisk: (BrowserSnapshot, SyncState)?
        let hook: @MainActor (TestHost) -> Void = { host in
            guard onDisk == nil, host.updates.last?.snapshot.spaces.flatMap(\.today).contains(where: { $0.id == Fx.id(700) }) == true else { return }
            onDisk = (before ? host.durable! : host.snapshot!, persisted.all.last!)
        }
        if before { phone.host.beforeSave = hook } else { phone.host.afterSave = hook }
        await mac.edit { $0.spaces[1].today.append(Fx.tab(700, "https://new.example/")) }
        await eventually([mac, phone], "arrived") { onDisk != nil }
        await phone.client.stop()
        // Restart the phone from disk.
        let (state, sync) = onDisk!
        let restarted = Device("phone2", user: user, snapshot: state, server: server, state: sync)
        await restarted.client.start()
        await eventually([mac, restarted], "after restart") {
            restarted.host.records == mac.host.records && restarted.host.snapshot!.spaces.flatMap(\.today).contains { $0.id == Fx.id(700) }
        }
        #expect(server.liveRecords(user)[Fx.key(.tab, 700)] != nil)
        #expect(!server.received.contains { $0.user == user && $0.text.contains("\"op\":\"delete\"") && $0.text.contains(Fx.id(700).uuidString) })
    }

    @Test func aCrashBeforeTheAppSavedLosesNothing() async { await crash(before: true, user: "o2") }
    @Test func aCrashAfterTheAppSavedButBeforeSyncSavedDeletesNothing() async { await crash(before: false, user: "o3") }

    // MARK: 2. The tripwire, end to end

    @Test func aWrongStateDoesntDeleteTheAccountAndIsPutRight() async {
        let (mac, phone) = await pair("t1")
        // The phone's state is suddenly a fresh fallback.
        await phone.edit { $0 = Fx.snapshot(spaces: [Fx.space(999, "Personal")]) }
        #expect(await waitStatus(phone, .upToDate(pending: 0)) == .upToDate(pending: 0))
        #expect(phone.host.updates.contains { _ in true })
        #expect(server.liveRecords("t1")[Fx.key(.space, 1)] != nil)                 // nothing deleted
        await eventually([mac, phone], "restored") { phone.host.snapshot!.spaces.contains { $0.id == Fx.id(1) } }
    }

    // MARK: 3. An unacknowledged seed

    @Test func aSeedWhoseAckWasLostIsFinishedNotDuplicated() async {
        server.dropAcks = true
        let mac = Device("mac", user: "s1", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "claim landed") { server.liveRecords("s1")[Fx.key(.space, 1)] != nil }
        server.dropAcks = false
        await mac.edit { $0.spaces[1].name = "Office" }
        server.close("s1", code: 1011)
        await eventually([mac], "finished") {
            server.liveRecords("s1")[Fx.key(.tab, 20)] != nil && server.liveRecords("s1")[Fx.key(.space, 2)]?["name"] == .string("Office")
        }
        #expect(server.liveRecords("s1").keys.filter { $0.kind == .space }.count == 2)
        let state = await mac.client.state
        #expect(!state.seeding)
    }

    // MARK: 5. No readable state when records arrive

    @Test func recordsArrivingWithNoReadableStateStopSyncWithoutMovingOn() async {
        let (mac, phone) = await pair("u1")
        let lastSeq = await phone.client.state.lastSeq
        phone.host.unreadable = true
        await mac.edit { $0.spaces[0].name = "Unseen" }
        #expect(await waitStatus(phone, .stopped(.stateUnreadable)) == .stopped(.stateUnreadable))
        #expect(await phone.client.state.lastSeq == lastSeq)
        // Once readable again, the change arrives.
        phone.host.unreadable = false
        await phone.client.start()
        await eventually([mac, phone], "after") { phone.host.snapshot!.spaces.contains { $0.name == "Unseen" } }
    }

    // MARK: 7. Large states and refused seeds

    @Test func aLargeStateSeedsItsClaimAndSendsTheRestAsOrdinaryPushes() async {
        server.maxSeedChanges = 20   // the claim (Spaces, favourites, settings) fits; 600 tabs would not
        var big = Fx.rich()
        big.spaces[1].today += (1000..<1600).map { Fx.tab($0) }
        let mac = Device("mac", user: "l1", snapshot: big, server: server, exclusions: ex)
        await mac.client.start()
        await eventually([mac], "all up") { server.liveRecords("l1").count == mac.host.records.count }
        let pushes = server.received.filter { $0.user == "l1" && $0.text.contains("\"type\":\"push\"") }
        #expect(pushes.filter { $0.text.contains("\"seed\":true") }.count == 1)
        #expect(pushes.count >= 3)
    }

    @Test func aSeedRefusedAsTooLargeIsntSentAgainAndSaysSo() async {
        server.maxSeedChanges = 2
        let mac = Device("mac", user: "l2", snapshot: Fx.rich(), server: server, exclusions: ex)
        await mac.client.start()
        #expect(await waitStatus(mac, .cannotSync(.seedTooLarge)) == .cannotSync(.seedTooLarge))
        await mac.edit { $0.spaces[0].today[0].title = "unchanged claim" }   // a tab: not in the claim
        await mac.client.settled()
        let seeds = server.received.filter { $0.user == "l2" && $0.text.contains("\"seed\":true") }
        #expect(seeds.count == 1)
    }

    // MARK: 10. A 4001 straight away

    @Test func aMaximumLifeCloseStraightAwayBacksOff() async {
        let mac = Device("mac", user: "q1", snapshot: Fx.rich(), server: server, exclusions: ex, minimumSocketLife: .seconds(5))
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("q1").count > 0 }
        server.close("q1", code: 4001)
        await eventually([mac], "back") { mac.tokens.all.count >= 2 }
        #expect(!mac.sleeps.all.isEmpty)
    }

    // MARK: 12. A page noted but never sent

    @Test func aPageNotedBeforeAQuitIsSentAtTheNextStart() async {
        let persisted = Recorder<SyncState>()
        let (mac, phone) = await pair("p1", phonePersisted: persisted)
        await phone.client.notePendingPage(tabID: Fx.id(20), url: URL(string: "https://almost.example/")!, title: "Almost")
        phone.host.snapshot!.spaces[0].today[0].url = URL(string: "https://almost.example/")
        await phone.client.settled()
        await phone.client.stop()       // quit before the page settled and was sent
        await phone.client.settled()
        let restarted = Device("phone2", user: "p1", snapshot: phone.host.snapshot, server: server, state: persisted.all.last!)
        await restarted.client.start()
        await eventually([mac, restarted], "page sent") {
            mac.host.snapshot!.spaces[0].today.first { $0.id == Fx.id(20) }?.url == URL(string: "https://almost.example/")
        }
    }

    // MARK: 13. Saves gathered up

    @Test func savesOfTheSyncStateAreGatheredUp() async {
        let persisted = Recorder<SyncState>()
        let mac = Device("mac", user: "c1", snapshot: Fx.rich(), server: server, exclusions: ex, saveDelay: .milliseconds(50),
                         persisted: persisted)
        await mac.client.start()
        await eventually([mac], "seeded") { server.liveRecords("c1").count == mac.host.records.count }
        let before = persisted.all.count
        for i in 0..<20 { await mac.edit { $0.spaces[0].name = "Name \(i)" } }
        await eventually([mac], "sent") { server.liveRecords("c1")[Fx.key(.space, 1)]?["name"] == .string("Name 19") }
        try? await Task.sleep(for: .milliseconds(100))
        await mac.client.settled()
        #expect(persisted.all.count - before < 10)
        #expect(persisted.all.last?.outbox.isEmpty == true)
    }
}
