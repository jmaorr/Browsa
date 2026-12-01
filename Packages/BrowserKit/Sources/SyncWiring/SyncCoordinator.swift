import Foundation
import Observation
import BrowserCore
import Suggest
import Sync

/// Runs Browsa Sync for one app: one per app process, however many windows.
///
/// It owns the `SyncClient` and starts it only while this device is signed in, stops it on sign-out, a lost
/// session, a deletion in progress or a deleted account, and makes a new one when a different account signs in.
/// It also feeds the status line, keeps backups before big changes, sends settled navigations, uploads history,
/// and holds back archiving until the client has caught up.
///
/// With no account it does nothing at all: `launch()` only starts watching the account. No file is read or
/// written, no timer runs and nothing touches the network until the account says signed in. The apps make one
/// only in a build that has an account configuration, so a Release build without one never has it.
@MainActor
@Observable
public final class SyncCoordinator {
    public struct Options: Sendable {
        /// How often history is uploaded while connected.
        public var historyInterval: Duration = .seconds(300)
        /// How long a tab's address must stay put before it's sent.
        public var settleDelay: Duration = .milliseconds(1500)
        /// The least time between two sends of one tab's address: a page that moves every couple of seconds is
        /// sent at most this often (its latest address).
        public var minimumSendGap: TimeInterval = 5
        /// How long Sign Out waits for waiting changes to go when asked to send them first.
        public var signOutWait: Duration = .seconds(10)
        public var clock: any Clock<Duration> = ContinuousClock()
        public init() {}
    }

    /// Makes the client for an account. The default makes a real `SyncClient`; the tests pass a fake.
    public typealias MakeClient = @MainActor (_ state: SyncState, _ host: any SyncHost, _ history: (any SyncHistoryHost)?,
                                              _ token: @escaping @Sendable () async throws -> String,
                                              _ persist: @escaping @Sendable (SyncState) -> Void) -> (any SyncClientDriving)?

    // What Settings shows.

    /// The client's status, or `.idle` when there's no client.
    public private(set) var status: SyncClient.Status = .idle
    /// A client is running for the signed-in account (started, not stopped or backgrounded).
    public private(set) var isRunning = false
    /// Told when a client starts running (true) and when it stops (false): the Mac sets up its wake and network
    /// watchers here and takes them down again, so they exist only while sync runs.
    @ObservationIgnored public var onRunningChanged: (@MainActor (Bool) -> Void)?
    /// Changes waiting to be sent, as the client last said.
    public private(set) var pendingChanges = 0
    /// Where the copies made before the first join are, once there are some.
    public private(set) var backupFolder: URL?
    /// What the server last refused, in words, if anything.
    public private(set) var rejections: [String] = []
    /// Sign Out is waiting for changes to be sent.
    public private(set) var isSendingBeforeSignOut = false

    /// Sign Out can offer to send waiting changes first: there are some, and the client is connected.
    public var canSendBeforeSignOut: Bool { pendingChanges > 0 && SyncStatusWording.isCaughtUp(status) }

    @ObservationIgnored private let account: any SyncAccountSource
    @ObservationIgnored private let host: any SyncWiringHost
    @ObservationIgnored private let history: (any SyncHistoryHost)?
    @ObservationIgnored private let files: SyncFiles
    @ObservationIgnored private let options: Options
    @ObservationIgnored private let makeClient: MakeClient

    @ObservationIgnored private var client: (any SyncClientDriving)?
    @ObservationIgnored private var clientAccountID: String?
    @ObservationIgnored private var gate: PersistGate?
    @ObservationIgnored private var adapter: HostAdapter?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var launched = false
    @ObservationIgnored private var inBackground = false
    @ObservationIgnored private var caughtUp = false
    @ObservationIgnored private var whenCaughtUpActions: [String: @MainActor () -> Void] = [:]
    @ObservationIgnored private var nextChangeIsBulk = false
    @ObservationIgnored private var lastAccountID: String?
    @ObservationIgnored private var signingOut = false
    /// This client started afresh because `state.json` once failed to load; the marker goes once it has joined.
    @ObservationIgnored private var joinAfterFailedLoad = false
    /// This client started from an empty sync state because of a failed load, so the fallback state is safe to
    /// show it (a first join deletes nothing).
    @ObservationIgnored private var startedFresh = false

