import Foundation
import Testing
@testable import Sync

/// A clock that only moves when the test says so.
final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by d: Duration) -> Instant { Instant(offset: offset + d) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
    }

    private let lock = NSLock()
    private var current = Instant(offset: .zero)
    private var sleepers: [Int: (deadline: Instant, resume: CheckedContinuation<Void, any Error>)] = [:]
    private var nextID = 0

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = lock.withLock { nextID += 1; return nextID }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let ready = lock.withLock { () -> Bool in
                    if deadline <= current { return true }
                    sleepers[id] = (deadline, c)
                    return false
                }
                if ready { c.resume() }
            }
        } onCancel: {
            let c = lock.withLock { sleepers.removeValue(forKey: id)?.resume }
            c?.resume(throwing: CancellationError())
        }
    }

    func advance(by d: Duration) async {
        let due = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            current = current.advanced(by: d)
            let ready = sleepers.filter { $0.value.deadline <= current }
            for k in ready.keys { sleepers[k] = nil }
            return ready.map(\.value.resume)
        }
        for c in due { c.resume() }
        for _ in 0..<20 { await Task.yield() }
    }

    var sleeperCount: Int { lock.withLock { sleepers.count } }
}

@MainActor @Suite struct NavigationTests {
    @Test func onlyUserStartedNavigationIsSentAndNotTheEchoOfARemotePage() {
        var sender = PageSender()
        let tab = UUID()
        #expect(sender.shouldSend(tabID: tab, userInitiated: true))
        #expect(!sender.shouldSend(tabID: tab, userInitiated: false))
        sender.noteRemotePage(tabID: tab)
        #expect(!sender.shouldSend(tabID: tab, userInitiated: true))   // the load (and its redirects) that sync caused
        sender.userNavigated(tabID: tab)
        #expect(sender.shouldSend(tabID: tab, userInitiated: true))
    }

    @Test func theDebouncerWaitsForQuietAndRestartsOnEachCall() async {
        let clock = ManualClock()
        let debouncer = Debouncer<String>(delay: .milliseconds(1500), clock: clock)
        var fired: [String] = []
        debouncer.call("tab") { fired.append("first") }
        await settle(clock, 1)
        await clock.advance(by: .milliseconds(1000))
        #expect(fired.isEmpty)
        debouncer.call("tab") { fired.append("second") }   // a redirect: the wait starts again
        await settle(clock, 1)
        await clock.advance(by: .milliseconds(1000))
        #expect(fired.isEmpty)
        await clock.advance(by: .milliseconds(600))
        #expect(fired == ["second"])
        #expect(debouncer.pendingKeys.isEmpty)
    }

    @Test func cancellingDropsTheWait() async {
        let clock = ManualClock()
        let debouncer = Debouncer<Int>(delay: .seconds(1), clock: clock)
        var fired = false
        debouncer.call(1) { fired = true }
        await settle(clock, 1)
        debouncer.cancel(1)
        await clock.advance(by: .seconds(2))
        #expect(!fired)
    }

    /// Waits until the debouncer's task has started sleeping on the clock.
    func settle(_ clock: ManualClock, _ sleepers: Int) async {
        for _ in 0..<1000 where clock.sleeperCount < sleepers { await Task.yield() }
    }
}
