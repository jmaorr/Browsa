import Foundation

// Where tabs go when they open, which tab follows a close, bringing closed tabs back, the
// archive, and when an inactive tab is unloaded. The Mac's rules, shared with iOS. Where the Mac
// has more than one window, its per-window facts come in as arguments (which tabs a window lists,
// which are on screen anywhere), so iOS, with one window, simply leaves them out.

// MARK: - Opening

/// The tab a run of links last opened from `opener`, so the next one goes after it.
public struct LinkRun: Equatable, Sendable {
    public var opener: UUID
    public var last: UUID
}

/// Where new tabs land in Today. Keep one per app and tell it when the selection changes.
@MainActor
public struct TabPlacement {
    /// The run of links open now. Forgotten once you move to another tab, as in Chrome and Firefox.
    public private(set) var linkRun: LinkRun?

    public init() {}

    /// Where a tab opened from `opener` goes in Today: just after the opener, or after the last tab
    /// it opened while you stayed on it, so links keep the order you opened them in. Pinned tabs and
    /// favourite tiles aren't in the Today list, so their links start at the top of it.
    public func indexForChild(of opener: BrowserTab, in space: Space) -> Int {
        if let run = linkRun, run.opener == opener.id,
           let i = space.today.firstIndex(where: { $0.id == run.last }) { return i + 1 }
        if !opener.isPinned, opener.favoriteID == nil,
           let i = space.today.firstIndex(where: { $0.id == opener.id }) { return i + 1 }
        return 0
    }

    /// Where a new tab goes. A tab you asked for (`asNewTab`: ⌘T, the plus button, Return in the new tab
    /// field) goes just under the current tab, as its child so a run of them keeps order, when "New tabs
    /// open below the current tab" is on, it opens in the Space you're in, and a private tab wasn't asked
    /// for. Everything else goes to the top of Today (index 0, no opener).
    ///
    /// `privateRequested` is the request, not the Space: as on the Mac, a plain new tab while you're in
    /// the Private Space (which makes a private tab) still goes under the current one there.
    public func newTabSpot(asNewTab: Bool, belowCurrent: Bool, privateRequested: Bool, target: Space,
                           currentSpace: Space, current: BrowserTab?) -> (index: Int, opener: BrowserTab?) {
        guard asNewTab, belowCurrent, !privateRequested, target.id == currentSpace.id, let current else { return (0, nil) }
        return (indexForChild(of: current, in: target), current)
    }

    /// Puts a new tab into Today at `index`. With an opener, the tab remembers it (closing goes back
    /// there) and joins its run of links.
    public mutating func place(_ tab: BrowserTab, in space: Space, at index: Int, opener: BrowserTab?) {
        var index = min(max(index, 0), space.today.count)
        // Between a folder's tabs: below the folder instead, where the sidebar shows it.
        while index > 0, index < space.today.count, let folder = space.today[index].todayFolderID,
              folder == space.today[index - 1].todayFolderID, tab.todayFolderID != folder { index += 1 }
        space.today.insert(tab, at: index)
        if let opener {
            tab.openerID = opener.id
            linkRun = LinkRun(opener: opener.id, last: tab.id)
        }
    }

    /// The window moved to another tab: a run of links from the old one is over.
    public mutating func selectionChanged(to tabID: UUID?) {
        if let run = linkRun, run.opener != tabID { linkRun = nil }
    }
}

// MARK: - Closing