    // Navigation sends.
    @ObservationIgnored private var pageSender = PageSender()
    /// When each tab's address was last sent, and a send waiting for the minimum gap.
    @ObservationIgnored private var lastSent: [UUID: Date] = [:]
    @ObservationIgnored private var gapWaits: [UUID: Task<Void, Never>] = [:]
    /// Tabs showing an address from another device whose load has finished: the user's next touch on the page
    /// makes it theirs again, so sites that move with the history API are sent once the user takes over.
    @ObservationIgnored private var remoteLoadsFinished: Set<UUID> = []
    /// Tabs whose remote address waits for their live page to load it: their old page finishing doesn't count.
    @ObservationIgnored private var awaitingRemoteLoad: Set<UUID> = []
    @ObservationIgnored private let settle: Debouncer<UUID>
    @ObservationIgnored private var settling: [UUID: WeakTab] = [:]

    public init(account: any SyncAccountSource, host: any SyncWiringHost, history: (any SyncHistoryHost)?,
                files: SyncFiles, options: Options = Options(), makeClient: MakeClient? = nil) {
        self.account = account
        self.host = host
        self.history = history
        self.files = files
        self.options = options
        self.settle = Debouncer(delay: options.settleDelay, clock: options.clock)
        self.makeClient = makeClient ?? { state, host, history, token, persist in
            guard let url = account.syncSocketURL else { return nil }
            return SyncClient(configuration: .init(url: url), transport: URLSessionSyncTransport(), state: state,
                              host: host, history: history, tokenProvider: token, persist: persist)
        }
    }

    // MARK: Lifecycle

    /// Call once at launch. Watches the account from now on, and starts sync if this device is signed in.
    public func launch() {
        guard !launched else { return }
        launched = true
        watchAccount()
        reconcile()
    }

    /// This device had an account at launch: archiving and anything else that must wait for the account's
    /// state should wait. Cheap: reads only the account's remembered state.
    public var hasAccount: Bool {
        if case .signedIn = account.syncAccountState { return true }
        return false
    }

