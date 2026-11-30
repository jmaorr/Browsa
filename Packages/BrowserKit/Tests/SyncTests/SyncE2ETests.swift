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

    func device(_ snapshot: BrowserSnapshot, exclusions: SyncExclusions = SyncExclusions(), state: SyncState? = nil) throws -> Device {
        let signed = try token(sub: user)
        return Device("e2e", user: user, snapshot: snapshot, server: FakeSyncServer(), state: state, exclusions: exclusions,
                      transport: URLSessionSyncTransport(), url: URL(string: env["SYNC_E2E_URL"]!)!,
                      token: { signed }, log: { print("[\(snapshot.spaces.first?.name ?? "")] \($0)") })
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

        // Deleting every Space: the server refuses the last delete ("last_space") and the Mac gets that Space back.
        await mac.edit { s in s.spaces.removeAll { $0.id != Fx.id(3) } }
        await waitFor([mac, phone], "last space") {
            mac.host.records == phone.host.records && mac.host.updates.contains { $0.rejections.contains { $0.reason == "last_space" } }
                && phone.host.snapshot!.spaces.count == 1
        }
        #expect(mac.host.snapshot!.spaces.filter { $0.id != Fx.id(3) }.count == 1)

        // History goes up from the Mac and down to the phone.
        let url = URL(string: "https://read.example/story")!
        await mac.history.recordVisit(url: url, title: "Story", source: .typed, at: Date(timeIntervalSince1970: 1_764_000_000))
        await mac.client.uploadHistory()
        await waitFor([mac, phone], "history") { await phone.history.syncRows().first?.visitCount == 1 }

        await phone.client.stop()
        await mac.client.stop()
    }
}
