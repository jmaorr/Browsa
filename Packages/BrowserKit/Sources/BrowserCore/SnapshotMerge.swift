import Foundation
import Suggest

// Applying a snapshot that sync produced onto the app's live objects, in place.
//
// The apps hold live, observed objects: `Space` and `BrowserTab` instances that web views, the Mac's tab
// controllers, per-window selection and split views are tied to, with state that is never saved (`openerID`,
// loading, calls, media, zoom...). A remote change must not replace those objects. This matches by id, keeps
// every object that still exists, and writes only the synced fields onto it. Both apps call it from their
// `SyncHost.syncApply`.

extension BrowserSettings {
    /// The settings that have one value on every device (Browsa Sync's synced settings). Everything else in
    /// `BrowserSettings` is per device.
    public mutating func copySyncedFields(from other: BrowserSettings) {
        searchEngine = Self.keepingKey(other.searchEngine, local: searchEngine)
        remoteSuggestions = other.remoteSuggestions
        archiveAfterHours = other.archiveAfterHours
        blockContent = other.blockContent
        filterGroups = other.filterGroups
        declineCookieBanners = other.declineCookieBanners
        cleanLinks = other.cleanLinks
        blockingDisabledHosts = other.blockingDisabledHosts
        externalLinksSpaceID = other.externalLinksSpaceID
        newTabsBelowCurrent = other.newTabsBelowCurrent
        siteDesktopOverrides = other.siteDesktopOverrides
    }

    /// A Brave key is per device: the engine comes from `other`, a key this device already has stays.
    private static func keepingKey(_ engine: SearchEngine, local: SearchEngine) -> SearchEngine {
        if case .brave = engine, case .brave = local { return local }
        return engine
    }
}

/// How sync treats a tab's last-active time.
public enum LastActive {
    /// The sync server lowers device times more than this far ahead of its clock.
    public static let allowance: TimeInterval = 5 * 60

    /// A time further ahead than the server would keep: this device's clock runs fast.
    public static func isFromAFastClock(_ date: Date, now: Date = .now) -> Bool {
        date > now.addingTimeInterval(allowance)
    }
}

@MainActor
public enum SnapshotMerge {
    public struct Result: Equatable, Sendable {
        /// Tabs that are new here.
        public var addedTabIDs: Set<UUID> = []
        /// Tabs that went to another Space, section or folder (the archive counts as a section).
        public var movedTabIDs: Set<UUID> = []
        /// Tabs that are gone altogether.
        public var removedTabIDs: Set<UUID> = []
        /// Tabs that were in a Space (pinned or Today) and no longer are: gone, or archived. If one is on screen,
        /// close it and pick the successor by the usual close rule.
        public var removedOpenTabIDs: Set<UUID> = []
        /// Tabs whose address came from another device.
        public var remotePageTabIDs: Set<UUID> = []
        /// Of those, tabs with a live page (`livePages`): the address and title from the other device, not yet
        /// written to the tab. The tab keeps describing the page in front of the user until the app loads this
        /// address into it, and only then takes it (and clears its `interactionState`).
        public var deferredPages: [UUID: Page] = [:]
        public var addedSpaceIDs: Set<UUID> = []
        public var removedSpaceIDs: Set<UUID> = []
        public init() {}
    }

    /// An address and title waiting to be loaded into a live page.
    public struct Page: Equatable, Sendable {
        public var url: URL
        public var title: String
        public init(url: URL, title: String) {
            self.url = url
            self.title = title
        }
    }

