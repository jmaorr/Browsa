import Foundation
@testable import Sync

/// An in-memory stand-in for the sync server (`sync/src/store.ts` and `user-sync.ts`), close enough to drive
/// `SyncClient` through the protocol: seqs, field merge with "later time wins" for `lastActive`, tombstones,
/// revive with `create`, refusing a plain set for an id never seen, repairs (a deleted Space takes its tabs and
/// folders, a deleted folder's children move up, a deleted favourite is cleared from tabs, a place in a deleted
/// folder moves up, a place in a deleted Space deletes), `last_space` and `loop`, seeds and `not_empty` with a
/// reset page, history batches and markers, repeated change ids, paging and broadcasts. Also the final rules:
/// `unknown_record`, `not_live`, a per-socket change budget (`rate_limited`), acks and `changes` in parts,
/// folders only in Pinned, unknown favourites stored as null, device times clamped to the server's clock plus
/// 5 minutes, per-kind `quota`, and closing the oldest socket with 4004 at the per-user cap.
final class FakeSyncServer: @unchecked Sendable {
    struct Row {
        var body: RecordBody?
        var fieldSeqs: [String: Int] = [:]
        var seq: Int
        var deletedPlace: Place?
        var deleted: Bool { body == nil }
    }

    final class Account {
        var seq = 0
        var epoch = UUID().uuidString
        var horizon = 0
        var rows: [RecordKey: Row] = [:]
        var history: [String: (url: String, title: String?, visits: Int, last: Double, seq: Int)] = [:]
        var markers: [String: (before: Double, seq: Int)] = [:]
        var applied: [String: JSONValue] = [:]
        var deleted = false
        func next() -> Int { seq += 1; return seq }
    }

    final class Connection: @unchecked Sendable {
        let user: String
        var hello = false
        var live = false
        var closed = false
        var tokens: Double = 0
        var at = Date()
        let opened = Date()
        let outgoing: AsyncStream<Result<String, SyncSocketClosed>>
        let continuation: AsyncStream<Result<String, SyncSocketClosed>>.Continuation
        init(user: String) {
            self.user = user
            (outgoing, continuation) = AsyncStream.makeStream()
        }
    }

    private let lock = NSRecursiveLock()
    private var seeding = false
    private var accounts: [String: Account] = [:]
    private var connections: [Connection] = []
    var pageLimit = 500
    /// The per-socket change budget (the real one: 2,000, refilled at 20 a second).
    var rateCapacity: Double = 2_000
    var rateRefill: Double = 20
    /// Records per kind each user may have, live or deleted.
    var quota: [RecordKind: Int] = [:]
    /// Open sockets per user; another closes the oldest with 4004.
    var socketCap = 32
    /// Changes allowed in one seed (the real one: 10,000) and one ordinary push (500), and bytes per frame.
    var maxSeedChanges = 10_000
    var maxChanges = 500
    var maxFrameBytes = 4 * 1024 * 1024
    /// Apply pushes but send no ack, as if the connection dropped first.
    var dropAcks = false
    /// The server's clock, for clamping device times.
    var now: () -> Double = { Date().timeIntervalSince1970 * 1000 }
    /// Every frame clients sent, in order, for tests to inspect.
    private(set) var received: [(user: String, text: String)] = []
    /// Headers of every connection attempt.
    private(set) var connectHeaders: [[String: String]] = []
    /// Status to refuse the next connections with (401, 403, 503...), if any.
    var refuseNext: [Int] = []

    func account(_ user: String) -> Account {
        lock.withLock {
            if let a = accounts[user] { return a }
            let a = Account()
            accounts[user] = a
            return a
        }
    }

    func liveRecords(_ user: String) -> [RecordKey: RecordBody] {
        lock.withLock { account(user).rows.compactMapValues(\.body) }
    }

    // MARK: Transport

    func connect(headers: [String: String]) throws -> Connection {
        try lock.withLock {
            connectHeaders.append(headers)
            if !refuseNext.isEmpty { throw SyncConnectError.http(status: refuseNext.removeFirst()) }
            guard let auth = headers["Authorization"], auth.hasPrefix("Bearer user:") else { throw SyncConnectError.http(status: 401) }
            let user = String(auth.dropFirst("Bearer user:".count))
            if account(user).deleted { throw SyncConnectError.http(status: 410) }
            let open = connections.filter { $0.user == user && !$0.closed }
            if open.count >= socketCap { finish(open[0], code: 4004) }
            let c = Connection(user: user)
            c.tokens = rateCapacity
            connections.append(c)
            return c
        }
    }

