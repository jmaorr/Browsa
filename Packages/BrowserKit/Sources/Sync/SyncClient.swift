import Foundation
import BrowserCore

/// The app's side of sync: the state owner (`BrowserState` on iOS, `Library` on the Mac), on the main actor.
/// Applying remote changes goes through it like any local edit; sync never writes `state.json` itself.
@MainActor
public protocol SyncHost: AnyObject, Sendable {
    /// The current state, or nil if it couldn't be read (sync then rejoins rather than sending deletes).
    func syncSnapshot() -> BrowserSnapshot?
    /// Show and save this. Check `isFirstJoin` and `isLargeDelete` first (save copies of `state.json`), close
    /// any `removedOpenTabIDs` on screen, repoint by `remap`, show `rejections`.
    func syncApply(_ update: SnapshotUpdate)
    /// What stays on this device (the Agent Space, Chromium-engine tabs...). Read each time it's needed.
    var syncExclusions: SyncExclusions { get }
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
        case stopped(StopReason)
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
        case localChanged
        case page(UUID, URL, String)
        case uploadHistory
        case clearHistory(Date)
        case removeHistory(String, Date)
        case ping(Int)
        case resendPush(Int)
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
    private var welcomed = false
    /// The one push waiting for its ack: its change ids and the message, to send again after `rate_limited`.
    private var pushInFlight: (ids: Set<String>, message: JSONValue)?
    private var storageFull = false
    private var failures = 0
    private var retry: Task<Void, Never>?
    private var receiver: Task<Void, Never>?
    private var pinger: Task<Void, Never>?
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

    /// Disconnects (iOS going to the background, say). The outbox is kept. `start` connects again.
    public func stop() { eventContinuation.yield(.stop(.stopped)) }

    /// The user chose to sign out: disconnect and drop what was waiting. Everything on the device stays.
    public func signOut() { eventContinuation.yield(.stop(.signedOut)) }