@MainActor
public enum CloseRules {
    /// The tab to show after `tab` closes (or leaves), when it's the one on screen.
    ///
    /// A pinned tab only unloads: nothing replaces it. Otherwise, if you came straight to the tab
    /// from the one that opened it (a link, a sign-in popup), back to that one, like Chrome and
    /// Firefox. Otherwise Arc's rule: the tab below in `today`, then above, then the last pinned tab.
    ///
    /// - today: the Today list as this window shows it (the Mac's per-window list, favourite tabs included).
    /// - previousSelection: the tab this window showed in the Space before `tab`.
    /// - isAvailable: false for tabs that can't be shown here (on screen in another window).
    /// - isListed: false for tabs this window doesn't list.
    public static func successor(of tab: BrowserTab, today: [BrowserTab], in space: Space,
                                 previousSelection: UUID?,
                                 isAvailable: (BrowserTab) -> Bool = { _ in true },
                                 isListed: (BrowserTab) -> Bool = { _ in true }) -> BrowserTab? {
        guard !tab.isPinned, let i = today.firstIndex(where: { $0.id == tab.id }) else { return nil }
        func free(_ t: BrowserTab) -> Bool { isAvailable(t) && t.id != tab.id }
        if let openerID = tab.openerID, previousSelection == openerID,
           let opener = space.allTabs.first(where: { $0.id == openerID }), free(opener), isListed(opener) {
            return opener
        }
        return today[(i + 1)...].first(where: free)
            ?? today[..<i].reversed().first(where: free)
            ?? space.pinned.last(where: free)
    }
}

// MARK: - Back

@MainActor
public enum BackRules {
    /// The tab to go back to from the first page of `tab`: the one whose link or popup opened it. Not for a tab you
    /// opened yourself, nor one you've since pinned, which Back would have to leave open.
    public static func opener(of tab: BrowserTab, in tabs: [BrowserTab]) -> BrowserTab? {
        guard tab.isOpenedByLink, !tab.isPinned, tab.favoriteID == nil, let id = tab.openerID, id != tab.id else { return nil }
        return tabs.first { $0.id == id }
    }
}

// MARK: - Recently closed

/// Where a closed tab sat in its Space's Today list.
public struct ClosedPlace: Equatable, Sendable {
    public let spaceID: UUID
    public let index: Int
    /// The tab just above it, if any.
    public let after: UUID?

    public init(spaceID: UUID, index: Int, after: UUID?) {
        self.spaceID = spaceID
        self.index = index
        self.after = after
    }
}

/// Tabs closed this session, newest last, for ⇧⌘T, with where each sat. In memory only.
@MainActor
public struct RecentlyClosed {
    public static let limit = 30
    public private(set) var tabs: [BrowserTab] = []
    private var places: [UUID: ClosedPlace] = [:]

    public init() {}

    /// Only ordinary tabs with a page are kept: never private tabs, and pinned tabs only unload.
    public static func shouldRemember(_ tab: BrowserTab) -> Bool {
        !tab.isPrivate && !tab.isPinned && tab.url != nil
    }

    /// Call while the tab is still in `space`'s Today list, so its place can be measured.
    public mutating func remember(_ tab: BrowserTab, in space: Space?) {
        guard Self.shouldRemember(tab) else { return }
        tabs.append(tab)
        if let space, let index = space.today.firstIndex(where: { $0.id == tab.id }) {
            places[tab.id] = ClosedPlace(spaceID: space.id, index: index,
                                         after: index > 0 ? space.today[index - 1].id : nil)
        }
        if tabs.count > Self.limit { places[tabs.removeFirst().id] = nil }
    }

    /// The last closed tab, and where it sat.
    public mutating func pop() -> (tab: BrowserTab, place: ClosedPlace?)? {
        guard let tab = tabs.popLast() else { return nil }
        return (tab, places.removeValue(forKey: tab.id))
    }

    public mutating func removeAll() {
        tabs.removeAll()
        places.removeAll()
    }

    /// Where a closed tab goes back to in `space`: after the tab that was above it, else its old
    /// position; the top if it was first, or closed in another Space.
    public static func reopenIndex(for place: ClosedPlace?, in space: Space) -> Int {
        guard let place, place.spaceID == space.id else { return 0 }
        if let after = place.after, let i = space.today.firstIndex(where: { $0.id == after }) { return i + 1 }
        return place.after == nil ? 0 : min(place.index, space.today.count)
    }

    /// The tab to put back: the same tab, keeping its id, so a tab placed after it (`ClosedPlace.after`),
    /// tabs it opened (`openerID`) and a split it was in still find it. Only the tab that opened it is
    /// forgotten, as on the Mac. (Sync revives a deleted id when it's created again, so no new id is
    /// needed.)
    public static func revived(_ tab: BrowserTab) -> BrowserTab {
        tab.openerID = nil
        return tab
    }
}

