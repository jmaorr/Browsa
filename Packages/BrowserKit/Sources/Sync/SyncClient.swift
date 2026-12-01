import Foundation
import BrowserCore

/// The app's side of sync: the state owner (`BrowserState` on iOS, `Library` on the Mac), on the main actor.
/// Applying remote changes goes through it like any local edit; sync never writes `state.json` itself.
@MainActor
public protocol SyncHost: AnyObject, Sendable {
    /// The current state, or nil if it couldn't be read. Never a fresh fallback state: sync would read that as
    /// "everything was deleted" (it refuses a mass delete anyway, but don't rely on that).
    func syncSnapshot() -> BrowserSnapshot?

    /// Apply this to the live state, then save `state.json` durably, and only then return.
    ///
    /// The order on disk matters. The client saves its shadow and `lastSeq` only after this returns, so the app's
    /// state is always written first. If the app dies in between, the next start sees a state that already has
    /// the change and a shadow that doesn't, which only produces changes the server answers "unchanged". The
    /// other order (shadow first) would make this device delete, for everyone, what another device just made.
    ///
    /// Apply before the first suspension point (before any `await`), so no user edit can slip in between the
    /// update being worked out and applied. `SnapshotMerge.apply` does the applying in place.
    func syncApply(_ update: SnapshotUpdate) async

    /// What stays on this device (the Agent Space, Chromium-engine tabs...). Read each time it's needed.
    var syncExclusions: SyncExclusions { get }

    /// `syncApply`, saying whether `state.json` was saved. The client calls this one. False means the save failed:
    /// the client then keeps nothing of the change (its shadow stays as it was) and stops with `.saveFailed`, so
    /// sync's state is never ahead of the app's on disk. The default calls `syncApply` and says true.
    func syncApplyAndSave(_ update: SnapshotUpdate) async -> Bool
}

extension SyncHost {
    public func syncApplyAndSave(_ update: SnapshotUpdate) async -> Bool {
        await syncApply(update)
        return true
    }
}

/// The history store, as sync uses it. `HistoryStore` conforms.
public protocol SyncHistoryHost: Sendable {
    func syncRows() async -> [HistoryStore.SyncRow]
    func applySyncRows(_ rows: [HistoryStore.SyncRow]) async
    @discardableResult func removeSyncRows(before: Date, key: String?) async -> [String]
}

extension HistoryStore: SyncHistoryHost {}