    /// The app saved its state: look for local changes and send them.
    public func localChanged() { eventContinuation.yield(.localChanged) }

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
        case .localChanged:
            await withEngine { engine, snapshot in _ = engine.capture(snapshot) }
            await flush()
        case .page(let id, let url, let title):
            await withEngine { engine, _ in _ = engine.sendPage(tabID: id, url: url, title: title) }
            await flush()
        case .uploadHistory:
            if let history, !state.seeding {
                let rows = await history.syncRows()
                await withEngine { engine, _ in _ = engine.queueHistory(rows) }
                await flush()
            }
        case .clearHistory(let time):
            await withEngine { engine, _ in engine.clearHistory(at: time) }
            await flush()
        case .removeHistory(let key, let time):
            await withEngine { engine, _ in engine.removeHistory(key: key, at: time) }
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
        case .stop(let reason):
            disconnect()
            running = false
            retry?.cancel()
            if reason == .signedOut {
                state.signOut()
                save()
            }
            setStatus(.stopped(reason))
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
            live = false
            welcomed = false
            joining = false
            joinRecords = []
            pushInFlight = nil
            startReceiving(socket, generation: generation)
            startPinging(generation: generation)
            let hello: JSONValue = .object([
                "type": .string("hello"), "protocol": .number(1),
                "lastSeq": .number(Double(state.shadow == nil ? 0 : state.lastSeq)),
                "epoch": state.shadow == nil ? .null : (state.epoch.map(JSONValue.string) ?? .null),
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
        disconnect()
        guard running else { return }
        switch error {
        case let closed as SyncSocketClosed where closed.code == 4001:
            log("sync: socket reached its maximum life; reconnecting")
            eventContinuation.yield(.connect)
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
        welcomed = true
        failures = 0
        let epoch = message["epoch"]?.stringValue
        let resync = message["resync"]?.stringValue
        if let resync { log("sync: resync (\(resync))") }
        // A full catch-up from 0 to merge against: on any resync, or when this device has never joined.
        joining = resync != nil || state.shadow == nil
        joinRecords = []
        state.epoch = epoch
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
            await apply(incoming, own: false)
            state.lastSeq = max(state.lastSeq, through)
        }
        if more {
            try? await send(.object(["type": .string("pull"), "after": .number(Double(through))]))
            save()
            return
        }
        if joining { await join(through: through) }
        live = true
        state.lastSeq = max(state.lastSeq, through)
        // Now caught up: look for changes once more, which is also when a Space made only because none was left
        // during catch-up is uploaded, if it is still needed.
        await withEngine { engine, snapshot in _ = engine.capture(snapshot) }
        save()
        setLiveStatus()
        await flush()
    }

    /// The whole account is here: seed it, first-join it, or rejoin it.
    private func join(through: Int) async {
        let account = joinRecords, host = host
        joinRecords = []
        joining = false
        let stateKinds = Set(RecordKind.stateKinds)
        let hasState = account.contains { stateKinds.contains($0.kind) }
        let firstJoin = state.shadow == nil
        if firstJoin && !hasState {
            await withEngine { engine, snapshot in
                guard let snapshot else { return }
                engine.seed(snapshot)
            }
        } else {
            let joined = await withEngine { engine, snapshot -> Bool in
                guard let snapshot else { return false }
                host.syncApply(firstJoin ? engine.firstJoin(account: account, snapshot: snapshot)
                                         : engine.rejoin(account: account, snapshot: snapshot))
                return true
            }
            if !joined { log("sync: no readable state to join with") }
        }
        state.lastSeq = through
        // History: rows merge; markers older than a first join don't touch history this device never uploaded.
        await applyHistory(account, applyingMarkers: !firstJoin)
    }

    private func changes(_ incoming: [SyncRecord]) async {
        await apply(incoming, own: false)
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
        let incoming = records(message["records"]), host = host
        // An ack may come in parts; the results are in the last one (`more: false`).
        let last = message["more"]?.boolValue != true
        if last { pushInFlight = nil }
        if results.contains(where: { $0.reason == "quota" }) {
            storageFull = true
            log("sync: the account has reached a storage limit")
        } else if results.contains(where: { $0.status == "applied" }) {
            storageFull = false
        }
        await withEngine { engine, snapshot in
            guard let snapshot else { return }
            host.syncApply(engine.applyAck(results: results, records: incoming.filter { $0.kind != .history && $0.kind != .marker }, to: snapshot))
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
            log("sync: a push was too large")
            pushInFlight = nil
        default:
            log("sync: server error \(code)")
        }
    }

    private func setLiveStatus() {
        setStatus(storageFull ? .storageFull(pending: state.outbox.count) : .upToDate(pending: state.outbox.count))
    }

    private func apply(_ incoming: [SyncRecord], own: Bool) async {
        let stateRecords = incoming.filter { $0.kind != .history && $0.kind != .marker }, host = host
        if !stateRecords.isEmpty {
            await withEngine { engine, snapshot in
                guard let snapshot else { return }
                host.syncApply(engine.apply(stateRecords, to: snapshot, own: own))
            }
        }
        await applyHistory(incoming, applyingMarkers: true)
    }

    private func applyHistory(_ incoming: [SyncRecord], applyingMarkers: Bool) async {
        guard let history else { return }
        let rows = incoming.filter { $0.kind == .history }
        if !rows.isEmpty {
            let local = await history.syncRows()
            let merged = await withEngine { engine, _ in engine.mergeHistory(rows, local: local) }
            await history.applySyncRows(merged)
        }
        guard applyingMarkers else { return }
        for marker in incoming where marker.kind == .marker {
            guard let removal = HistorySync.removal(for: marker) else { continue }
            let removed = await history.removeSyncRows(before: removal.before, key: removal.key)
            state.history = HistorySync.baseline(state.history, removing: removed)
        }
    }

    /// Sends what's waiting, once live, one push at a time (the next goes when the last one's ack is complete):
    /// a seed as one push, everything else within the limits on changes, bytes and rate cost.
    private func flush() async {
        guard live, socket != nil, pushInFlight == nil else { return }
        let waiting = state.outbox.entries
        guard !waiting.isEmpty else { return }
        var message: JSONValue
        var ids = Set<String>()
        if state.seeding {
            let seed = waiting.filter { if case .record(let c) = $0.payload { c.key.kind != .marker } else { false } }
            ids = Set(seed.map(\.changeId))
            message = .object(["type": .string("push"), "seed": .bool(true), "changes": .array(seed.map(\.wire))])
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
        pushInFlight = (ids, message)
        try? await send(message)
    }

    // MARK: Helpers

    /// Runs `body` on the main actor with the engine and the host's snapshot, then keeps the engine's state.
    @discardableResult
    private func withEngine<T: Sendable>(_ body: @MainActor @Sendable (inout SyncEngine, BrowserSnapshot?) -> T) async -> T {
        let state = self.state, host = self.host, live = self.live
        let (result, next) = await MainActor.run { () -> (T, SyncState) in
            var engine = SyncEngine(state: state, exclusions: host.syncExclusions)
            engine.isLive = live
            let result = body(&engine, host.syncSnapshot())
            return (result, engine.state)
        }
        self.state = next
        return result
    }

    private func save() { persist(state) }

    private func setStatus(_ s: Status) {
        guard s != status else { return }
        status = s
        statusContinuation.yield(s)
    }
}