    /// Closes every socket of a user with a code (4001 for the socket's maximum life, say).
    func close(_ user: String, code: Int) {
        lock.withLock {
            for c in connections where c.user == user && !c.closed { finish(c, code: code) }
        }
    }

    func deleteAccount(_ user: String) {
        lock.withLock {
            let a = account(user)
            a.deleted = true
            a.rows = [:]
            close(user, code: 4003)
        }
    }

    /// Makes the next hello from a device behind `seq` see `too_far_behind` (as if tombstones were pruned).
    func prune(_ user: String, horizon: Int) {
        lock.withLock {
            let a = account(user)
            a.horizon = horizon
            a.rows = a.rows.filter { !$0.value.deleted }
        }
    }

    /// Replaces the user's storage (a new epoch), keeping the live records under new seqs.
    func replaceStorage(_ user: String) {
        lock.withLock {
            let a = account(user)
            let live = a.rows.filter { !$0.value.deleted }
            let fresh = Account()
            for (k, row) in live.sorted(by: { $0.value.seq < $1.value.seq }) {
                let s = fresh.next()
                fresh.rows[k] = Row(body: row.body, fieldSeqs: row.body!.mapValues { _ in s }, seq: s)
            }
            accounts[user] = fresh
        }
    }

    func disconnected(_ c: Connection) {
        lock.withLock { c.closed = true; connections.removeAll { $0 === c } }
    }

    private func finish(_ c: Connection, code: Int) {
        c.closed = true
        c.continuation.yield(.failure(SyncSocketClosed(code: code)))
        c.continuation.finish()
        connections.removeAll { $0 === c }
    }

    private func send(_ c: Connection, _ message: JSONValue) {
        let data = try! JSONEncoder().encode(message)
        c.continuation.yield(.success(String(decoding: data, as: UTF8.self)))
    }

    // MARK: Messages

