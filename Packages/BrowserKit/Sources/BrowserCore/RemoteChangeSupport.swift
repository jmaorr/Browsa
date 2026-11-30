import Foundation

// Small pieces both apps use when applying a change from another device (Browsa Sync). Nothing here runs while
// Sync is off.

extension BrowserTab {
    /// The tab takes an address that came from another device, as its page starts loading it: the address bar
    /// describes the new page from now on, and a restore can't bring the old one back.
    @MainActor
    public func takePage(_ page: SnapshotMerge.Page) {
        if url != page.url { url = page.url }
        if title != page.title { title = page.title }
        interactionState = nil
    }
}

extension BrowserSnapshot {
    /// The snapshot with addresses from other devices that are still waiting to be loaded into live pages: what
    /// `state.json` should hold, so a restart opens those tabs on the new address.
    public func withPendingPages(_ pages: [UUID: SnapshotMerge.Page]) -> BrowserSnapshot {
        guard !pages.isEmpty else { return self }
        func fix(_ records: [TabRecord]) -> [TabRecord] {
            records.map { r in
                guard let page = pages[r.id] else { return r }
                var r = r
                r.url = page.url
                r.title = page.title
                r.interactionState = nil
                return r
            }
        }
        var copy = self
        for i in copy.spaces.indices {
            copy.spaces[i].pinned = fix(copy.spaces[i].pinned)
            copy.spaces[i].today = fix(copy.spaces[i].today)
        }
        copy.archive = fix(copy.archive)
        return copy
    }
}

/// A change from another device must not end a call: a tab in a call that it removed (deleted, or archived) is put
/// back in its Space's Today list here, so its page and the call go on. The app keeps it on this device only (it
/// is excluded from sync from then on) and tells the user nothing was lost.
@MainActor
public enum CallTabKeeper {
    /// Where a tab in a call sat before the change: its Space, and its place in Today (pinned tabs go to the top).
    public struct Place: Sendable {
        public let tab: BrowserTab
        public let spaceID: UUID
        public let todayIndex: Int
    }

    /// The tabs in a call now (`isInCall`), and where they are.
    public static func places(in spaces: [Space], isInCall: (BrowserTab) -> Bool) -> [Place] {
        spaces.filter { !$0.isPrivate }.flatMap { space in
            (space.pinned + space.today).filter(isInCall).map { tab in
                Place(tab: tab, spaceID: space.id, todayIndex: space.today.firstIndex { $0.id == tab.id } ?? 0)
            }
        }
    }

    /// Puts back the tabs in `places` that `removedOpenTabIDs` took out of their Space. Returns their ids.
    @discardableResult
    public static func keep(_ places: [Place], removedOpenTabIDs: Set<UUID>, spaces: [Space],
                            archive: inout [BrowserTab]) -> Set<UUID> {
        var kept = Set<UUID>()
        for place in places where removedOpenTabIDs.contains(place.tab.id) {
            guard let space = spaces.first(where: { $0.id == place.spaceID && !$0.isPrivate })
                    ?? spaces.first(where: { !$0.isPrivate }) else { continue }
            archive.removeAll { $0.id == place.tab.id }
            let tab = place.tab
            tab.isPinned = false
            tab.favoriteID = nil
            space.today.insert(tab, at: min(place.todayIndex, space.today.count))
            kept.insert(tab.id)
        }
        return kept
    }
}

/// Addresses from other devices whose load has started in a live page but not yet committed. Until it commits the
/// page still holds the old page's back and forward list, which mustn't be saved as the state of a tab whose
/// address is already the new one (a restart would bring the old page back).
public struct RemoteLoadsInFlight: Sendable {
    private var ids: Set<UUID> = []
    public init() {}

    /// The app started loading the tab's remote address into its live page.
    public mutating func started(_ id: UUID) { ids.insert(id) }

    /// The tab's page committed a navigation (the remote load, or the user went elsewhere), or the page went.
    public mutating func ended(_ id: UUID) {
        if !ids.isEmpty { ids.remove(id) }
    }

    /// Whether the page's back and forward list may be saved as the tab's.
    public func mayKeepPageState(of id: UUID) -> Bool { ids.isEmpty || !ids.contains(id) }
}
