#if os(iOS)
import Foundation
import Suggest

// What Browsa Sync needs from the iPhone's state owner, beyond its public state. `SyncWiring` makes
// `BrowserState` a sync host with these; nothing here runs while Sync is off.

extension BrowserState {
    /// Applies a change from another device in place, by calling `merge` (`SnapshotUpdate.apply(to:)`) on the live
    /// state, then tidies up around it: a Space whose shown tab went away shows the next one by the usual close
    /// rule, pages of tabs that went away (or to the archive) are let go, and the current Space is repaired if it
    /// was deleted. `remap` (old Space id to new, from a first join) keeps the current Space and the one to go
    /// back to from Private. Synchronous: nothing can slip in between.
    ///
    /// `merge` is told which tabs have a live page: an address from another device for one of those waits in
    /// `pendingRemoteLoads` and the tab keeps describing the page in front of the user until it loads.
    public func applyRemote(remap: [UUID: UUID] = [:], _ merge: (inout [Space], inout [BrowserTab], inout [Favorite], inout [SavedSite],
                                      inout BrowserSettings, Set<UUID>) -> SnapshotMerge.Result) -> SnapshotMerge.Result {
        // What each Space shows now, and its Today list, to pick a successor from afterwards.
        var shown: [UUID: (tab: BrowserTab, today: [BrowserTab])] = [:]
        for space in regularSpaces {
            if let tab = space.selectedTab { shown[space.id] = (tab, space.today) }
        }

        var spaces = self.spaces, archive = self.archive, favorites = self.favorites
        var saved = self.saved, settings = self.settings
        let result = merge(&spaces, &archive, &favorites, &saved, &settings, pool.liveTabIDs)
        for (id, page) in result.deferredPages { pendingRemoteLoads[id] = page }
        if spaces.map(ObjectIdentifier.init) != self.spaces.map(ObjectIdentifier.init) { self.spaces = spaces }
        if archive.map(ObjectIdentifier.init) != self.archive.map(ObjectIdentifier.init) { self.archive = archive }
        if favorites != self.favorites { self.favorites = favorites }
        if saved != self.saved { self.saved = saved }
        if settings != self.settings { self.settings = settings }

        for (spaceID, entry) in shown {
            let spaceID = remap[spaceID] ?? spaceID
            guard let space = self.spaces.first(where: { $0.id == spaceID }),
                  !space.allTabs.contains(where: { $0.id == entry.tab.id }) else { continue }
            let present = Set(space.allTabs.map(\.id))
            let next = CloseRules.successor(of: entry.tab, today: entry.today, in: space,
                                            previousSelection: selection.previous[space.id],
                                            isAvailable: { present.contains($0.id) })
            selection.show(next, in: space)
        }

        // Pages of tabs no longer in a Space (gone, or archived) go; a gone tab's picture goes too.
        for id in result.removedOpenTabIDs.union(result.removedTabIDs) {
            cancelPrompts(for: id)
            pool.remove(id)
            pendingRemoteLoads[id] = nil
        }
        if let thumbnailStore {
            for id in result.removedTabIDs {
                thumbnails[id] = nil
                Task.detached(priority: .utility) { thumbnailStore.remove(id) }
            }
        }
        if let new = remap[selectedSpaceID] { selectedSpaceID = new }
        if let old = spaceBeforePrivate, let new = remap[old] { spaceBeforePrivate = new }
        if !self.spaces.contains(where: { $0.id == selectedSpaceID }), let first = regularSpaces.first {
            selectedSpaceID = first.id
        }
        return result
    }

    /// Tabs whose address came from another device. A tab with no live page already has the address: its page
    /// loads it when it's made. A live page (its address waiting in `pendingRemoteLoads`) follows now if it's on
    /// screen and nobody is typing (in the address editor or a field on the page); otherwise the next time its
    /// tab is shown.
    public func showRemotePages(_ tabIDs: Set<UUID>) {
        for id in tabIDs where pendingRemoteLoads[id] != nil {
            guard let session = pool.existingSession(for: id) else { continue }
            guard currentTab?.id == id, !isNewTabSheetPresented else { continue }
            Task { [weak self] in
                guard !(await session.hasFocusedField()) else { return }
                self?.loadPendingRemotePage(id)
            }
        }
    }

    /// On coming back to the foreground: the tab on screen follows an address that arrived while someone was
    /// typing on its page.
    public func loadPendingRemotePageOnScreen() {
        guard let tab = currentTab, pendingRemoteLoads[tab.id] != nil, !isNewTabSheetPresented else { return }
        loadPendingRemotePage(tab.id)
    }

    /// The tab takes the waiting address as its page starts loading it.
    private func loadPendingRemotePage(_ id: UUID) {
        guard let page = pendingRemoteLoads.removeValue(forKey: id), let session = pool.existingSession(for: id) else { return }
        session.tab.takePage(page)
        remoteLoads.started(id)
        pageObserver?.remoteLoadStarted(tabID: id)
        session.loadRemotePage(page.url)
    }

    /// `session(for:)` for a tab waiting for a remote address: a page made now (the old one was let go) loads it
    /// by itself, once the tab has taken it; a live one is told to (after the view update that asked for it).
    func sessionLoadingRemotePage(for tab: BrowserTab) -> TabSession {
        guard pool.existingSession(for: tab.id) != nil else {
            if let page = pendingRemoteLoads.removeValue(forKey: tab.id) {
                tab.takePage(page)
                pageObserver?.remoteLoadStarted(tabID: tab.id)
            }
            return pool.session(for: tab, browser: self)
        }
        let session = pool.session(for: tab, browser: self)
        let id = tab.id
        Task { [weak self] in self?.loadPendingRemotePage(id) }
        return session
    }
}
#endif