/// The sync connection (sync/PROTOCOL.md): hello, welcome, catch-up pages, live changes, pushes and acks,
/// resync and first join, keep-alive, close codes and reconnecting. Everything it does happens one event at a
/// time, in order, so the shadow, the outbox and the snapshot never interleave.
///
/// Tokens: `tokenProvider` is called for every connection, the token goes only in the `Authorization` header,
/// and nothing here ever logs it.
public actor SyncClient {
    public struct Configuration: Sendable {
        /// `wss://sync.browsa.app/v1/sync` in production.
        public var url: URL
        /// Send `ping` after this long without sending anything.
        public var pingInterval: Duration = .seconds(30)
        /// First retry delay, doubled after each failure up to `maxBackoff`, with jitter.
        public var backoff: Duration = .seconds(1)
        public var maxBackoff: Duration = .seconds(60)
        /// Changes per push (the server's limit is 500).
        public var maxChangesPerPush = 500
        /// Roughly how many bytes of changes go in one push frame (the server's limit is 4 MiB).
        public var maxPushBytes = 1_000_000
        /// What one push may cost against the server's rate budget: one per change, one per history entry. The
        /// server's bucket holds 2,000, so a push within this can always go through after waiting.
        public var maxPushCost = 2_000
        /// Saves of the sync state are gathered up for this long (the shadow can be large). Zero saves at once.
        public var saveDelay: Duration = .milliseconds(500)
        /// A socket closed for its maximum life (4001) sooner than this after opening is treated as a fault and
        /// retried with backoff, so a server that closes every socket at once can't cause a reconnect storm.
        public var minimumSocketLife: Duration = .seconds(5)

        public init(url: URL) { self.url = url }
    }

    public enum Status: Equatable, Sendable {
        case idle
        case connecting
        case catchingUp
        /// Live: changes flow both ways. `pending` changes are still waiting for the server.
        case upToDate(pending: Int)
        /// Live, but the account has reached a storage limit: some changes were refused (`quota`) and stay on this
        /// device only. They are not retried until they change again.
        case storageFull(pending: Int)
        /// Not connected; retrying after a wait. `pending` changes are waiting.
        case offline(pending: Int)
        /// Something needs the user's attention; sync may carry on around it.
        case cannotSync(CannotSync)
        case stopped(StopReason)
    }

    public enum CannotSync: Equatable, Sendable {
        /// The state here would delete this many records at once: more likely a wrong or fallback state than an
        /// edit. Nothing was sent; sync is fetching the account's state again to put things right.
        case tooManyDeletes(Int)
        /// The account couldn't be claimed: the server refused the seed as too large. Not retried until it changes.
        case seedTooLarge
    }

    public enum StopReason: Equatable, Sendable {
        /// `stop()` was called (the app went to the background, say).
        case stopped
        /// The user signed out. The outbox was cleared.
        case signedOut
        /// The sign-in is gone (the token provider said so). The outbox is kept for when they sign in again.
        case sessionLost
        /// The account was deleted (close code 4003 or HTTP 410). Sign out locally.
        case accountDeleted
        /// The server doesn't speak this version (4400): tell the user to update Browsa.
        case unsupportedVersion
        /// The server refused this app (HTTP 403). A set-up fault, not retried.
        case forbidden
        /// The app couldn't give a readable state (`syncSnapshot()` was nil) when records arrived. Nothing was
        /// applied and `lastSeq` didn't move; start again once the state can be read.
        case stateUnreadable
        /// The app couldn't save `state.json` after applying a change (`syncApplyAndSave` said false). Sync kept
        /// nothing of it; start again once the app can save.
        case saveFailed
    }

    /// Thrown by the token provider when there is no session any more (the user is signed out of Clerk).
    public struct SessionLost: Error { public init() {} }

    private let config: Configuration
    private let transport: any SyncTransport
    private let tokenProvider: @Sendable () async throws -> String
    private let host: any SyncHost
    private let history: (any SyncHistoryHost)?
    private let persist: @Sendable (SyncState) -> Void
    private let sleep: @Sendable (Duration) async throws -> Void
    private let random: @Sendable () -> Double
    private let log: @Sendable (String) -> Void

    public private(set) var state: SyncState
    public private(set) var status: Status = .idle
    private let statusContinuation: AsyncStream<Status>.Continuation
    public nonisolated let statusUpdates: AsyncStream<Status>

    private enum Event: Sendable {
        case start
        case connect
        case message(Int, String)
        case closed(Int, any Error)
        case localChanged(bulk: Bool)
        case reloaded
        case forget
        case page(UUID, URL, String)
        case pendingPage(UUID, URL, String)
        case uploadHistory
        case clearHistory(Date)
        case removeHistory(String, Date)
        case ping(Int)
        case resendPush(Int)
        case persist
        case stop(StopReason)
    }

    private let events: AsyncStream<Event>
    private let eventContinuation: AsyncStream<Event>.Continuation
    private var loop: Task<Void, Never>?

    // The current connection.
    private var socket: (any SyncSocket)?
    private var generation = 0
    private var running = false
    private var live = false
    private var joining = false
    private var joinRecords: [SyncRecord] = []
    /// The epoch from `welcome`, saved only once a join it started has finished.
    private var welcomeEpoch: String?
    private var connectedAt = ContinuousClock.now
    /// The one push waiting for its ack: its change ids and the message, to send again after `rate_limited`.
    private var pushInFlight: (ids: Set<String>, message: JSONValue, seed: Bool)?
    /// A seed the server refused as too large; not sent again unless it changes.
    private var refusedSeed: Set<String>?
    private var storageFull = false
    private var attention: CannotSync?
    private var failures = 0
    private var retry: Task<Void, Never>?
    private var receiver: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
    private var saveScheduled = false
    /// The first look for changes after the client is made (or the state reloaded) guards against a wrong state
    /// by count; later ones don't.
    private var countsGuarded = true
    private var lastSent = ContinuousClock.now

    public init(configuration: Configuration, transport: any SyncTransport, state: SyncState, host: any SyncHost,
                history: (any SyncHistoryHost)? = nil,
                tokenProvider: @escaping @Sendable () async throws -> String,
                persist: @escaping @Sendable (SyncState) -> Void = { _ in },
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.config = configuration
        self.transport = transport
        self.state = state
        self.host = host
        self.history = history
        self.tokenProvider = tokenProvider
        self.persist = persist
        self.sleep = sleep
        self.random = random
        self.log = log
        (statusUpdates, statusContinuation) = AsyncStream.makeStream(of: Status.self, bufferingPolicy: .bufferingNewest(16))
        (events, eventContinuation) = AsyncStream.makeStream(of: Event.self)
    }

    // MARK: What the app calls

    /// Connects, and keeps reconnecting until `stop` or a reason to stop for good.
    public func start() {
        if loop == nil {
            let events = events
            loop = Task { [weak self] in
                for await event in events { await self?.handle(event) }
            }
        }
        eventContinuation.yield(.start)
    }

    /// Disconnects (iOS going to the background, say). Tabs' last-active times are sent first if connected (they
    /// are otherwise sent at most once a minute). The outbox is kept. `start` connects again.
    public func stop() { eventContinuation.yield(.stop(.stopped)) }

    /// The user chose to sign out: disconnect and drop what was waiting. Everything on the device stays.
    public func signOut() { eventContinuation.yield(.stop(.signedOut)) }

    /// The app saved its state: look for local changes and send them.
    public func localChanged() { eventContinuation.yield(.localChanged(bulk: false)) }

    /// The app saved its state after a bulk delete the user asked for (Clear Archive, Clear History, Clear Tabs,
    /// Close Other Tabs): look for changes without the count guard, so the deletes go.
    public func localChanged(intendedBulkDelete: Bool) { eventContinuation.yield(.localChanged(bulk: intendedBulkDelete)) }

    /// The app reloaded its state from disk: the next look for changes guards against a wrong state again.
    public func stateReloaded() { eventContinuation.yield(.reloaded) }

    /// The account was deleted (or its deletion is pending): stop, drop everything sync kept for it and save that
    /// empty state. Remove the file too with `SyncState.forget(at:)` if the app prefers.
    public func forgetAccount() { eventContinuation.yield(.forget) }

    /// A navigation the user started has committed in this tab. Call at once, before waiting for it to settle:
    /// it is saved, so if the app quits before `sendPage`, the page is sent at the next start.
    public func notePendingPage(tabID: UUID, url: URL, title: String) {
        eventContinuation.yield(.pendingPage(tabID, url, title))
    }

    /// A user-started navigation settled in this tab (see `PageSender`, `Debouncer`).
    public func sendPage(tabID: UUID, url: URL, title: String) { eventContinuation.yield(.page(tabID, url, title)) }

    /// Upload what changed in history (every few minutes, and on going to the background).
    public func uploadHistory() { eventContinuation.yield(.uploadHistory) }

    /// The user cleared history on this device (after the app cleared its store).
    public func clearHistory(at time: Date = .now) { eventContinuation.yield(.clearHistory(time)) }

    /// The user removed one history entry (its `URLNormalizer.key`).
    public func removeHistory(key: String, at time: Date = .now) { eventContinuation.yield(.removeHistory(key, time)) }

    /// Waits until every event sent so far has been handled. For tests.
    public func settled() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            eventContinuation.yield(.ping(-1))
            settleWaiters.append(c)
        }
    }
    private var settleWaiters: [CheckedContinuation<Void, Never>] = []

    // MARK: Events

    private func handle(_ event: Event) async {
        switch event {
        case .start:
            // Handled in order with `stop`, so start-after-stop never loses to a stop still queued.
            running = true
            failures = 0
            await connect()
        case .connect:
            await connect()
        case .message(let gen, let text):
            guard gen == generation else { return }
            await receive(text)
        case .closed(let gen, let error):
            guard gen == generation else { return }
            await connectionEnded(error)
        case .localChanged(let bulk):
            await captureLocal(bulk: bulk)
            await flush()
        case .reloaded:
            countsGuarded = true
        case .forget:
            disconnect()
            running = false
            retry?.cancel()
            state = SyncState()
            saveNow()
            setStatus(.stopped(.signedOut))
        case .page(let id, let url, let title):
            _ = await withEngine { engine, _ in _ = engine.sendPage(tabID: id, url: url, title: title); return nil }
            save()
            await flush()
        case .pendingPage(let id, let url, let title):
            _ = await withEngine { engine, _ in engine.notePendingPage(tabID: id, url: url, title: title); return nil }
            save()
        case .uploadHistory:
            if let history, !state.seeding {
                let rows = await history.syncRows()
                _ = await withEngine { engine, _ in _ = engine.queueHistory(rows); return nil }
                // At once: the baseline moved, and a batch acknowledged before a delayed save and then lost in a
                // crash would be uploaded again under a new id.
                saveNow()
                await flush()
            }
        case .clearHistory(let time):
            _ = await withEngine { engine, _ in engine.clearHistory(at: time); return nil }
            save()
            await flush()
        case .removeHistory(let key, let time):
            _ = await withEngine { engine, _ in engine.removeHistory(key: key, at: time); return nil }
            save()
            await flush()
        case .ping(let gen):
            if gen == -1 {
                let waiters = settleWaiters
                settleWaiters = []
                for w in waiters { w.resume() }
            } else if gen == generation, let socket, ContinuousClock.now - lastSent >= config.pingInterval {
                try? await socket.send("ping")
                lastSent = .now
            }
        case .resendPush(let gen):
            if gen == generation, live, let push = pushInFlight { try? await send(push.message) }
        case .persist:
            saveScheduled = false
            persist(state)
        case .stop(let reason):
            if live {
                await captureLocal(includingActivity: true)
                await flush()
            }
            disconnect()
            running = false
            retry?.cancel()
            if reason == .signedOut { state.signOut() }
            saveNow()
            setStatus(.stopped(reason))
        }
    }

    /// Looks for local changes. A mass delete is refused and sync fetches the account's state again.
    private func captureLocal(includingActivity: Bool = false, bulk: Bool = false) async {
        let guarding = countsGuarded && !bulk
        let (result, _) = await run { engine, snapshot in
            (engine.capture(snapshot, includingActivity: includingActivity, guardingCounts: guarding), nil)
        }
        // The count guard is for the first look after loading; once a look has gone through, it's off.
        if case .added = result { countsGuarded = false }
        save()
        if case .tooManyDeletes(let n) = result {
            log("sync: refused to send \(n) deletes at once; fetching the account's state again")
            attention = .tooManyDeletes(n)
            setStatus(.cannotSync(.tooManyDeletes(n)))
            if socket != nil {
                disconnect()
                eventContinuation.yield(.connect)
            }
        }
    }

    private func connect() async {
        guard running, socket == nil else { return }
        retry = nil
        setStatus(.connecting)
        let token: String
        do {
            token = try await tokenProvider()
        } catch is SessionLost {
            return stopFor(.sessionLost)
        } catch {
            log("sync: could not get a token")
            return scheduleRetry()
        }
        do {
            let socket = try await transport.connect(url: config.url, headers: ["Authorization": "Bearer \(token)"])
            generation += 1
            self.socket = socket
            connectedAt = .now
            live = false
            joining = false
            joinRecords = []
            pushInFlight = nil
            startReceiving(socket, generation: generation)
            startPinging(generation: generation)
            // Ask for everything (lastSeq 0) when this device must join or rejoin from the account's whole state.
            let full = state.shadow == nil || state.seeding || state.needsRejoin
            let hello: JSONValue = .object([
                "type": .string("hello"), "protocol": .number(1),
                "lastSeq": .number(Double(full ? 0 : state.lastSeq)),
                "epoch": full ? .null : (state.epoch.map(JSONValue.string) ?? .null),
            ])
            try await send(hello)
        } catch {
            await connectionEnded(error)
        }
    }

    private func startReceiving(_ socket: any SyncSocket, generation: Int) {
        let continuation = eventContinuation
        receiver = Task {
            while !Task.isCancelled {
                do {
                    let text = try await socket.receive()
                    continuation.yield(.message(generation, text))
                } catch {
                    continuation.yield(.closed(generation, error))
                    return
                }
            }
        }
    }

    private func startPinging(generation: Int) {
        let continuation = eventContinuation, interval = config.pingInterval, sleep = sleep
        pinger = Task {
            while !Task.isCancelled {
                do { try await sleep(interval) } catch { return }
                continuation.yield(.ping(generation))
            }
        }
    }

    private func connectionEnded(_ error: any Error) async {
        let lived = ContinuousClock.now - connectedAt
        disconnect()
        guard running else { return }
        switch error {
        case let closed as SyncSocketClosed where closed.code == 4001:
            if lived < config.minimumSocketLife {
                log("sync: socket closed for its maximum life after only \(lived); retrying with backoff")
                scheduleRetry()
            } else {
                log("sync: socket reached its maximum life; reconnecting")
                eventContinuation.yield(.connect)
            }
        case let closed as SyncSocketClosed where closed.code == 4004:
            log("sync: replaced by a newer connection; retrying")
            scheduleRetry()
        case let closed as SyncSocketClosed where closed.code == 4003:
            stopFor(.accountDeleted)
        case let closed as SyncSocketClosed where closed.code == 4400:
            stopFor(.unsupportedVersion)
        case SyncConnectError.http(status: 410):
            stopFor(.accountDeleted)
        case SyncConnectError.http(status: 403):
            stopFor(.forbidden)
        default:
            log("sync: connection ended (\(Self.describe(error))); retrying")
            scheduleRetry()
        }
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let c as SyncSocketClosed: "close \(c.code)"
        case SyncConnectError.http(let status): "HTTP \(status)"
        case SyncConnectError.network: "network"
        default: "error"
        }
    }

    private func stopFor(_ reason: StopReason) {
        disconnect()
        running = false
        retry?.cancel()
        saveNow()
        setStatus(.stopped(reason))
    }

    private func disconnect() {
        receiver?.cancel()
        pinger?.cancel()
        socket?.close(code: 1000)
        socket = nil
        live = false
        generation += 1
    }

    /// Exponential backoff with jitter. Reset only when a `welcome` arrives, not when a socket opens.
    private func scheduleRetry() {
        setStatus(.offline(pending: state.outbox.count))
        let base = Double(config.backoff.components.seconds) + Double(config.backoff.components.attoseconds) / 1e18
        let cap = Double(config.maxBackoff.components.seconds)
        let delay = min(cap, base * pow(2, Double(failures))) * (0.5 + 0.5 * random())
        failures += 1
        let continuation = eventContinuation, sleep = sleep
        retry?.cancel()
        retry = Task {
            do { try await sleep(.milliseconds(Int(delay * 1000))) } catch { return }
            continuation.yield(.connect)
        }
    }

    // MARK: Messages

    private func send(_ message: JSONValue) async throws {
        guard let socket else { return }
        let data = try JSONEncoder().encode(message)
        try await socket.send(String(decoding: data, as: UTF8.self))
        lastSent = .now
    }

    private func receive(_ text: String) async {
        if text == "pong" { return }
        guard let data = text.data(using: .utf8), let message = try? JSONDecoder().decode(JSONValue.self, from: data),
              let type = message["type"]?.stringValue else {
            log("sync: unreadable message ignored")
            return
        }
        switch type {
        case "welcome": await welcome(message)
        case "page": await page(message)
        case "changes": await changes(records(message["records"]))
        case "ack": await ack(message)
        case "error": await serverError(message)
        default: break   // unknown types are ignored (forward compatibility)
        }
    }

    private func records(_ value: JSONValue?) -> [SyncRecord] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap { item in
            guard let data = try? JSONEncoder().encode(item) else { return nil }
            return try? JSONDecoder().decode(SyncRecord.self, from: data)
        }
    }

    private func welcome(_ message: JSONValue) async {
        failures = 0
        welcomeEpoch = message["epoch"]?.stringValue
        let resync = message["resync"]?.stringValue
        if let resync { log("sync: resync (\(resync))") }
        // A full catch-up to merge against: on any resync, when this device has never joined, when its seed was
        // never acknowledged, or when a mass delete was refused.
        joining = resync != nil || state.shadow == nil || state.seeding || state.needsRejoin
        joinRecords = []
        // Saved now only for an ordinary catch-up; after a join has finished otherwise, so a crash during a rejoin
        // can't leave the new epoch with the old shadow.
        if !joining { state.epoch = welcomeEpoch }
        setStatus(.catchingUp)
        save()
    }

    private func page(_ message: JSONValue) async {
        let incoming = records(message["records"])
        let through = message["through"]?.numberValue.map { Int($0) } ?? state.lastSeq
        let more = message["more"]?.boolValue ?? false
        if message["reset"]?.boolValue == true {
            // The seed was refused: this is the account's state from 0. First join runs against it.
            joining = true
            joinRecords = []
            live = false
        }
        if joining {
            joinRecords += incoming
        } else {
            guard await apply(incoming) else { return }
            state.lastSeq = max(state.lastSeq, through)
        }
        if more {
            try? await send(.object(["type": .string("pull"), "after": .number(Double(through))]))
            save()
            return
        }
        if joining { guard await join(through: through) else { return } }
        live = true
        state.lastSeq = max(state.lastSeq, through)
        // Now caught up: look for changes once more (which also uploads a Space made only because none was left
        // during catch-up, if it is still needed), and send pages noted but never sent.
        _ = await withEngine { engine, snapshot in
            engine.capture(snapshot)
            if let snapshot { engine.sendPendingPages(snapshot) }
            return nil
        }
        save()
        setLiveStatus()
        await flush()
    }

    /// The whole account is here: seed it, resume a seed, first-join it, or rejoin it. False if there was no
    /// readable state to do it with (sync has stopped).
    private func join(through: Int) async -> Bool {
        let account = joinRecords
        joinRecords = []
        joining = false
        let stateKinds = Set(RecordKind.stateKinds)
        let hasState = account.contains { stateKinds.contains($0.kind) }
        let firstJoin = state.shadow == nil
        let resuming = state.seeding
        let ok = await withEngine { engine, snapshot -> SnapshotUpdate? in
            guard let snapshot else { return nil }
            if resuming {
                if let update = engine.resumeSeed(account: account, snapshot: snapshot) { return update }
                return nil   // still empty: the seed goes again
            }
            if firstJoin {
                if !hasState { engine.seed(snapshot); return nil }
                return engine.firstJoin(account: account, snapshot: snapshot)
            }
            engine.state.needsRejoin = false
            return engine.rejoin(account: account, snapshot: snapshot)
        }
        guard ok else { return unreadable() }
        if case .tooManyDeletes = attention { attention = nil }
        state.needsRejoin = false
        state.lastSeq = through
        state.epoch = welcomeEpoch
        // History: rows merge; markers older than a first join don't touch history this device never uploaded.
        await applyHistory(account, applyingMarkers: !firstJoin && !resuming)
        return true
    }

    private func changes(_ incoming: [SyncRecord]) async {
        guard await apply(incoming) else { return }
        if live, let top = incoming.map(\.seq).max() { state.lastSeq = max(state.lastSeq, top) }
        save()
        setLiveStatus()
    }

    private func ack(_ message: JSONValue) async {
        let results: [SyncEngine.Result] = {
            guard case .array(let items)? = message["results"] else { return [] }
            return items.compactMap { item in
                guard let data = try? JSONEncoder().encode(item) else { return nil }
                return try? JSONDecoder().decode(SyncEngine.Result.self, from: data)
            }
        }()
        let incoming = records(message["records"])
        // An ack may come in parts; the results are in the last one (`more: false`).
        let last = message["more"]?.boolValue != true
        let stateRecords = incoming.filter { $0.kind != .history && $0.kind != .marker }
        let ok = await withEngine { engine, snapshot -> SnapshotUpdate? in
            guard let snapshot else { return nil }
            return engine.applyAck(results: results, records: stateRecords, to: snapshot)
        }
        guard ok else { _ = unreadable(); return }
        if last { pushInFlight = nil }
        if results.contains(where: { $0.reason == "quota" }) {
            storageFull = true
            log("sync: the account has reached a storage limit")
        } else if results.contains(where: { $0.status == "applied" }) {
            storageFull = false
        }
        await applyHistory(incoming, applyingMarkers: true)
        if live, let top = incoming.map(\.seq).max() { state.lastSeq = max(state.lastSeq, top) }
        save()
        if live { setLiveStatus() }
        if last { await flush() }
    }

    private func serverError(_ message: JSONValue) async {
        let code = message["code"]?.stringValue ?? "?"
        switch code {
        case "rate_limited":
            // Nothing in the push was applied: send the same push again after the wait the server asks for.
            let wait = Int(message["retryAfterMs"]?.numberValue ?? 1000)
            log("sync: rate limited; sending again in \(wait) ms")
            let continuation = eventContinuation, sleep = sleep, gen = generation
            Task {
                do { try await sleep(.milliseconds(max(wait, 1))) } catch { return }
                continuation.yield(.resendPush(gen))
            }
        case "not_live":
            // A push before catch-up finished; nothing applied. It goes again once live.
            pushInFlight = nil
        case "too_large":
            // Never send the same push again. A seed: say so (it can't be claimed as it is). Anything else: what
            // was in it stays on this device, unsent until it changes.
            guard let push = pushInFlight else { return }
            pushInFlight = nil
            log("sync: the server refused a push as too large")
            if push.seed {
                refusedSeed = push.ids
                attention = .seedTooLarge
                setStatus(.cannotSync(.seedTooLarge))
            } else {
                _ = await withEngine { engine, snapshot in
                    if let snapshot { engine.refuse(changeIds: push.ids, snapshot: snapshot) }
                    return nil
                }
                save()
                await flush()
            }
        default:
            log("sync: server error \(code)")
        }
    }

    private func setLiveStatus() {
        if let attention { return setStatus(.cannotSync(attention)) }
        setStatus(storageFull ? .storageFull(pending: state.outbox.count) : .upToDate(pending: state.outbox.count))
    }

    /// Applies records from the server (state records through the host, history to the store). False when the
    /// host has no readable state: then nothing was applied and sync has stopped.
    private func apply(_ incoming: [SyncRecord]) async -> Bool {
        let stateRecords = incoming.filter { $0.kind != .history && $0.kind != .marker }
        if !stateRecords.isEmpty {
            let ok = await withEngine { engine, snapshot -> SnapshotUpdate? in
                guard let snapshot else { return nil }
                return engine.apply(stateRecords, to: snapshot)
            }
            guard ok else { return unreadable() }
            if state.needsRejoin, live {
                // Change detection refused a mass delete while applying: fetch everything and rejoin.
                disconnect()
                eventContinuation.yield(.connect)
            }
        }
        await applyHistory(incoming, applyingMarkers: true)
        return true
    }

    private func unreadable() -> Bool {
        if status == .stopped(.saveFailed) { return false }   // already stopped, for that reason
        log("sync: the app's state couldn't be read; stopping without applying anything")
        stopFor(.stateUnreadable)
        return false
    }

    private func applyHistory(_ incoming: [SyncRecord], applyingMarkers: Bool) async {
        guard let history else { return }
        let rows = incoming.filter { $0.kind == .history }
        if !rows.isEmpty {
            let local = await history.syncRows()
            let (merged, _) = await run { engine, _ in (engine.mergeHistory(rows, local: local), nil) }
            await history.applySyncRows(merged)
        }
        guard applyingMarkers else { return }
        for marker in incoming where marker.kind == .marker {
            let state = self.state
            let apply = await MainActor.run { SyncEngine(state: state).shouldApplyMarker(marker) }
            guard apply, let removal = HistorySync.removal(for: marker) else { continue }
            let removed = await history.removeSyncRows(before: removal.before, key: removal.key)
            self.state.history = HistorySync.baseline(self.state.history, removing: removed)
        }
    }

    /// Sends what's waiting, once live, one push at a time (the next goes when the last one's ack is complete):
    /// the seed's claim as one push, everything else within the limits on changes, bytes and rate cost.
    private func flush() async {
        guard live, socket != nil, pushInFlight == nil else { return }
        let waiting = state.outbox.entries
        guard !waiting.isEmpty else { return }
        var message: JSONValue
        var ids = Set<String>()
        var seed = false
        if state.seeding {
            let claim = waiting.filter { state.seedClaim.contains($0.changeId) }
            ids = Set(claim.map(\.changeId))
            if ids == refusedSeed { return }
            seed = true
            message = .object(["type": .string("push"), "seed": .bool(true), "changes": .array(claim.map(\.wire))])
        } else {
            var batch: [JSONValue] = []
            var bytes = 0, cost = 0
            for entry in waiting {
                let wire = entry.wire
                let size = (try? JSONEncoder().encode(wire).count) ?? 0
                let price: Int = if case .history(let entries) = entry.payload { max(1, entries.count) } else { 1 }
                if !batch.isEmpty && (batch.count >= config.maxChangesPerPush || bytes + size > config.maxPushBytes
                                      || cost + price > config.maxPushCost) { break }
                batch.append(wire)
                bytes += size
                cost += price
                ids.insert(entry.changeId)
            }
            message = .object(["type": .string("push"), "changes": .array(batch)])
        }
        guard !ids.isEmpty else { return }
        pushInFlight = (ids, message, seed)
        try? await send(message)
    }

    // MARK: Helpers

    /// Runs `body` on the main actor with the engine and the host's snapshot. If it returns an update that changes
    /// something, the host applies and saves it before this returns; only then does the client keep the engine's
    /// new state (and save it later). Returns false when the host had no readable snapshot and `body` said so by
    /// returning nil without a snapshot; true otherwise.
    private func withEngine(_ body: @escaping @MainActor @Sendable (inout SyncEngine, BrowserSnapshot?) -> SnapshotUpdate?) async -> Bool {
        await run { engine, snapshot in ((), body(&engine, snapshot)) }.readable
    }

    /// `withEngine`, for a body that also returns a value.
    private func run<T: Sendable>(_ body: @escaping @MainActor @Sendable (inout SyncEngine, BrowserSnapshot?) -> (T, SnapshotUpdate?)) async
        -> (value: T, readable: Bool) {
        let state = self.state, host = self.host, live = self.live, guarding = self.countsGuarded
        let (value, next, readable, saved) = await Task { @MainActor () -> (T, SyncState, Bool, Bool) in
            var engine = SyncEngine(state: state, exclusions: host.syncExclusions)
            engine.isLive = live
            engine.guardingCounts = guarding
            let snapshot = host.syncSnapshot()
            let (value, update) = body(&engine, snapshot)
            // Applied in this same main-actor turn, so no user edit slips in between; the host saves before
            // returning.
            var saved = true
            if let update, update.changed { saved = await host.syncApplyAndSave(update) }
            return (value, engine.state, snapshot != nil, saved)
        }.value
        guard saved else {
            // The app's state.json doesn't have the change: keep nothing of it, so the shadow is never ahead.
            log("sync: the app couldn't save its state; stopping without keeping the change")
            stopFor(.saveFailed)
            return (value, false)
        }
        self.state = next
        return (value, readable)
    }

    /// Saves the sync state soon, gathering up saves close together. Always after the host's own save of
    /// whatever this state reflects, which `withEngine` has already waited for.
    private func save() {
        guard config.saveDelay > .zero else { return persist(state) }
        guard !saveScheduled else { return }
        saveScheduled = true
        let continuation = eventContinuation, sleep = sleep, delay = config.saveDelay
        Task {
            try? await sleep(delay)
            continuation.yield(.persist)
        }
    }

    private func saveNow() {
        saveScheduled = false
        persist(state)
    }

    private func setStatus(_ s: Status) {
        guard s != status else { return }
        status = s
        statusContinuation.yield(s)
    }
}
