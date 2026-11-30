import Foundation
import Security
import Testing
import BrowserCore
@testable import Sync

/// Two `SyncClient`s over the real `URLSessionSyncTransport` against the real server under `wrangler dev`.
/// Runs only from `Tests/SyncE2E/run.sh`, which starts the server with a throwaway signing key and sets these:
/// SYNC_E2E_URL (ws://127.0.0.1:port/v1/sync), SYNC_E2E_KEY (PKCS#1 PEM path), SYNC_E2E_ISSUER.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SYNC_E2E_URL"] != nil))
struct SyncE2ETests {
    let env = ProcessInfo.processInfo.environment
    let ex = Fx.agentExcluded
    let user = "user_e2e_\(UUID().uuidString.prefix(8))"

    /// An RS256 token for `sub`, like a Clerk session token, signed with the test key.
    func token(sub: String) throws -> String {
        let pem = try String(contentsOfFile: env["SYNC_E2E_KEY"]!, encoding: .utf8)
        let base64 = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        let der = Data(base64Encoded: base64)!
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, [kSecAttrKeyType: kSecAttrKeyTypeRSA,
                                                              kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary, &error) else {
            throw error!.takeRetainedValue()
        }
        func b64(_ d: Data) -> String {
            d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let now = Int(Date().timeIntervalSince1970)
        let header = b64(try JSONSerialization.data(withJSONObject: ["alg": "RS256", "kid": "e2e", "typ": "JWT"]))
        let claims = b64(try JSONSerialization.data(withJSONObject: [
            "sub": sub, "iss": env["SYNC_E2E_ISSUER"]!, "iat": now - 5, "nbf": now - 5, "exp": now + 60, "sid": "sess_e2e",
        ]))
        let input = Data("\(header).\(claims)".utf8)
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, input as CFData, &error) else {
            throw error!.takeRetainedValue()
        }
        return "\(header).\(claims).\(b64(signature as Data))"
    }

    func device(_ snapshot: BrowserSnapshot, exclusions: SyncExclusions = SyncExclusions(), state: SyncState? = nil,
                logs: Recorder<String> = Recorder(), limited: Bool = false) throws -> Device {
        let signed = try token(sub: user)
        let name = snapshot.spaces.first?.name ?? ""
        return Device("e2e", user: user, snapshot: snapshot, server: FakeSyncServer(), state: state, exclusions: exclusions,
                      transport: URLSessionSyncTransport(), url: URL(string: env[limited ? "SYNC_E2E_LIMITED_URL" : "SYNC_E2E_URL"]!)!,
                      token: { signed }, log: { logs.add($0); print("[\(name)] \($0)") })
    }

    /// Waits until the client reports this status.
    func waitForStatus(_ device: Device, _ status: SyncClient.Status, seconds: Double = 10) async {
        await waitFor([device], "status \(status)", seconds: seconds) { await device.client.status == status }
    }

    /// A Mac that has seeded `Fx.rich()` for this test's user.
    func seededMac(logs: Recorder<String> = Recorder(), limited: Bool = false) async throws -> Device {
        let mac = try device(Fx.rich(), exclusions: ex, logs: logs, limited: limited)
        await mac.client.start()
        await waitFor([mac], "mac seeded") {
            let state = await mac.client.state
            return await mac.client.status == .upToDate(pending: 0) && state.shadow != nil && !state.seeding
        }
        return mac
    }

    func waitFor(_ devices: [Device], _ what: String, seconds: Double = 10, _ condition: @MainActor () async -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            for d in devices { await d.client.settled() }
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
        var states: [String] = []
        for d in devices {
            let st = await d.client.state
            states.append("\(await d.client.status) outbox=\(st.outbox.count) seeding=\(st.seeding) shadow=\(st.shadow?.entries.count ?? -1) lastSeq=\(st.lastSeq)")
        }
        Issue.record("timed out waiting: \(what): \(states)")
    }