    func handle(_ c: Connection, _ text: String) {
        lock.withLock {
            received.append((c.user, text))
            if text == "ping" { c.continuation.yield(.success("pong")); return }
            guard let msg = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), let type = msg["type"]?.stringValue else {
                return send(c, .object(["type": .string("error"), "code": .string("bad_message")]))
            }
            let a = account(c.user)
            if a.deleted { return finish(c, code: 4003) }
            if type != "hello" && !c.hello { return send(c, .object(["type": .string("error"), "code": .string("hello_required")])) }
            switch type {
            case "hello":
                guard msg["protocol"] == .number(1) else { return finish(c, code: 4400) }
                c.hello = true
                let lastSeq = Int(msg["lastSeq"]?.numberValue ?? 0)
                let epoch = msg["epoch"]?.stringValue
                var resync: String?
                if lastSeq > 0 {
                    if let epoch, epoch != a.epoch { resync = "epoch_changed" }
                    else if lastSeq > a.seq { resync = "ahead_of_server" }
                    else if lastSeq < a.horizon { resync = "too_far_behind" }
                }
                send(c, .object(["type": .string("welcome"), "protocol": .number(1), "epoch": .string(a.epoch),
                                 "seq": .number(Double(a.seq)), "resync": resync.map(JSONValue.string) ?? .null]))
                sendPage(c, a, after: resync != nil ? 0 : lastSeq, reset: false)
            case "pull":
                if c.live { return send(c, .object(["type": .string("error"), "code": .string("already_live")])) }
                sendPage(c, a, after: Int(msg["after"]?.numberValue ?? 0), reset: false)
            case "push":
                guard case .array(let changes)? = msg["changes"] else { return }
                let seed = msg["seed"]?.boolValue == true
                if text.utf8.count > maxFrameBytes || changes.count > (seed ? maxSeedChanges : maxChanges) {
                    return send(c, .object(["type": .string("error"), "code": .string("too_large")]))
                }
                if !c.live { return send(c, .object(["type": .string("error"), "code": .string("not_live")])) }
                let free = seed && a.rows.isEmpty
                let cost = free ? 0 : changes.reduce(0.0) { sum, ch in
                    if case .array(let e)? = ch["entries"] { return sum + Double(max(1, e.count)) } else { return sum + 1 }
                }
                let t = Date()
                c.tokens = min(rateCapacity, c.tokens + t.timeIntervalSince(c.at) * rateRefill)
                c.at = t
                let needed = min(cost, rateCapacity)
                if c.tokens < needed {
                    let wait = Int(((needed - c.tokens) / rateRefill * 1000).rounded(.up))
                    return send(c, .object(["type": .string("error"), "code": .string("rate_limited"), "retryAfterMs": .number(Double(wait))]))
                }
                c.tokens -= needed
                seeding = seed
                var touched: [RecordKey: SyncRecord] = [:]
                var written: Set<RecordKey> = []
                var results: [JSONValue] = []
                var seedRefused = false
                if seed, let first = changes.first?["changeId"]?.stringValue, a.applied[first] != nil {
                    // A repeated seed (as the real server, store.ts applySeed): the original results, and
                    // "invalid" for any change it never saw.
                    results = changes.map { ch in
                        let id = ch["changeId"]?.stringValue ?? ""
                        if var p = a.applied[id]?.objectValue { p["duplicate"] = .bool(true); return .object(p) }
                        return .object(["changeId": .string(id), "status": .string("rejected"), "reason": .string("invalid"),
                                        "message": .string("Unknown change in a repeated seed.")])
                    }
                } else if seed, a.rows.isEmpty == false {
                    seedRefused = true
                    results = changes.map { .object(["changeId": $0["changeId"] ?? .null, "status": .string("rejected"),
                                                     "reason": .string("not_empty"), "message": .string("This account already has data.")]) }
                } else {
                    for change in changes {
                        let id = change["changeId"]?.stringValue ?? ""
                        if let previous = a.applied[id] {
                            var p = previous.objectValue!
                            p["duplicate"] = .bool(true)
                            results.append(.object(p))
                            continue
                        }
                        let result = apply(change, a, &touched, &written)
                        a.applied[id] = result
                        results.append(result)
                    }
                }
                seeding = false
                let all = touched.values.sorted { $0.seq < $1.seq }
                if dropAcks { return }
                // The ack in parts of at most `pageLimit` records; the results only in the last part.
                let parts = all.isEmpty ? [[]] : stride(from: 0, to: all.count, by: pageLimit).map { Array(all[$0..<min($0 + pageLimit, all.count)]) }
                for (i, part) in parts.enumerated() {
                    let last = i == parts.count - 1
                    send(c, .object(["type": .string("ack"), "results": .array(last ? results : []),
                                     "records": .array(part.map(wire)), "more": .bool(!last)]))
                }
                let out = all.filter { written.contains($0.key) }
                if !out.isEmpty {
                    for other in connections where other !== c && other.user == c.user && other.live {
                        for start in stride(from: 0, to: out.count, by: pageLimit) {
                            let part = out[start..<min(start + pageLimit, out.count)]
                            send(other, .object(["type": .string("changes"), "records": .array(part.map(wire))]))
                        }
                    }
                }
                if seedRefused {
                    c.live = false
                    sendPage(c, a, after: 0, reset: true)
                }
            default:
                send(c, .object(["type": .string("error"), "code": .string("bad_message")]))
            }
        }
    }

    private func allRecords(_ a: Account) -> [SyncRecord] {
        var out = a.rows.map { k, r in SyncRecord(kind: k.kind, id: k.id, seq: r.seq, deleted: r.deleted, body: r.body,
                                                   fieldSeqs: r.deleted ? nil : r.fieldSeqs) }
        out += a.history.map { k, h in
            SyncRecord(kind: .history, id: k, seq: h.seq, body: ["url": .string(h.url), "title": h.title.map(JSONValue.string) ?? .null,
                                                                 "visitCount": .number(Double(h.visits)), "lastVisitedAt": .number(h.last)])
        }
        out += a.markers.map { k, m in SyncRecord(kind: .marker, id: k, seq: m.seq, body: ["before": .number(m.before)]) }
        return out.sorted { $0.seq < $1.seq }
    }

    private func sendPage(_ c: Connection, _ a: Account, after: Int, reset: Bool) {
        let pending = allRecords(a).filter { $0.seq > after }
        let page = Array(pending.prefix(pageLimit))
        let more = pending.count > pageLimit
        var o: [String: JSONValue] = ["type": .string("page"), "records": .array(page.map(wire)),
                                      "through": .number(Double(more ? page.last!.seq : a.seq)), "more": .bool(more)]
        if reset { o["reset"] = .bool(true) }
        send(c, .object(o))
        c.live = !more
    }

    private func wire(_ r: SyncRecord) -> JSONValue {
        JSONValue.encoding(r)!
    }

    // MARK: Rules

    private func reject(_ id: String, _ reason: String) -> JSONValue {
        .object(["changeId": .string(id), "status": .string("rejected"), "reason": .string(reason)])
    }

    private func note(_ a: Account, _ key: RecordKey, _ touched: inout [RecordKey: SyncRecord]) {
        guard let r = a.rows[key] else { return }
        touched[key] = SyncRecord(kind: key.kind, id: key.id, seq: r.seq, deleted: r.deleted, body: r.body, fieldSeqs: r.deleted ? nil : r.fieldSeqs)
    }

    private func write(_ a: Account, _ key: RecordKey, body: RecordBody?, fieldSeqs: [String: Int], seq: Int,
                       _ touched: inout [RecordKey: SyncRecord], _ written: inout Set<RecordKey>) {
        let place = Place(json: a.rows[key]?.body?["place"]) ?? a.rows[key]?.deletedPlace
        a.rows[key] = Row(body: body, fieldSeqs: body == nil ? [:] : fieldSeqs, seq: seq, deletedPlace: body == nil ? place : nil)
        note(a, key, &touched)
        written.insert(key)
    }

    private func children(_ a: Account, of folder: String) -> [RecordKey] {
        a.rows.filter { ($0.key.kind == .tab || $0.key.kind == .folder) && Place(json: $0.value.body?["place"])?.parentId == folder }
            .sorted { $0.value.seq < $1.value.seq }.map(\.key)
    }

    private func repair(_ a: Account, _ key: RecordKey, field: String, _ value: JSONValue,
                        _ touched: inout [RecordKey: SyncRecord], _ written: inout Set<RecordKey>) {
        var row = a.rows[key]!
        let s = a.next()
        row.body![field] = value
        row.fieldSeqs[field] = s
        write(a, key, body: row.body, fieldSeqs: row.fieldSeqs, seq: s, &touched, &written)
    }

    private func apply(_ change: JSONValue, _ a: Account, _ touched: inout [RecordKey: SyncRecord],
                       _ written: inout Set<RecordKey>) -> JSONValue {
        let changeId = change["changeId"]?.stringValue ?? ""
        guard let kindName = change["kind"]?.stringValue, let op = change["op"]?.stringValue else { return reject(changeId, "invalid") }
        let kind = RecordKind(kindName)

        if kind == .history {
            var top = 0
            guard case .array(let entries)? = change["entries"] else { return reject(changeId, "invalid") }
            for e in entries {
                guard let id = e["id"]?.stringValue, let sent = e["lastVisitedAt"]?.numberValue else { continue }
                let last = min(sent, now() + 300_000)
                let cleared = max(a.markers["clear-history"]?.before ?? -.infinity, a.markers["remove-history:" + id]?.before ?? -.infinity)
                if last <= cleared { continue }
                let visits = Int(e["visits"]?.numberValue ?? 0)
                let s = a.next()
                if var h = a.history[id] {
                    let later = last > h.last
                    h.visits += visits
                    if later { h.last = last; h.url = e["url"]?.stringValue ?? h.url; h.title = e["title"]?.stringValue ?? h.title }
                    h.seq = s
                    a.history[id] = h
                } else {
                    a.history[id] = (e["url"]?.stringValue ?? "", e["title"]?.stringValue, visits, last, s)
                }
                let h = a.history[id]!
                touched[RecordKey(.history, id)] = SyncRecord(kind: .history, id: id, seq: s, body: [
                    "url": .string(h.url), "title": h.title.map(JSONValue.string) ?? .null, "visitCount": .number(Double(h.visits)), "lastVisitedAt": .number(h.last)])
                written.insert(RecordKey(.history, id))
                top = s
            }
            return top == 0 ? .object(["changeId": .string(changeId), "status": .string("ignored"), "reason": .string("unchanged")])
                            : .object(["changeId": .string(changeId), "status": .string("applied"), "seq": .number(Double(top))])
        }

        guard let id = change["id"]?.stringValue else { return reject(changeId, "invalid") }
        let key = RecordKey(kind, id)
        if kind == .space, id == SyncIDs.archiveSpace { return reject(changeId, "invalid") }

        if kind == .marker {
            guard let sentBefore = change["fields"]?["before"]?.numberValue else { return reject(changeId, "invalid") }
            let before = min(sentBefore, now() + 300_000)
            if let m = a.markers[id], m.before >= before {
                return .object(["changeId": .string(changeId), "status": .string("ignored"), "reason": .string("unchanged")])
            }
            let s = a.next()
            a.markers[id] = (before, s)
            if id == "clear-history" { a.history = a.history.filter { $0.value.last > before } }
            else { let h = String(id.dropFirst("remove-history:".count)); if let row = a.history[h], row.last <= before { a.history[h] = nil } }
            touched[key] = SyncRecord(kind: .marker, id: id, seq: s, body: ["before": .number(before)])
            written.insert(key)
            return .object(["changeId": .string(changeId), "status": .string("applied"), "seq": .number(Double(s))])
        }

        let existing = a.rows[key]
        if op == "delete" {
            if existing?.deleted ?? false {
                note(a, key, &touched)
                return .object(["changeId": .string(changeId), "status": .string("ignored"), "reason": .string("unchanged")])
            }
            if kind == .space, existing != nil, a.rows.filter({ $0.key.kind == .space && !$0.value.deleted }).count <= 1 {
                note(a, key, &touched)
                return .object(["changeId": .string(changeId), "status": .string("rejected"), "reason": .string("last_space"),
                                "message": .string("The last Space can't be deleted.")])
            }
            let oldPlace = Place(json: existing?.body?["place"])
            let s = a.next()
            write(a, key, body: nil, fieldSeqs: [:], seq: s, &touched, &written)
            if kind == .space {
                for (k, r) in a.rows.sorted(by: { $0.value.seq < $1.value.seq })
                where (k.kind == .tab || k.kind == .folder) && Place(json: r.body?["place"])?.spaceId == id {
                    write(a, k, body: nil, fieldSeqs: [:], seq: a.next(), &touched, &written)
                }
            } else if kind == .folder {
                for child in children(a, of: id) {
                    var p = Place(json: a.rows[child]!.body!["place"])!
                    p.parentId = oldPlace?.parentId
                    if let op = oldPlace { p.spaceId = op.spaceId; p.section = op.section }
                    repair(a, child, field: "place", p.json, &touched, &written)
                }
            } else if kind == .favourite {
                for (k, r) in a.rows.sorted(by: { $0.value.seq < $1.value.seq }) where k.kind == .tab && r.body?["favouriteId"]?.stringValue == id {
                    repair(a, k, field: "favouriteId", .null, &touched, &written)
                }
            }
            return .object(["changeId": .string(changeId), "status": .string("applied"), "seq": .number(Double(s))])
        }

        guard case .object(var fields)? = change["fields"] else { return reject(changeId, "invalid") }
        let create = change["create"]?.boolValue == true
        if existing?.deleted == true && !create {
            note(a, key, &touched)
            return .object(["changeId": .string(changeId), "status": .string("ignored"), "reason": .string("deleted")])
        }
        // A plain set for an id never seen is refused (inside a seed, sets create).
        if existing == nil && !create && !seeding { return reject(changeId, "unknown_record") }
        let creating = existing == nil || existing!.deleted || create
        if creating, kind == .tab || kind == .folder, fields["place"] == nil { return reject(changeId, "invalid") }
        if kind == .folder, let p = fields["place"], Place(json: p)?.section != .pinned { return reject(changeId, "invalid") }
        if existing == nil, let limit = quota[kind], a.rows.keys.filter({ $0.kind == kind }).count >= limit {
            return .object(["changeId": .string(changeId), "status": .string("rejected"), "reason": .string("quota"),
                            "message": .string("This account has reached its storage limit.")])
        }
        if kind == .tab, let t = fields["lastActive"]?.numberValue { fields["lastActive"] = .number(min(t, now() + 300_000)) }
        if kind == .tab, let f = fields["favouriteId"]?.stringValue, a.rows[RecordKey(.favourite, f)]?.deleted != false {
            fields["favouriteId"] = .null
        }

        var body = creating ? RecordBody() : existing!.body!
        var changed: [String] = []
        for (f, v) in fields {
            if kind == .tab, f == "lastActive", let old = body["lastActive"]?.numberValue, let new = v.numberValue, old >= new, !creating { continue }
            if !creating, body[f] == v { continue }
            body[f] = v
            changed.append(f)
        }
        if changed.contains("place"), var place = Place(json: body["place"]) {
            if place.section != .pinned { place.parentId = nil }
            if place.section == .archive { place.spaceId = SyncIDs.archiveSpace }
            else if place.spaceId == SyncIDs.archiveSpace { return reject(changeId, "invalid") }
            var seen = Set<String>()
            while let parent = place.parentId, seen.insert(parent).inserted, let row = a.rows[RecordKey(.folder, parent)] {
                if row.deleted {
                    place.parentId = row.deletedPlace?.parentId
                    if let dp = row.deletedPlace { place.spaceId = dp.spaceId; place.section = dp.section }
                    continue
                }
                if let pp = Place(json: row.body?["place"]) { place.spaceId = pp.spaceId; place.section = pp.section }
                break
            }
            if kind == .folder, var cursor = place.parentId {
                var visited = Set<String>()
                while visited.insert(cursor).inserted {
                    if cursor == id { note(a, key, &touched); return reject(changeId, "loop") }
                    guard let row = a.rows[RecordKey(.folder, cursor)], !row.deleted, let up = Place(json: row.body?["place"])?.parentId else { break }
                    cursor = up
                }
            }
            if a.rows[RecordKey(.space, place.spaceId)]?.deleted == true {
                let s = a.next()
                write(a, key, body: nil, fieldSeqs: [:], seq: s, &touched, &written)
                return .object(["changeId": .string(changeId), "status": .string("applied"), "seq": .number(Double(s))])
            }
            body["place"] = place.json
        }
        if !creating && changed.isEmpty {
            note(a, key, &touched)
            return .object(["changeId": .string(changeId), "status": .string("ignored"), "reason": .string("unchanged")])
        }
        let s = a.next()
        var seqs = creating ? [:] : existing!.fieldSeqs
        for f in (creating ? Array(body.keys) : changed) { seqs[f] = s }
        let oldPlace = Place(json: existing?.body?["place"])
        write(a, key, body: body, fieldSeqs: seqs, seq: s, &touched, &written)
        if kind == .folder, let newPlace = Place(json: body["place"]),
           creating || (oldPlace.map { $0.spaceId != newPlace.spaceId || $0.section != newPlace.section } ?? false) {
            var queue = [id]
            while let parent = queue.popLast() {
                for child in children(a, of: parent) {
                    var p = Place(json: a.rows[child]!.body!["place"])!
                    if p.spaceId != newPlace.spaceId || p.section != newPlace.section {
                        p.spaceId = newPlace.spaceId
                        p.section = newPlace.section
                        repair(a, child, field: "place", p.json, &touched, &written)
                    }
                    if child.kind == .folder { queue.append(child.id) }
                }
            }
        }
        return .object(["changeId": .string(changeId), "status": .string("applied"), "seq": .number(Double(s))])
    }
}

