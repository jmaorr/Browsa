import Foundation

// The Mac's rules, put together for an app with one window (iOS). Each Mac window keeps this state
// itself (`Browser.tabSelection`, `previousSelection`) and tells other windows when a tab leaves;
// with one window, a Space's `selectedTabID` is the window's selection, and these do the whole step.
// They live here, not in iOS's `BrowserState`, so the package tests cover them. Callers do what only
// they can (unloading pages, thumbnails, saving).

/// What one window is showing in each Space, and what it showed before: the single-window version of
/// the Mac's per-window selection.
@MainActor
public struct TabSelection {
    /// The tab each Space showed before the current one, by Space id. As on the Mac, this is the tab the
    /// selection last moved off, even one that was closed: it's only compared with a tab's opener.
    public private(set) var previous: [UUID: UUID] = [:]
    /// Where new tabs go, and the run of links being opened.
    public var placement = TabPlacement()

    public init() {}

    /// Shows `tab` in `space` (nil: nothing, as after closing a pinned tab). The tab shown before
    /// becomes the previous one, the Space remembers its tab, and a run of links ends if you moved
    /// off its opener. This is the Mac's `applySelection`.
    public mutating func show(_ tab: BrowserTab?, in space: Space) {
        if let old = space.selectedTabID, old != tab?.id { previous[space.id] = old }
        space.selectedTabID = tab?.id
        placement.selectionChanged(to: tab?.id)
    }

    /// `tab` is leaving `space` (closed, or moved elsewhere). If it was the one shown, shows the next
    /// one by `CloseRules.successor` and returns it; otherwise changes nothing and returns nil.
    @discardableResult
    public mutating func moveOff(_ tab: BrowserTab, in space: Space) -> BrowserTab? {
        guard space.selectedTabID == tab.id else { return nil }
        let next = CloseRules.successor(of: tab, today: space.today, in: space, previousSelection: previous[space.id])
        show(next, in: space)
        return next
    }
}

@MainActor
public enum OneWindowRules {
    /// Closes a tab: remembered for reopening (ordinary Today tabs only), the next tab shown if it was
    /// showing, and taken out of Today. A pinned tab stays pinned; the caller unloads its page, like Arc.
    /// Returns the Space it was in.
    @discardableResult
    public static func close(_ tab: BrowserTab, in spaces: [Space], selection: inout TabSelection,
                             closed: inout RecentlyClosed) -> Space? {
        let space = TabRules.space(containing: tab, in: spaces)
        closed.remember(tab, in: space)
        guard let space else { return nil }
        selection.moveOff(tab, in: space)
        space.today.removeAll { $0.id == tab.id }
        return space
    }

    /// Brings back the last closed tab into `target`'s Today, where it was. The caller shows it.
    public static func reopen(into target: Space, closed: inout RecentlyClosed, now: Date) -> BrowserTab? {
        guard let popped = closed.pop() else { return nil }
        let tab = RecentlyClosed.revived(popped.tab)
        tab.lastActive = now
        target.today.insert(tab, at: RecentlyClosed.reopenIndex(for: popped.place, in: target))
        return tab
    }

    /// "Move to <Space>": if it was showing, the old Space shows its next tab; the tab goes to the top
    /// of the other Space's Today. Returns false when the move isn't allowed.
    @discardableResult
    public static func move(_ tab: BrowserTab, to space: Space, in spaces: [Space], selection: inout TabSelection) -> Bool {
        guard let from = TabRules.space(containing: tab, in: spaces), TabRules.canMove(tab, from: from, to: space) else { return false }
        selection.moveOff(tab, in: from)
        return TabRules.move(tab, from: from, to: space)
    }

    /// Pins `tab` in `space` at `place`, from wherever it was: Today, a favourite's tile, another Space
    /// or elsewhere among the pinned (the Mac's `Library.pin`). Leaving another Space, that Space shows
    /// its next tab. Where Live Folders aren't shown, a tab in one stays put and nothing goes into one.
    @discardableResult
    public static func pin(_ tab: BrowserTab, in space: Space, at place: PinnedPlace, spaces: [Space],
                           selection: inout TabSelection, showingLive: Bool) -> Bool {
        guard !tab.isPrivate, !space.isPrivate, let from = TabRules.space(containing: tab, in: spaces),
              space.canEditPinned(place.parent, showingLive: showingLive),
              from.canEditPinned(tab.id, showingLive: showingLive) else { return false }
        if !tab.isPinned || from.id != space.id {
            guard TabRules.canPlace(tab, pinned: true, from: from, to: space) else { return false }
            tab.favoriteID = nil
            if from.id != space.id { selection.moveOff(tab, in: from) }
            TabRules.move(tab, before: nil, pinned: true, from: from, to: space)
        }
        space.movePinned(tab.id, to: place)
        return true
    }

    /// A new folder at the top of the pinned section, holding `tab` if given (pinned there first, if it
    /// isn't already). Returns its id, or nil in the Private Space or for a tab in a hidden Live Folder.
    @discardableResult
    public static func newPinnedFolder(in space: Space, holding tab: BrowserTab?, spaces: [Space],
                                       selection: inout TabSelection, showingLive: Bool) -> UUID? {
        guard !space.isPrivate else { return nil }
        if let tab {
            if let from = TabRules.space(containing: tab, in: spaces), !from.canEditPinned(tab.id, showingLive: showingLive) {
                return nil
            }
            if !tab.isPinned || TabRules.space(containing: tab, in: spaces)?.id != space.id {
                pin(tab, in: space, at: PinnedPlace(parent: nil, index: 0), spaces: spaces,
                    selection: &selection, showingLive: showingLive)
            }
        }
        return space.newPinnedFolder(holding: tab?.id)
    }
}