    /// Applies `snapshot` onto the live state, by id.
    ///
    /// For a tab that already exists only these are written: pinned or not, `lastActive`, `favoriteID`,
    /// `customTitle`, and, if its id is in `remotePages`, its address and title (and then its `interactionState`
    /// is cleared, so a restore can't bring the old page back). Never `interactionState` otherwise, `windowKey`,
    /// `openerID` or any live state. For a Space: name, symbol, colour, theme, appearance, its tabs' order and its
    /// pinned layout; never the selection, the sidebar or the profile. Private Spaces are left alone and kept last.
    /// Settings: only the synced ones. Favourites and saved sites are values and are replaced.
    ///
    /// `livePages`: tabs whose page is alive. A remote address for one of these isn't written to the tab (its
    /// address bar would describe a page that isn't there yet); it goes in `Result.deferredPages` instead.
    @discardableResult
    public static func apply(_ snapshot: BrowserSnapshot, to spaces: inout [Space], archive: inout [BrowserTab],
                             favorites: inout [Favorite], saved: inout [SavedSite], settings: inout BrowserSettings,
                             remotePages: Set<UUID> = [], livePages: Set<UUID> = []) -> Result {
        var result = Result()

        // Where every live tab is now, and the objects by id.
        enum Spot: Equatable { case pinned(UUID, UUID?), today(UUID), archive }
        var tabs: [UUID: BrowserTab] = [:]
        var before: [UUID: Spot] = [:]
        for space in spaces where !space.isPrivate {
            let tree = space.pinnedTree
            for tab in space.pinned {
                tabs[tab.id] = tab
                before[tab.id] = .pinned(space.id, PinnedOutline.path(of: tab.id, in: tree)?.last)
            }
            for tab in space.today { tabs[tab.id] = tab; before[tab.id] = .today(space.id) }
        }
        for tab in archive { tabs[tab.id] = tab; before[tab.id] = .archive }
        let openBefore = Set(spaces.filter { !$0.isPrivate }.flatMap { $0.pinned + $0.today }.map(\.id))

        func tab(_ r: TabRecord) -> BrowserTab {
            guard let t = tabs[r.id] else {
                result.addedTabIDs.insert(r.id)
                let t = BrowserTab(r)
                tabs[r.id] = t
                return t
            }
            if t.isPinned != r.isPinned { t.isPinned = r.isPinned }
            // Never lowered (the later time wins), except a time from a clock running fast.
            if r.lastActive > t.lastActive || (r.lastActive != t.lastActive && LastActive.isFromAFastClock(t.lastActive)) {
                t.lastActive = r.lastActive
            }
            if t.favoriteID != r.favoriteID { t.favoriteID = r.favoriteID }
            if t.customTitle != r.customTitle { t.customTitle = r.customTitle }
            if remotePages.contains(r.id), livePages.contains(r.id), let url = r.url {
                if t.url != url {
                    result.deferredPages[r.id] = Page(url: url, title: r.title)
                    result.remotePageTabIDs.insert(r.id)
                }
            } else if remotePages.contains(r.id) {
                if t.url != r.url {
                    t.url = r.url
                    t.interactionState = nil
                    result.remotePageTabIDs.insert(r.id)
                }
                if t.title != r.title { t.title = r.title }
            }
            return t
        }

        let liveSpaces = Dictionary(spaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [Space] = []
        var after: [UUID: Spot] = [:]
        for record in snapshot.spaces {
            let space: Space
            if let existing = liveSpaces[record.id], !existing.isPrivate {
                space = existing
                if space.name != record.name { space.name = record.name }
                if space.symbol != record.symbol { space.symbol = record.symbol }
                if space.colorIndex != record.colorIndex { space.colorIndex = record.colorIndex }
                if space.themeHue != record.themeHue { space.themeHue = record.themeHue }
                if space.themeShade != record.themeShade { space.themeShade = record.themeShade }
                if space.appearance != record.appearance { space.appearance = record.appearance }
                if space.themeGrain != record.themeGrain { space.themeGrain = record.themeGrain }
                if space.themeMix != record.themeMix { space.themeMix = record.themeMix }
            } else {
                space = Space(id: record.id, name: record.name, symbol: record.symbol, colorIndex: record.colorIndex,
                              selectedTabID: record.selectedTabID, isSidebarOpen: record.isSidebarOpen)
                space.themeHue = record.themeHue
                space.themeShade = record.themeShade
                space.appearance = record.appearance
                space.themeGrain = record.themeGrain
                space.themeMix = record.themeMix
                space.profileID = record.profileID
                // Folders in Today aren't synced, so only a Space new here takes them: one joining an account's
                // Space of the same name brings its own.
                space.todayFolders = record.todayFolders ?? []
                result.addedSpaceIDs.insert(record.id)
            }
            let pinned = record.pinned.map(tab)
            let today = record.today.map(tab)
            if pinned.map(ObjectIdentifier.init) != space.pinned.map(ObjectIdentifier.init) { space.pinned = pinned }
            if today.map(ObjectIdentifier.init) != space.today.map(ObjectIdentifier.init) { space.today = today }
            let layout = record.pinnedLayout ?? []
            if layout != space.pinnedLayout { space.pinnedLayout = layout }
            let tree = space.pinnedTree
            for t in pinned { after[t.id] = .pinned(space.id, PinnedOutline.path(of: t.id, in: tree)?.last) }
            for t in today { after[t.id] = .today(space.id) }
            next.append(space)
        }
        let newArchive = snapshot.archive.map(tab)
        for t in newArchive { after[t.id] = .archive }
        if newArchive.map(ObjectIdentifier.init) != archive.map(ObjectIdentifier.init) { archive = newArchive }

        // Private Spaces are never in a snapshot: they stay, last.
        next += spaces.filter(\.isPrivate)
        result.removedSpaceIDs = Set(spaces.filter { !$0.isPrivate }.map(\.id)).subtracting(next.map(\.id))
        if next.map(ObjectIdentifier.init) != spaces.map(ObjectIdentifier.init) { spaces = next }

        for (id, spot) in before {
            guard let now = after[id] else { result.removedTabIDs.insert(id); continue }
            if now != spot { result.movedTabIDs.insert(id) }
        }
        let openAfter = Set(next.filter { !$0.isPrivate }.flatMap { $0.pinned + $0.today }.map(\.id))
        result.removedOpenTabIDs = openBefore.subtracting(openAfter)

        if favorites != snapshot.favorites { favorites = snapshot.favorites }
        let newSaved = snapshot.saved ?? []
        if saved != newSaved { saved = newSaved }
        if let synced = snapshot.settings {
            var s = settings
            s.copySyncedFields(from: synced)
            if s != settings { settings = s }
        }
        return result
    }
}