    @Test func seedJoinEditDeleteReorderAndReconnect() async throws {
        // Seed from the Mac.
        let mac = try device(Fx.rich(), exclusions: ex)
        await mac.client.start()
        await waitFor([mac], "mac seeded") {
            let state = await mac.client.state
            return await mac.client.status == .upToDate(pending: 0) && state.shadow != nil && !state.seeding
        }

        // The phone joins with its own data and both converge.
        let phone = try device(Fx.snapshot(spaces: [Fx.space(300, "home", today: [Fx.tab(301, "https://phone.example/")]),
                                                    Fx.space(302, "Travel")]))
        await phone.client.start()
        await waitFor([mac, phone], "joined") {
            mac.host.records == phone.host.records && mac.host.snapshot!.spaces.contains { $0.name == "Travel" }
        }
        #expect(phone.host.snapshot!.spaces.map(\.name) == ["Home", "Work", "Travel"])

        // Concurrent edits.
        await mac.edit { $0.spaces[0].name = "House" }
        await phone.edit { $0.spaces[1].today.append(Fx.tab(500, "https://new.example/")) }
        await waitFor([mac, phone], "edits") {
            mac.host.records == phone.host.records && phone.host.snapshot!.spaces[0].name == "House"
                && mac.host.snapshot!.spaces[1].today.contains { $0.id == Fx.id(500) }
        }

        // A delete and a reorder.
        await phone.edit { $0.spaces[0].today.removeAll { $0.id == Fx.id(20) } }
        await mac.edit { s in
            let first = s.spaces[1].today.removeFirst()
            s.spaces[1].today.append(first)
        }
        await waitFor([mac, phone], "delete and reorder") {
            mac.host.records == phone.host.records && !mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(20) }
                && phone.host.snapshot!.spaces[1].today.last?.id == Fx.id(30)
        }

        // A page from the phone: the tab navigates there (as the app would), then the settled page is sent.
        if let i = phone.host.snapshot!.spaces[0].today.firstIndex(where: { $0.id == Fx.id(23) }) {
            phone.host.snapshot!.spaces[0].today[i].url = URL(string: "https://next.example/")
            phone.host.snapshot!.spaces[0].today[i].title = "Next"
        }
        await phone.client.sendPage(tabID: Fx.id(23), url: URL(string: "https://next.example/")!, title: "Next")
        await waitFor([mac, phone], "page") {
            mac.host.snapshot!.spaces[0].today.first { $0.id == Fx.id(23) }?.url?.host() == "next.example"
        }

        // The phone goes away and comes back; edits made meanwhile on both sides arrive.
        await phone.client.stop()
        await mac.edit { $0.spaces[1].name = "Office" }
        await phone.edit { $0.spaces[0].today.append(Fx.tab(600, "https://offline.example/")) }
        await phone.client.start()
        await waitFor([mac, phone], "reconnect") {
            mac.host.records == phone.host.records && phone.host.snapshot!.spaces[1].name == "Office"
                && mac.host.snapshot!.spaces[0].today.contains { $0.id == Fx.id(600) }
        }

        // Deleting every Space at once looks like a wrong state, not an edit: nothing is sent, and the Mac
        // fetches the account again and gets its Spaces back.
        await mac.edit { s in s.spaces.removeAll { $0.id != Fx.id(3) } }
        await waitFor([mac, phone], "put right") {
            mac.host.records == phone.host.records && mac.host.snapshot!.spaces.filter { $0.id != Fx.id(3) }.count == 3
        }
        #expect(phone.host.snapshot!.spaces.count == 3)

        // History goes up from the Mac and down to the phone.
        let url = URL(string: "https://read.example/story")!
        await mac.history.recordVisit(url: url, title: "Story", source: .typed, at: Date(timeIntervalSince1970: 1_764_000_000))
        await mac.client.uploadHistory()
        await waitFor([mac, phone], "history") { await phone.history.syncRows().first?.visitCount == 1 }