    private func watchAccount() {
        withObservationTracking {
            _ = account.syncAccountState
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchAccount()
                self.reconcile()
            }
        }
    }

    /// Brings the client in line with the account.
    private func reconcile() {
        let state = account.syncAccountState
        switch state {
        case .signedIn(let id):
            lastAccountID = id
            if client != nil, clientAccountID != id {
                // Another account: the old client's last saves mustn't land on top of the new account's file.
                gate?.close()
                dropClient(stopping: true)
            }
            if client == nil, !createClient(for: id) { return }
            if !inBackground { startClient() }
        case .sessionLost:
            // The outbox is kept for when they sign in again.
            stopClient()
        case .choseSignOut:
            guard !signingOut else { return }
            // Signed out elsewhere than through `signOut(sendingFirst:)`: still a chosen sign-out.
            guard let client else { return releaseWaiting() }
            Task { await client.signOut() }
            dropClient(stopping: false)
            setStatus(.stopped(.signedOut))
        case .deletionPending(let id):
            forgetAccount(id)
            lastAccountID = id
        case .none:
            // From an account to none: it was deleted (or a finishing deletion was signed out of).
            if let id = lastAccountID { forgetAccount(id) } else { dropClient(stopping: true) }
            lastAccountID = nil
        case .unavailable:
            break
        }
    }

    private func setRunning(_ running: Bool) {
        guard running != isRunning else { return }
        isRunning = running
        onRunningChanged?(running)
    }

    @discardableResult
    private func createClient(for id: String) -> Bool {
        var state = files.loadState(for: id)
        // `state.json` failed to load in an earlier run and the fallback may have been saved over it since: what
        // sync last knew doesn't describe it. Join the account afresh (a first join keeps everything on both sides
        // and deletes nothing) rather than compare it with the shadow, which would read as everything deleted.
        joinAfterFailedLoad = files.stateNeedsJoin
        // Every client made in a run whose state failed to load starts afresh too (another account signing in
        // after the first join had already cleared the marker, say): the fallback is never compared with a shadow.
        startedFresh = joinAfterFailedLoad || host.syncStateLoadFailed
        if startedFresh { state = SyncState(accountID: id) }
        let gate = PersistGate()
        let file = files.syncFile, folder = files.folder
        let persist: @Sendable (SyncState) -> Void = { state in
            guard gate.isOpen else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? state.save(to: file)
        }
        let adapter = HostAdapter(coordinator: self)
        guard let client = makeClient(state, adapter, history, account.syncTokenProvider(), persist) else { return false }
        self.client = client
        self.clientAccountID = id
        self.gate = gate
        self.adapter = adapter
        if files.hasFirstJoinBackup { backupFolder = files.backupFolder }
        let updates = client.statusUpdates
        statusTask = Task { [weak self] in
            for await status in updates {
                guard let self, self.client === client else { return }
                self.statusChanged(status)
            }
        }
        return true
    }

    private func startClient() {
        guard let client, !isRunning else { return }
        setRunning(true)
        caughtUp = false
        // Replaces the account's "not connected in this build" line until the client reports.
        if status == .idle || status == .stopped(.stopped) { account.syncStatus = SyncStatusWording.text(for: .connecting) }
        host.syncAttach(self)
        Task { await client.start() }
        startHistoryTimer()
    }

    /// Stops the client but keeps it (and its outbox) for a later start.
    private func stopClient(tellingClient: Bool = true) {
        guard let client else { return }
        let wasRunning = isRunning
        setRunning(false)
        historyTask?.cancel()
        historyTask = nil
        host.syncAttach(nil)
        if wasRunning, tellingClient { Task { await client.stop() } }
        releaseWaiting()
    }

    /// Lets the client go (another account, sign-out, deletion).
    private func dropClient(stopping: Bool) {
        guard client != nil else { return releaseWaiting() }
        if stopping, let client, isRunning { Task { await client.stop() } }
        setRunning(false)
        historyTask?.cancel()
        historyTask = nil
        statusTask?.cancel()
        statusTask = nil
        host.syncAttach(nil)
        client = nil
        clientAccountID = nil
        adapter = nil
        pageSender = PageSender()
        remoteLoadsFinished = []
        awaitingRemoteLoad = []
        for task in gapWaits.values { task.cancel() }
        gapWaits = [:]
        lastSent = [:]
        for id in settling.keys { settle.cancel(id) }
        settling = [:]
        pendingChanges = 0
        releaseWaiting()
    }

    /// The account is gone or going (deleted, or its deletion is pending): the client forgets it (it stops and
    /// saves an empty state), then the file goes, and no save still waiting can bring it back. Nothing kept for
    /// that account is used again. The one place this happens.
    private func forgetAccount(_ id: String) {
        let client = clientAccountID == id ? self.client : nil
        let gate = self.gate
        self.gate = nil
        dropClient(stopping: false)
        let files = self.files
        Task {
            if let client {
                await client.forgetAccount()
                await client.settled()
            }
            gate?.close()
            files.forgetState(of: id)
        }
    }

    private func statusChanged(_ status: SyncClient.Status) {
        self.status = status
        pendingChanges = SyncStatusWording.pending(status)
        account.syncStatus = SyncStatusWording.text(for: status)
        // Whether it's caught up now: archiving waits again while offline or catching up, so it always works from
        // the account's current last-active times.
        caughtUp = SyncStatusWording.isCaughtUp(status)
        if caughtUp {
            if joinAfterFailedLoad {
                // Caught up after starting afresh: the join has completed and the state is trusted again.
                joinAfterFailedLoad = false
                files.stateJoined()
            }
            releaseWaiting()
        }
        switch status {
        case .stopped(.accountDeleted):
            // Deleted from another device: forget its sync state and sign out here. Everything else stays.
            if let id = clientAccountID { forgetAccount(id) }
            self.status = status
            Task { await account.signOutOfDeletedAccount() }
        case .stopped(let reason) where reason != .stopped:
            setRunning(false)
            historyTask?.cancel()
            releaseWaiting()
        default:
            break
        }
    }

    private func setStatus(_ status: SyncClient.Status) {
        self.status = status
        pendingChanges = SyncStatusWording.pending(status)
    }

    private func startHistoryTimer() {
        historyTask?.cancel()
        guard history != nil else { return }
        let clock = options.clock, interval = options.historyInterval
        historyTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: interval) } catch { return }
                guard let client = self?.client else { return }
                await client.uploadHistory()
            }
        }
    }

    // MARK: Going to the background, quitting, waking

    /// iOS is going to the background: send settled pages, upload history and disconnect (the client sends tabs'
    /// last-active times first and keeps the outbox). Returns once the client has handled all of it.
    public func enterBackground() async {
        inBackground = true
        guard let client, isRunning else { return }
        await flushPages()
        await client.uploadHistory()
        stopClient(tellingClient: false)
        await client.stop()
        await client.settled()
    }

    /// iOS is back in the foreground: connect and catch up.
    public func enterForeground() {
        inBackground = false
        reconcile()
    }

    /// A client exists for the signed-in account (running or not): quitting must stop it so its saves land.
    public var hasClient: Bool { client != nil }

    /// The Mac is quitting: the same as going to the background, so nothing waiting is lost. A client that isn't
    /// running is still stopped and waited for: sync's own saves are gathered up for half a second, and stopping
    /// saves at once. The app bounds the wait.
    public func prepareToQuit() async {
        if isRunning { return await enterBackground() }
        inBackground = true
        guard let client else { return }
        await client.stop()
        await client.settled()
    }

    /// After sleep or a network change: try to connect now rather than at the end of a backoff wait. Does nothing
    /// if sync isn't running or is already connected.
    public func nudge() {
        guard let client, isRunning else { return }
        Task { await client.start() }
    }

    /// Settings › Sync › Sync Now: connect if waiting, look for changes, upload history.
    public func syncNow() {
        guard let client, isRunning else { return }
        Task {
            await client.start()
            await client.localChanged(intendedBulkDelete: false)
            await client.uploadHistory()
        }
    }

    // MARK: Archiving

    /// Runs `action` once the client has caught up, so it works from the account's last-active times. With no
    /// account, or sync not running, runs it now. A later call with the same `key` replaces one still waiting.
    public func whenCaughtUp(_ key: String = "archive", _ action: @escaping @MainActor () -> Void) {
        guard isRunning, !caughtUp else { return action() }
        whenCaughtUpActions[key] = action
    }

    private func releaseWaiting() {
        guard !whenCaughtUpActions.isEmpty, caughtUp || !isRunning else { return }
        let actions = whenCaughtUpActions.values
        whenCaughtUpActions = [:]
        for action in actions { action() }
    }

    // MARK: Local changes

    /// The app wrote `state.json`. Called from the app's save path, not from each edit.
    public func localStateSaved() {
        guard let client, isRunning else { return }
        let bulk = nextChangeIsBulk
        nextChangeIsBulk = false
        Task { await client.localChanged(intendedBulkDelete: bulk) }
    }

    /// The user is deliberately removing a lot at once (Clear Archive, Clear History on the Mac, Clear Tabs,
    /// deleting a Space). The next save's changes are sent as meant, not taken for a damaged state.
    public func userRemovesManyAtOnce() {
        guard isRunning else { return }
        nextChangeIsBulk = true
    }

    // MARK: History

    /// The user cleared history (after the app cleared its store): the other devices clear theirs up to now.
    public func historyCleared() {
        guard let client else { return }
        Task { await client.clearHistory(at: .now) }
    }

    /// The user removed one page from history.
    public func historyEntryRemoved(url: URL) {
        guard let client else { return }
        let key = URLNormalizer.key(for: url)
        Task { await client.removeHistory(key: key, at: .now) }
    }

    // MARK: Signing out

    /// Signs out of Sync. With `sendingFirst`, waits (up to a few seconds) for waiting changes to go. Then the
    /// client drops what's still waiting and stops; everything on the device stays.
    public func signOut(sendingFirst: Bool) async {
        signingOut = true
        defer { signingOut = false }
        if sendingFirst, let client, isRunning {
            isSendingBeforeSignOut = true
            await flushPages()
            await client.localChanged(intendedBulkDelete: false)
            let step = Duration.milliseconds(200)
            var waited = Duration.zero
            while waited < options.signOutWait {
                waited += step
                await client.settled()
                let status = await client.status
                if SyncStatusWording.pending(status) == 0, SyncStatusWording.isCaughtUp(status) { break }
                try? await options.clock.sleep(for: step)
            }
            isSendingBeforeSignOut = false
        }
        if let client {
            await client.signOut()
            await client.settled()
        }
        dropClient(stopping: false)
        setStatus(.stopped(.signedOut))
        await account.signOutOfAccount()
    }

    // MARK: Applying (through HostAdapter)

    /// Applies an update from the client, at once: backups first, then the host applies it in place and acts on
    /// it. Synchronous, so nothing slips in between.
    fileprivate func applyNow(_ update: SnapshotUpdate) {
        if update.isFirstJoin { backupFolder = files.saveBeforeFirstJoin() }
        if update.isLargeDelete { files.saveBeforeLargeDelete() }
        let result = host.syncApplyNow(update)
        // Loads caused by these addresses aren't sent back.
        awaitingRemoteLoad.formUnion(result.deferredPages.keys)
        for id in result.remotePageTabIDs {
            pageSender.noteRemotePage(tabID: id)
            remoteLoadsFinished.remove(id)
            settle.cancel(id)
            settling[id] = nil
        }
        for id in result.removedTabIDs {
            pageSender.forget(tabID: id)
            settle.cancel(id)
            settling[id] = nil
        }
        if !result.remotePageTabIDs.isEmpty { host.syncShowRemotePages(result.remotePageTabIDs) }
        rejections = update.rejections.map { $0.message ?? $0.reason }
    }

    fileprivate func saveAfterApply() async -> Bool {
        await host.syncSaveNow()
    }

    /// The host's state, except after a failed load for a client that didn't start afresh: then nothing (the
    /// fallback would read as everything deleted). A client that started afresh first-joins, which deletes nothing.
    fileprivate var hostSnapshot: BrowserSnapshot? {
        if host.syncStateLoadFailed, !startedFresh { return nil }
        return host.syncSnapshot()
    }
    fileprivate var hostExclusions: SyncExclusions { host.syncExclusions }

    // MARK: Pages

    private func settled(_ id: UUID) {
        guard let tab = settling[id]?.tab else { settling[id] = nil; return }
        // At most one send per tab every `minimumSendGap`: wait out the rest, then send the latest address.
        if let last = lastSent[id] {
            let wait = options.minimumSendGap - Date.now.timeIntervalSince(last)
            if wait > 0 {
                gapWaits[id]?.cancel()
                gapWaits[id] = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
                    guard !Task.isCancelled else { return }
                    self?.gapWaits[id] = nil
                    self?.settled(id)
                }
                return
            }
        }
        settling[id] = nil
        send(tab)
    }

    private func send(_ tab: BrowserTab) {
        guard let client, let url = tab.url, pageSender.shouldSend(tabID: tab.id, userInitiated: true) else { return }
        let id = tab.id, title = tab.title
        lastSent[id] = .now
        Task { await client.sendPage(tabID: id, url: url, title: title) }
    }

    /// Sends every address still waiting to settle (going to the background, quitting, signing out), in order
    /// before whatever comes next.
    private func flushPages() async {
        let waiting = settling
        settling = [:]
        for (id, box) in waiting {
            settle.cancel(id)
            gapWaits.removeValue(forKey: id)?.cancel()
            guard let client, let tab = box.tab, let url = tab.url,
                  pageSender.shouldSend(tabID: id, userInitiated: true) else { continue }
            await client.sendPage(tabID: id, url: url, title: tab.title)
        }
    }
}

