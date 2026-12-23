import AppKit
import BrowserCore
import Sync
import SyncWiring

/// The Mac's state owner as a Browsa Sync host (docs/sync.md). Nothing here runs while this Mac isn't signed in:
/// the coordinator calls in only while sync is running.
extension Library: SyncWiringHost {
    /// The state as it would be saved. After a failed load the coordinator decides whether sync may see it
    /// (`syncStateLoadFailed`).
    func syncSnapshot() -> BrowserSnapshot? { currentSnapshot() }

    var syncStateLoadFailed: Bool { stateLoadFailed }

    /// The Agent Space, tabs on the Chromium engine and tabs kept open here for a call another device closed stay
    /// on this Mac, besides the default device-only addresses.
    var syncExclusions: SyncExclusions {
        let webKit = engine.info.id
        var chromium = Set(controllers.values.filter { $0.engineID != webKit }.map(\.tab.id))
        if engineChooser != nil {
            for tab in allTabs where !chromium.contains(tab.id) && engine(for: tab, url: tab.url).info.id != webKit {
                chromium.insert(tab.id)
            }
        }
        return SyncExclusions(spaceIDs: Set([Preferences.agentSpaceID].compactMap { $0 }),
                              tabIDs: chromium.union(tabsKeptForCalls))
    }

    func syncApplyNow(_ update: SnapshotUpdate) -> SnapshotMerge.Result {
        // What each window shows, to pick successors from afterwards.
        let shown = windows.map { ($0, $0.syncShownBefore()) }
        let profilesBefore = Dictionary(uniqueKeysWithValues: allTabs.map { ($0.id, profile(for: $0)) })
        // Tabs in a call: another device closing or archiving one mustn't end the call.
        let calls = CallTabKeeper.places(in: self.spaces, isInCall: { $0.call != nil })

        var spaces = self.spaces, archive = self.archive, favorites = self.favorites
        var saved = syncSavedSites, settings = self.settings
        // Tabs with a live page keep describing it; their new addresses wait until the page loads them.
        let result = update.apply(to: &spaces, archive: &archive, favorites: &favorites, saved: &saved, settings: &settings,
                                  livePages: Set(controllers.keys))
        for (id, page) in result.deferredPages { pendingRemoteLoads[id] = page }
        let kept = calls.isEmpty ? [] : CallTabKeeper.keep(calls, removedOpenTabIDs: result.removedOpenTabIDs,
                                                          spaces: spaces, archive: &archive)
        if spaces.map(ObjectIdentifier.init) != self.spaces.map(ObjectIdentifier.init) { self.spaces = spaces }
        if archive.map(ObjectIdentifier.init) != self.archive.map(ObjectIdentifier.init) { self.archive = archive }
        if favorites != self.favorites { self.favorites = favorites }
        syncSavedSites = saved
        if settings != self.settings { self.settings = settings }

        // Ids kept outside the snapshot follow a first join's new Space ids.
        let remap = update.remap.spaces
        if !remap.isEmpty { repointSpaces(remap) }

        for (window, before) in shown { window.syncApplied(shownBefore: before, remap: remap) }
        if !kept.isEmpty {
            // Kept here only from now on (never sent), so the call goes on; the user closes it when done.
            tabsKeptForCalls.formUnion(kept)
            activeWindow?.showToast("A tab in a call was closed on another device. It stays open here; nothing was lost.")
        }
        // Pages of tabs no longer in a Space (gone, or archived) go.
        for id in result.removedOpenTabIDs.union(result.removedTabIDs).subtracting(kept) {
            for w in windows { w.cancelPrompts(for: id) }
            unload(id)
            pendingRemoteLoads[id] = nil
        }
        // A tab now in a Space with another profile gets a new page there.
        for id in result.movedTabIDs {
            guard let tab = tab(id: id), let had = profilesBefore[id], had != profile(for: tab) else { continue }
            reloadIfProfileChanged(tab)
        }
        // A pin that came from another device, or went, while pins are shared here: every Space follows.
        if sharePinnedTabs() { scheduleSave() }
        return result
    }

    /// A tab with no live page already has its new address (its page loads it when made). A live page (its
    /// address waiting in `pendingRemoteLoads`) follows now if it's on screen and nobody is typing, else when its
    /// tab is next shown.
    func syncShowRemotePages(_ tabIDs: Set<UUID>) {
        for id in tabIDs where pendingRemoteLoads[id] != nil {
            guard let tab = tab(id: id), let controller = existingController(for: tab) else { continue }
            guard let window = window(showing: tab), !Self.isTypingInBrowsa(window) else { continue }
            Task { [weak self] in
                guard !(await controller.hasFocusedField()) else { return }
                self?.loadPendingRemotePage(id)
            }
        }
    }

    func syncSaveNow() async -> Bool { saveImmediately() }

    func syncAttach(_ coordinator: SyncCoordinator?) {
        syncCoordinator = coordinator
    }

    /// Loads the address that came from another device into the tab's live page, once. The tab takes the address
    /// (and title) now, as the page starts loading it.
    func loadPendingRemotePage(_ id: UUID) {
        guard let page = pendingRemoteLoads.removeValue(forKey: id), let tab = tab(id: id),
              let controller = existingController(for: tab) else { return }
        tab.takePage(page)
        remoteLoads.started(id)
        syncCoordinator?.remoteLoadStarted(tabID: id)
        controller.loadRemotePage(page.url)
    }

    /// One of Browsa's own text fields has the keys in this window (the address bar, find, a rename).
    private static func isTypingInBrowsa(_ window: Browser) -> Bool {
        guard let text = window.nsWindow?.firstResponder as? NSText else { return false }
        return text.isEditable
    }

    /// Space ids that changed in a first join, in what this Mac keeps outside the snapshot: the Agent Space id,
    /// Space Routing, the Pull Requests folders' organisations, and the Space for outside links.
    private func repointSpaces(_ remap: [UUID: UUID]) {
        if let agent = Preferences.agentSpaceID, let new = remap[agent] { Preferences.agentSpaceID = new }
        SpaceRouter.shared.repoint(remap)
        AirTrafficControl.shared.repoint(remap)
        var owners = gitHubOwners
        for (old, new) in remap {
            if let value = owners.removeValue(forKey: old), owners[new] == nil { owners[new] = value }
        }
        if owners != gitHubOwners { gitHubOwners = owners }
        if let id = settings.externalLinksSpaceID, let new = remap[id] { settings.externalLinksSpaceID = new }
    }
}