// MARK: - Offloading

/// Whether a tab's live page can be let go without disrupting what the person is doing.
public enum TabOffloadStatus: Equatable, Sendable {
    case ready
    case alreadyOffloaded
    case onScreen
    case pictureInPicture
    case otherEngine
    /// A call, playing audio, or unsaved input would be lost.
    case busy
}

public enum TabOffloadRules {
    /// The reason a manual offload is allowed or refused. `isLoaded` means a live page exists,
    /// not merely that the tab has an address. The guards are ordered so the help names the most
    /// immediate reason when more than one applies. `allowsOnScreen` is for pinned and favourite
    /// tabs, whose offload moves their windows off the page before releasing it.
    public static func status(isLoaded: Bool, isOnScreen: Bool, isPictureInPicture: Bool,
                              usesDefaultEngine: Bool, isBusy: Bool,
                              allowsOnScreen: Bool = false) -> TabOffloadStatus {
        guard isLoaded else { return .alreadyOffloaded }
        // An ordinary on-screen page is recreated by its view immediately, so unloading it saves nothing.
        if !allowsOnScreen { guard !isOnScreen else { return .onScreen } }
        guard !isPictureInPicture else { return .pictureInPicture }
        guard usesDefaultEngine else { return .otherEngine }
        guard !isBusy else { return .busy }
        return .ready
    }
}

// MARK: - Archive

/// A choice for "Archive Today tabs after".
public struct ArchivePeriod: Identifiable, Equatable, Sendable {
    public let hours: Double
    public let title: String
    public var id: Double { hours }
}

@MainActor
public enum ArchiveRules {
    /// "Never": the value saved for it. iOS has always saved this, so it's kept.
    public nonisolated static let never = Double.greatestFiniteMagnitude
    public nonisolated static let defaultHours = 12.0
    /// The archive keeps this many tabs, newest first.
    public nonisolated static let limit = 500

    /// The one list of choices for both apps.
    public nonisolated static let periods: [ArchivePeriod] = [
        ArchivePeriod(hours: 6, title: String(localized: "6 hours")), ArchivePeriod(hours: 12, title: String(localized: "12 hours")),
        ArchivePeriod(hours: 24, title: String(localized: "24 hours")), ArchivePeriod(hours: 48, title: String(localized: "48 hours")),
        ArchivePeriod(hours: 168, title: String(localized: "7 days")), ArchivePeriod(hours: 720, title: String(localized: "30 days")),
        ArchivePeriod(hours: never, title: String(localized: "Never")),
    ]

    /// Hours as a whole number for text ("…for 12 hours"), or nil for Never and anything too big to
    /// count (converting those to Int would crash).
    public nonisolated static func wholeHours(_ hours: Double) -> Int? {
        guard hours.isFinite, hours >= 0, hours < 1_000_000 else { return nil }
        return Int(hours)
    }

    /// Whether a tab last used at `lastActive` has been left alone too long.
    public nonisolated static func isStale(lastActive: Date, now: Date, afterHours: Double) -> Bool {
        afterHours < never && now.timeIntervalSince(lastActive) > afterHours * 3600
    }

    /// Today tabs left alone too long, in their Today order. Never the Space's selected tab, nor any
    /// tab in `keeping` (on screen in some window), nor the Space's most recently used tab.
    ///
    /// The selection and what is on screen belong to one device, so with Sync another device cannot
    /// see them: an iPhone would archive the tab a Mac was keeping as a Space's selected one. The
    /// last-active times are shared, and a device's selected tab is nearly always the newest, so
    /// keeping the newest protects it from every device. It also means archiving never empties a Space.
    public static func staleTabs(in space: Space, now: Date, afterHours: Double, keeping: Set<UUID> = []) -> [BrowserTab] {
        let newest = space.today.max { $0.lastActive < $1.lastActive }?.id
        return space.today.filter {
            !keeping.contains($0.id) && $0.id != space.selectedTabID && $0.id != newest
                && isStale(lastActive: $0.lastActive, now: now, afterHours: afterHours)
        }
    }