// MARK: - Pages

extension SyncCoordinator: PageActivityObserver {
    public func userStartedNavigation(tabID: UUID) {
        pageSender.userNavigated(tabID: tabID)
        awaitingRemoteLoad.remove(tabID)
    }

    public func remoteLoadStarted(tabID: UUID) {
        awaitingRemoteLoad.remove(tabID)
    }

    public func pageFinishedLoading(tabID: UUID) {
        // Only the remote load finishing counts, not the old page finishing while the new address waits.
        guard isRunning, pageSender.isShowingRemotePage(tabID: tabID), !awaitingRemoteLoad.contains(tabID) else { return }
        remoteLoadsFinished.insert(tabID)
    }

    public func userInteracted(tabID: UUID) {
        guard !remoteLoadsFinished.isEmpty, remoteLoadsFinished.remove(tabID) != nil else { return }
        pageSender.userNavigated(tabID: tabID)
    }

    public func pageAddressChanged(tab: BrowserTab) {
        guard let client, isRunning, !tab.isPrivate, let url = tab.url else { return }
        if !pageSender.isShowingRemotePage(tabID: tab.id) {
            // Saved by the client, so a page that settles after the app quits is still sent next time.
            let id = tab.id, title = tab.title
            Task { await client.notePendingPage(tabID: id, url: url, title: title) }
        }
        settling[tab.id] = WeakTab(tab: tab)
        let id = tab.id
        settle.call(id) { [weak self] in self?.settled(id) }
    }

