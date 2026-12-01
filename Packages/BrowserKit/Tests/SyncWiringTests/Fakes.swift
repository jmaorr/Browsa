import Foundation
import Observation
import BrowserCore
@testable import Sync
@testable import SyncWiring

/// The account, as the coordinator sees it.
@MainActor
@Observable
final class FakeAccount: SyncAccountSource {
    var syncAccountState: SyncAccountState
    var syncStatus = "untouched"
    var syncSocketURL: URL? = URL(string: "wss://sync.invalid/v1/sync")
    @ObservationIgnored var signOuts = 0
    @ObservationIgnored var deletedSignOuts = 0

    var minimumSendGap: TimeInterval = 0

    convenience init(_ state: SyncAccountState, minimumSendGap: TimeInterval) {
        self.init(state)
        self.minimumSendGap = minimumSendGap
    }

    init(_ state: SyncAccountState) { syncAccountState = state }

    func syncTokenProvider() -> @Sendable () async throws -> String { { "token" } }

    func signOutOfAccount() async {
        signOuts += 1
        syncAccountState = .choseSignOut
    }

    func signOutOfDeletedAccount() async {
        signOuts += 1
        deletedSignOuts += 1
        syncAccountState = .none
    }
}

/// The app's state owner. Records what the coordinator asks of it, in order.
@MainActor
final class FakeHost: SyncWiringHost {
    var snapshot: BrowserSnapshot? = BrowserSnapshot(spaces: [], selectedSpaceID: nil, favorites: [], archive: [],
                                                     settings: nil, saved: nil)
    var events: [String] = []
    var attached: SyncCoordinator?
    var result = SnapshotMerge.Result()
    var shownRemote: Set<UUID> = []
    /// Called during the apply, to look at the disk at that moment.
    var onApply: () -> Void = {}

    func syncSnapshot() -> BrowserSnapshot? { snapshot }
    var syncExclusions: SyncExclusions { SyncExclusions() }

    func syncApplyNow(_ update: SnapshotUpdate) -> SnapshotMerge.Result {
        events.append("apply")
        onApply()
        return result
    }

    func syncShowRemotePages(_ tabIDs: Set<UUID>) {
        events.append("showRemote")
        shownRemote.formUnion(tabIDs)
    }

    var saveSucceeds = true
    var stateLoadFailed = false
    var syncStateLoadFailed: Bool { stateLoadFailed }

    func syncSaveNow() async -> Bool {
        events.append("save")
        return saveSucceeds
    }

    func syncAttach(_ coordinator: SyncCoordinator?) {
        attached = coordinator
        events.append(coordinator == nil ? "detach" : "attach")
    }
}

/// The sync client. Records every call.
actor FakeClient: SyncClientDriving {
    nonisolated let statusUpdates: AsyncStream<SyncClient.Status>
    private let continuation: AsyncStream<SyncClient.Status>.Continuation
    let state: SyncState
    nonisolated let host: any SyncHost
    let persist: @Sendable (SyncState) -> Void
    var status: SyncClient.Status = .idle
    var calls: [String] = []

    init(state: SyncState, host: any SyncHost, persist: @escaping @Sendable (SyncState) -> Void) {
        self.state = state
        self.host = host
        self.persist = persist
        (statusUpdates, continuation) = AsyncStream.makeStream(of: SyncClient.Status.self)
    }

    func push(_ status: SyncClient.Status) {
        self.status = status
        continuation.yield(status)
    }

    func start() { calls.append("start") }
    func stop() { calls.append("stop") }
    func signOut() { calls.append("signOut") }
    func localChanged(intendedBulkDelete: Bool) { calls.append(intendedBulkDelete ? "localChanged(bulk)" : "localChanged") }
    func forgetAccount() { calls.append("forgetAccount") }
    func notePendingPage(tabID: UUID, url: URL, title: String) { calls.append("notePending \(url.absoluteString)") }
    func sendPage(tabID: UUID, url: URL, title: String) { calls.append("sendPage \(url.absoluteString)") }
    func uploadHistory() { calls.append("uploadHistory") }
    func clearHistory(at time: Date) { calls.append("clearHistory") }
    func removeHistory(key: String, at time: Date) { calls.append("removeHistory \(key)") }
    func settled() async {}
}

/// A coordinator over a temporary `Browser` folder, with the fakes.
@MainActor
final class Harness {
    let folder: URL
    let files: SyncFiles
    let account: FakeAccount
    let host = FakeHost()
    var clients: [FakeClient] = []
    lazy var coordinator: SyncCoordinator = {
        var options = SyncCoordinator.Options()
        options.settleDelay = .milliseconds(30)
        options.historyInterval = .seconds(3600)
        options.signOutWait = .milliseconds(400)
        options.minimumSendGap = minimumSendGap
        return SyncCoordinator(account: account, host: host, history: nil, files: files, options: options) { [unowned self] state, host, _, _, persist in
            let client = FakeClient(state: state, host: host, persist: persist)
            self.clients.append(client)
            return client
        }
    }()

    var minimumSendGap: TimeInterval = 0

    convenience init(_ state: SyncAccountState, minimumSendGap: TimeInterval) {
        self.init(state)
        self.minimumSendGap = minimumSendGap
    }

    init(_ state: SyncAccountState) {
        folder = FileManager.default.temporaryDirectory.appending(path: "SyncWiringTests-\(UUID().uuidString)/Browser")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        files = SyncFiles(folder: folder)
        account = FakeAccount(state)
    }

    var client: FakeClient? { clients.last }

    func calls(_ client: FakeClient? = nil) async -> [String] {
        await settle()
        return await (client ?? self.client)?.calls ?? []
    }

    func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    func folderContents() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func backupContents() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: files.backupFolder.path)) ?? []).sorted()
    }
}