    /// Moves every ordinary Space's stale Today tabs to the front of the archive, which keeps
    /// `limit`. Returns the tabs moved, so callers can unload their pages.
    @discardableResult
    public static func archiveStale(in spaces: [Space], archive: inout [BrowserTab], now: Date,
                                    afterHours: Double, keeping: Set<UUID> = []) -> [BrowserTab] {
        var moved: [BrowserTab] = []
        for space in spaces where !space.isPrivate {
            let stale = staleTabs(in: space, now: now, afterHours: afterHours, keeping: keeping)
            guard !stale.isEmpty else { continue }
            let ids = Set(stale.map(\.id))
            space.today.removeAll { ids.contains($0.id) }
            archive.insert(contentsOf: stale, at: 0)
            moved += stale
        }
        archive = Array(archive.prefix(limit))
        return moved
    }
}

// MARK: - Unloading

/// A choice for "Unload inactive tabs after".
public struct UnloadPeriod: Identifiable, Equatable, Sendable {
    public let minutes: Double
    public let title: String
    public var id: Double { minutes }
}

/// When a tab you haven't looked at for a while is unloaded to free memory (the Mac's Settings ›
/// Tabs & Windows). Unloading lets a page go but keeps the tab: its back/forward list and scroll
/// position stay on it, and the page reloads when the tab is shown again, so only the page's
/// memory and its background work (timers, sockets, a paused video) are lost.
///
/// A preference of the device, not synced: how much memory it can spare is the device's own
/// business, and the iPhone, which keeps six pages at most anyway, has no use for it.
public enum UnloadRules {
    /// "Never" (no automatic unloading): the value saved for it.
    public static let never: Double = 0
    /// What a fresh Mac starts with: an hour.
    public static let defaultMinutes: Double = 60
    /// The `UserDefaults` key the choice is stored under, in minutes.
    public static let preferencesKey = "unloadAfterMinutes"

    /// The one list of choices, shortest first and Never last.
    public static let periods: [UnloadPeriod] = [
        UnloadPeriod(minutes: 5, title: String(localized: "5 minutes")),
        UnloadPeriod(minutes: 15, title: String(localized: "15 minutes")),
        UnloadPeriod(minutes: 30, title: String(localized: "30 minutes")),
        UnloadPeriod(minutes: 60, title: String(localized: "1 hour")),
        UnloadPeriod(minutes: 120, title: String(localized: "2 hours")),
        UnloadPeriod(minutes: 360, title: String(localized: "6 hours")),
        UnloadPeriod(minutes: never, title: String(localized: "Never")),
    ]

    /// A name for an unload-after value the picker's list doesn't offer (a later build's), or nil
    /// if the list has it.
    public static func unlistedTitle(_ minutes: Double) -> String? {
        guard !periods.contains(where: { $0.minutes == minutes }) else { return nil }
        let whole = Int(minutes)
        return whole % 60 == 0 && whole >= 120 ? String(localized: "\(whole / 60) hours")
            : (whole == 1 ? String(localized: "1 minute") : String(localized: "\(whole) minutes"))
    }

    /// Whether a tab last looked at at `lastActive` has been left alone too long. "Never" leaves
    /// every tab alone, however long it's been.
    public static func isIdle(lastActive: Date, now: Date, afterMinutes: Double) -> Bool {
        afterMinutes > never && now.timeIntervalSince(lastActive) > afterMinutes * 60
    }

    /// Reads a stored choice, falling back to `defaultMinutes` when nothing is stored. Any number
    /// is kept, even one this build's list doesn't offer (a later build's choice); a negative one,
    /// which no picker can make, is read as Never.
    public static func stored(_ defaults: UserDefaults) -> Double {
        guard let minutes = defaults.object(forKey: preferencesKey) as? Double else { return defaultMinutes }
        return minutes >= 0 ? minutes : never
    }

    public static func store(_ minutes: Double, in defaults: UserDefaults) {
        defaults.set(minutes, forKey: preferencesKey)
    }
}