        await phone.client.stop()
        await mac.client.stop()
    }

    // MARK: The final protocol against the real server

    @Test func bigChangesAreRateLimitedAndAcksAndChangesComeInParts() async throws {
        let logs = Recorder<String>()
        let mac = try await seededMac(logs: logs)
        let phone = try device(Fx.snapshot(spaces: [Fx.space(300, "Phone")]))
        await phone.client.start()
        await waitFor([mac, phone], "joined") { mac.host.records == phone.host.records }

        // 2,101 creates: four pushes of 500 empty the 2,000-change bucket, so the fifth waits as the server asks.
        let big = Fx.space(900, "Big", today: (10_000..<12_100).map { Fx.tab($0) })
        await mac.edit { $0.spaces.append(big) }
        await waitFor([mac, phone], "2,100 tabs", seconds: 60) {
            phone.host.snapshot!.spaces.first { $0.id == Fx.id(900) }?.today.count == 2_100 && mac.host.records == phone.host.records
        }
        #expect(logs.all.contains { $0.contains("rate limited") })

        // Deleting the Space deletes 2,100 tabs: the ack and the phone's changes arrive in parts.
        await mac.edit { s in s.spaces.removeAll { $0.id == Fx.id(900) } }
        await waitFor([mac, phone], "big space gone", seconds: 60) {
            !phone.host.snapshot!.spaces.contains { $0.id == Fx.id(900) } && mac.host.records == phone.host.records
        }
        #expect(phone.host.updates.contains { $0.isLargeDelete })
        await waitForStatus(mac, .upToDate(pending: 0))
        await mac.client.stop()
        await phone.client.stop()
    }

    @Test func aPlainSetForSomethingTheServerNeverHadIsDropped() async throws {
        let mac = try await seededMac()
        await mac.client.stop()
        await waitForStatus(mac, .stopped(.stopped))
        // A device with a stale idea: a plain edit to a tab the server has never seen.
        var state = await mac.client.state
        state.outbox.append(OutboxEntry(payload: .record(.set(Fx.key(.tab, 4242), ["customTitle": .string("Ghost")])), baseSeq: 3))
        let stale = try device(mac.host.snapshot!, exclusions: ex, state: state)
        await stale.client.start()
        await waitFor([stale], "refused") {
            stale.host.updates.contains { $0.rejections.contains { $0.reason == "unknown_record" } }
        }
        await waitForStatus(stale, .upToDate(pending: 0))
        await stale.client.stop()
    }

    @Test func theOldestOfTooManySocketsIsReplacedAndReconnects() async throws {
        let logs = Recorder<String>()
        let mac = try await seededMac(logs: logs)
        // 32 more sockets for the same user: the Mac's, the oldest, is closed with 4004.
        let transport = URLSessionSyncTransport()
        var extra: [any SyncSocket] = []
        for _ in 0..<32 {
            let socket = try await transport.connect(url: URL(string: env["SYNC_E2E_URL"]!)!,
                                                     headers: ["Authorization": "Bearer \(try token(sub: user))"])
            try await socket.send(#"{"type":"hello","protocol":1,"lastSeq":0,"epoch":null}"#)
            _ = try await socket.receive()   // welcome: the socket is open
            extra.append(socket)
        }
        await waitFor([mac], "replaced", seconds: 20) { logs.all.contains { $0.contains("replaced by a newer connection") } }
        for socket in extra { socket.close(code: 1000) }
        await mac.edit { $0.spaces[0].name = "After 4004" }
        await waitFor([mac], "back", seconds: 20) {
            await mac.client.status == .upToDate(pending: 0) && mac.host.snapshot!.spaces[0].name == "After 4004"
        }
        await mac.client.stop()
    }

    @Test func handshakeAnswersAndAccountDeletion() async throws {
        let transport = URLSessionSyncTransport()
        let url = URL(string: env["SYNC_E2E_URL"]!)!
        // A bad token: 401 at the handshake.
        await #expect(throws: SyncConnectError.http(status: 401)) {
            let socket = try await transport.connect(url: url, headers: ["Authorization": "Bearer not-a-token"])
            _ = try await socket.receive()
        }

        // Deleting the account closes the open socket with 4003; the client stops for good.
        let mac = try await seededMac()
        var request = URLRequest(url: URL(string: env["SYNC_E2E_HTTP"]! + "/v1/account")!)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(try token(sub: user))", forHTTPHeaderField: "Authorization")
        let (body, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200, "\(String(decoding: body, as: UTF8.self))")
        await waitForStatus(mac, .stopped(.accountDeleted))

        // After that the handshake answers 410.
        await #expect(throws: SyncConnectError.http(status: 410)) {
            let socket = try await transport.connect(url: url, headers: ["Authorization": "Bearer \(try token(sub: user))"])
            _ = try await socket.receive()
        }
        let again = try device(Fx.rich(), exclusions: ex)
        await again.client.start()
        await waitForStatus(again, .stopped(.accountDeleted))
    }

    @Test func resyncAfterAnEpochChangeOrBeingAheadRejoins() async throws {
        let mac = try await seededMac()
        let phone = try device(Fx.snapshot(spaces: [Fx.space(300, "Phone")]))
        await phone.client.start()
        await waitFor([mac, phone], "joined") { mac.host.records == phone.host.records }
        await phone.client.stop()
        await waitForStatus(phone, .stopped(.stopped))
        await mac.edit { $0.spaces[0].today.removeAll { $0.id == Fx.id(21) } }
        await waitForStatus(mac, .upToDate(pending: 0))

        // The phone thinks the storage is another one (epoch_changed): it rejoins by id and drops the deleted tab.
        var state = await phone.client.state
        state.epoch = "another-epoch"
        let epochPhone = try device(phone.host.snapshot!, state: state)
        await epochPhone.client.start()
        await waitFor([mac, epochPhone], "epoch_changed") { mac.host.records == epochPhone.host.records }
        #expect(!epochPhone.host.snapshot!.spaces.flatMap(\.today).contains { $0.id == Fx.id(21) })

        // A device ahead of the server (ahead_of_server) does the same.
        var ahead = await phone.client.state
        ahead.lastSeq = 1_000_000
        let aheadPhone = try device(phone.host.snapshot!, state: ahead)
        await aheadPhone.client.start()
        await waitFor([mac, aheadPhone], "ahead_of_server") { mac.host.records == aheadPhone.host.records }
        for d in [mac, epochPhone, aheadPhone] { await d.client.stop() }
    }

    // MARK: Folders, limits and the status probe (second review)

    @Test func aFolderMovedBetweenSpacesAndAFolderDeletedWithItsTabs() async throws {
        let mac = try await seededMac()
        let phone = try device(Fx.snapshot(spaces: [Fx.space(300, "Phone")]))
        await phone.client.start()
        await waitFor([mac, phone], "joined") { mac.host.records == phone.host.records }

        // Folder "Work" (50, holding tab 11 and folder 51 with tab 12) moves from Home to the Work Space.
        await mac.edit { s in
            let moving = s.spaces[0].pinned.filter { [Fx.id(11), Fx.id(12)].contains($0.id) }
            s.spaces[0].pinned.removeAll { [Fx.id(11), Fx.id(12)].contains($0.id) }
            s.spaces[0].pinnedLayout = PinnedOutline.removing(Fx.id(50), from: s.spaces[0].pinnedLayout!).0
            let folder = PinnedOutline.node(Fx.id(50), in: Fx.rich().spaces[0].pinnedLayout!)!
            s.spaces[1].pinned = moving
            s.spaces[1].pinnedLayout = [folder]
        }
        await waitFor([mac, phone], "folder moved") {
            mac.host.records == phone.host.records
                && PinnedOutline.path(of: Fx.id(12), in: phone.host.snapshot!.spaces.first { $0.id == Fx.id(2) }?.pinnedLayout ?? []) == [Fx.id(50), Fx.id(51)]
        }

        // The phone removes folder 51; tab 12 stays, one level up.
        await phone.edit { s in
            let i = s.spaces.firstIndex { $0.id == Fx.id(2) }!
            s.spaces[i].pinnedLayout = PinnedOutline.dissolving(Fx.id(51), in: s.spaces[i].pinnedLayout!)
        }
        await waitFor([mac, phone], "folder deleted") {
            mac.host.records == phone.host.records
                && PinnedOutline.path(of: Fx.id(12), in: mac.host.snapshot!.spaces[1].pinnedLayout ?? []) == [Fx.id(50)]
        }
        // And deleting folder 50 with its tabs takes them too.
        await mac.edit { s in
            s.spaces[1].pinned.removeAll()
            s.spaces[1].pinnedLayout = nil
        }
        await waitFor([mac, phone], "folder and tabs gone") {
            mac.host.records == phone.host.records && phone.host.snapshot!.spaces.first { $0.id == Fx.id(2) }?.pinned.isEmpty == true
        }
        await mac.client.stop()
        await phone.client.stop()
    }

    @Test func aStorageLimitAndASmallRateBudgetOnALimitedServer() async throws {
        let logs = Recorder<String>()
        let mac = try await seededMac(logs: logs, limited: true)
        // The limited server allows 30 tabs and 20 changes in a burst, refilled at 40 a second.
        await mac.edit { $0.spaces[1].today += (2000..<2040).map { Fx.tab($0) } }
        await waitFor([mac], "storage full", seconds: 20) {
            if case .storageFull = await mac.client.status { return true } else { return false }
        }
        #expect(logs.all.contains { $0.contains("rate limited") })
        #expect(mac.host.updates.contains { $0.rejections.contains { $0.reason == "quota" } })
        // What the server refused stays on the Mac.
        #expect(mac.host.snapshot!.spaces[1].today.count == 41)
        await mac.client.stop()
    }

    @Test func theHandshakeStatusCanBeReadWithAPlainRequestToo() async throws {
        var request = URLRequest(url: URL(string: env["SYNC_E2E_URL"]!)!)
        request.setValue("Bearer not-a-token", forHTTPHeaderField: "Authorization")
        let socket = URLSessionSyncSocket(task: URLSession.shared.webSocketTask(with: request), request: request,
                                          probeSession: URLSession(configuration: .ephemeral))
        #expect(await socket.probe() == 401)
    }

    @Test func theServerRefusesDeletingTheLastSpaceAndItComesBack() async throws {
        let mac = try await seededMac()
        await mac.client.stop()
        await waitForStatus(mac, .stopped(.stopped))
        // Deletes of both Spaces, as a stale device might have queued them (change detection would refuse it).
        var state = await mac.client.state
        state.outbox.append(OutboxEntry(payload: .record(.delete(Fx.key(.space, 2))), baseSeq: 1))
        state.outbox.append(OutboxEntry(payload: .record(.delete(Fx.key(.space, 1))), baseSeq: 1))
        var local = mac.host.snapshot!
        local.spaces.removeAll { $0.id == Fx.id(2) }
        let stale = try device(local, exclusions: ex, state: state)
        await stale.client.start()
        await waitFor([stale], "refused and back") {
            stale.host.updates.contains { $0.rejections.contains { $0.reason == "last_space" } }
                && stale.host.snapshot!.spaces.contains { $0.id == Fx.id(1) }
        }
        await stale.client.stop()
    }
}