    public func tabClosed(tabID: UUID) {
        pageSender.forget(tabID: tabID)
        settle.cancel(tabID)
        settling[tabID] = nil
        gapWaits.removeValue(forKey: tabID)?.cancel()
        lastSent[tabID] = nil
        remoteLoadsFinished.remove(tabID)
        awaitingRemoteLoad.remove(tabID)
    }
}

private struct WeakTab {
    weak var tab: BrowserTab?
}

/// The `SyncHost` the client holds. Passes everything to the coordinator, which owns the order: backups, apply,
/// note remote pages, then save.
@MainActor
final class HostAdapter: SyncHost {
    private weak var coordinator: SyncCoordinator?

    init(coordinator: SyncCoordinator) { self.coordinator = coordinator }

    func syncSnapshot() -> BrowserSnapshot? { coordinator?.hostSnapshot }

    var syncExclusions: SyncExclusions { coordinator?.hostExclusions ?? SyncExclusions() }

    func syncApply(_ update: SnapshotUpdate) async {
        _ = await syncApplyAndSave(update)
    }

    /// False when `state.json` couldn't be saved: the client then keeps nothing of the change and stops.
    func syncApplyAndSave(_ update: SnapshotUpdate) async -> Bool {
        guard let coordinator else { return false }
        // At once, before any waiting.
        coordinator.applyNow(update)
        return await coordinator.saveAfterApply()
    }
}
