import Network
import XCTest
@testable import BrowserCore

final class LiveBoardTests: XCTestCase {
    struct Card: Codable, Equatable, Identifiable, Sendable { var id = UUID(); var x = 0 }
    typealias Board = LiveBoard<Card>

    private func same(_ a: Board, _ b: Board, _ line: UInt = #line) {
        XCTAssertEqual(a.items, b.items, line: line); XCTAssertEqual(a.title, b.title, line: line)
    }

    func testChangesReachTheOther() {
        var a = Board(me: UUID()), b = Board(me: UUID())
        var one = Card(x: 1); let two = Card(x: 2)
        for c in a.changes(title: "Trip", items: [one, two]) { b.apply(c) }
        same(a, b)
        one.x = 9
        let moved = b.changes(title: "Trip", items: [two, one])
        for c in moved { a.apply(c) }
        same(a, b)
        XCTAssertEqual(a.items, [two, one])
        XCTAssertTrue(b.changes(title: "Trip", items: [two, one]).isEmpty, "Nothing new, nothing sent")
    }

    /// Everyone does something at once, and the changes arrive in any order, twice.
    func testEveryCopyEndsUpTheSame() {
        for seed in 0..<200 {
            var random = Seeded(UInt64(seed + 1))
            var boards = (0..<3).map { _ in Board(me: UUID()) }
            let start = boards[0].changes(title: "", items: (0..<4).map { Card(x: $0) })
            for i in 1..<3 { for c in start { boards[i].apply(c) } }
            var sent: [Board.Change] = []
            for i in 0..<3 {
                for _ in 0..<4 {
                    var items = boards[i].items
                    switch Int.random(in: 0..<4, using: &random) {
                    case 0: items.append(Card(x: 100 + i))
                    case 1 where !items.isEmpty: items.remove(at: Int.random(in: 0..<items.count, using: &random))
                    case 2: items.shuffle(using: &random)
                    default: if !items.isEmpty { items[Int.random(in: 0..<items.count, using: &random)].x += 10 }
                    }
                    sent += boards[i].changes(title: "\(Int.random(in: 0..<3, using: &random))", items: items)
                }
            }
            for i in 0..<3 { for c in (sent + sent).shuffled(using: &random) { boards[i].apply(c) } }
            same(boards[0], boards[1]); same(boards[1], boards[2])
        }
    }

    /// Worked on apart, then together again: both sides' work is there, and what was removed stays gone.
    func testMeetingAgain() throws {
        var a = Board(me: UUID()), b = Board(me: UUID())
        let one = Card(x: 1), two = Card(x: 2), three = Card(x: 3), four = Card(x: 4)
        for c in a.changes(title: "T", items: [one, two]) { b.apply(c) }
        b = try JSONDecoder().decode(Board.self, from: JSONEncoder().encode(b))
        _ = a.changes(title: "T", items: [two, three])
        _ = b.changes(title: "T", items: [one, two, four])
        let fromA = a.everything, fromB = b.everything
        for c in fromB { a.apply(c) }
        for c in fromA { b.apply(c) }
        same(a, b)
        XCTAssertEqual(Set(a.items.map(\.x)), [2, 3, 4])
    }

    func testInvite() {
        let i = LiveInvite(board: UUID())
        XCTAssertEqual(LiveInvite(" " + i.text + "\n"), i)
        XCTAssertNotEqual(LiveInvite(board: i.board).key, i.key)
        for bad in ["", "browsa://easel/\(i.board)", "https://easel/join/\(i.board)/" + String(repeating: "a", count: 32), i.text.dropLast() + "", i.text.dropLast() + "g"] { XCTAssertNil(LiveInvite(bad), bad) }
        XCTAssertFalse(i.text.contains(i.name))
    }

    /// Three real connections on this Mac: what one guest says reaches the host and the other guest, and a wrong key gets nowhere.
    @MainActor func testRoom() async throws {
        let invite = LiveInvite(board: UUID())
        let host = LiveRoom(invite, isHost: true), a = LiveRoom(invite, isHost: false), b = LiveRoom(invite, isHost: false)
        defer { host.close(); a.close(); b.close() }
        host.hostOnly = [9]
        var heard: [String: [String]] = [:], joined = 0
        host.onJoin = { _ in joined += 1 }
        for (name, room) in [("host", host), ("a", a), ("b", b)] { room.onMessage = { k, d, _ in heard[name, default: []].append("\(k)\(String(decoding: d, as: UTF8.self))") } }
        host.start(); a.start(); b.start()
        for _ in 0..<100 where joined < 2 { try await Task.sleep(for: .milliseconds(100)) }
        guard joined == 2 else { throw XCTSkip("This Mac doesn't let the tests use the local network") }
        // What only the host may say, from a guest: nobody hears it.
        a.send(9, Data("stop".utf8))
        a.send(7, Data("hello".utf8))
        host.send(8, Data(repeating: 65, count: 3_000_000))
        for _ in 0..<50 where heard["b"]?.count != 2 || heard["a"]?.count != 1 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(heard["host"], ["7hello"])
        XCTAssertEqual(heard["b"].map { Set($0.map(\.count)) }, [6, 3_000_001])
        XCTAssertEqual(heard["a"]?.count, 1, "Not told what it said itself")
        a.close()
        // The right name, another key.
        let port = try XCTUnwrap(host.port)
        let wrong = NWConnection(host: "127.0.0.1", port: port, using: LiveInvite(board: invite.board).parameters)
        var opened = false
        wrong.stateUpdateHandler = { s in if case .ready = s { MainActor.assumeIsolated { opened = true } } }
        wrong.start(queue: .main)
        try await Task.sleep(for: .seconds(1.5))
        wrong.cancel()
        XCTAssertFalse(opened); XCTAssertEqual(joined, 2)
    }
}

private struct Seeded: RandomNumberGenerator {
    var s: UInt64
    init(_ s: UInt64) { self.s = s }
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s; z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
}