/// The in-memory transport: sockets straight into a `FakeSyncServer`.
struct FakeTransport: SyncTransport {
    let server: FakeSyncServer

    func connect(url: URL, headers: [String: String]) async throws -> any SyncSocket {
        FakeSocket(server: server, connection: try server.connect(headers: headers))
    }
}

final class FakeSocket: SyncSocket, @unchecked Sendable {
    let server: FakeSyncServer
    let connection: FakeSyncServer.Connection
    private var iterator: AsyncStream<Result<String, SyncSocketClosed>>.Iterator
    private let lock = NSLock()

    init(server: FakeSyncServer, connection: FakeSyncServer.Connection) {
        self.server = server
        self.connection = connection
        iterator = connection.outgoing.makeAsyncIterator()
    }

    func send(_ text: String) async throws {
        if connection.closed { throw SyncSocketClosed(code: 1006) }
        server.handle(connection, text)
    }

    func receive() async throws -> String {
        var it = lock.withLock { iterator }
        let next = await it.next()
        lock.withLock { iterator = it }
        switch next {
        case .success(let text)?: return text
        case .failure(let closed)?: throw closed
        case nil: throw SyncSocketClosed(code: 1006)
        }
    }

    func close(code: Int) {
        server.disconnected(connection)
        connection.continuation.finish()
    }
}
