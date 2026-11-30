import Foundation

/// Decides which settled navigations are sent as a tab's `page` (design, "Tabs that navigate").
///
/// Only navigation the user started on this device is sent. A load the app makes because an address arrived
/// from another device (and any redirect it causes, a mobile site say) is not sent back: the app calls
/// `noteRemotePage` when it starts such a load, and the tab stays quiet until the user next navigates in it.
public struct PageSender: Sendable {
    private var remoteLoads: Set<UUID> = []

    public init() {}

    /// The app is loading an address that came from sync (`BuildReport.remotePages`) into this tab.
    public mutating func noteRemotePage(tabID: UUID) { remoteLoads.insert(tabID) }

    /// The user started a navigation in this tab (typed an address, clicked a link, went back or forward).
    public mutating func userNavigated(tabID: UUID) { remoteLoads.remove(tabID) }

    /// The tab closed; forget it.
    public mutating func forget(tabID: UUID) { remoteLoads.remove(tabID) }

    /// The main frame has settled (committed and stayed put; the app's `Debouncer` does the waiting). True when
    /// this should go to `SyncClient.sendPage`: the user started it and it isn't the result of a remote page.
    public func shouldSend(tabID: UUID, userInitiated: Bool) -> Bool {
        userInitiated && !remoteLoads.contains(tabID)
    }

    public func isShowingRemotePage(tabID: UUID) -> Bool { remoteLoads.contains(tabID) }
}

/// Runs an action once a key has been quiet for `delay`: each new call for the same key starts the wait again.
/// For the app's "address settled for about 1.5 seconds" rule. The clock is injected so tests don't wait.
@MainActor
public final class Debouncer<Key: Hashable & Sendable> {
    private let delay: Duration
    private let clock: any Clock<Duration>
    private var waiting: [Key: Task<Void, Never>] = [:]

    public init(delay: Duration = .milliseconds(1500), clock: any Clock<Duration> = ContinuousClock()) {
        self.delay = delay
        self.clock = clock
    }

    /// Schedules `action` for `key`, replacing anything already waiting for it.
    public func call(_ key: Key, _ action: @escaping @MainActor () -> Void) {
        waiting[key]?.cancel()
        let clock = clock, delay = delay
        waiting[key] = Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            self?.waiting[key] = nil
            action()
        }
    }

    /// Drops whatever is waiting for `key` (the tab closed, or a new navigation started).
    public func cancel(_ key: Key) {
        waiting[key]?.cancel()
        waiting[key] = nil
    }

    public var pendingKeys: Set<Key> { Set(waiting.keys) }
}
