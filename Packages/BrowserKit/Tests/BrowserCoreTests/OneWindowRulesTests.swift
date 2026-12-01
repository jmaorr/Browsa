import Foundation
import Testing
@testable import BrowserCore

// The steps iOS's BrowserState takes, tested here because BrowserState itself only builds for iOS.

@MainActor @Suite struct TabSelectionTests {
    func tab(_ s: String, pinned: Bool = false) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: pinned)
    }

    @Test func showingATabRemembersTheOneBefore() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        var selection = TabSelection()
        selection.show(a, in: space)
        selection.show(b, in: space)
        #expect(space.selectedTabID == b.id)
        #expect(selection.previous[space.id] == a.id)
        // Showing the same tab again doesn't forget where you came from.
        selection.show(b, in: space)
        #expect(selection.previous[space.id] == a.id)
    }

    @Test func closingALinksTabGoesBackToTheTabThatOpenedIt() {
        let a = tab("a"), x = tab("x")
        let space = Space(name: "S", today: [a, x])
        var selection = TabSelection()
        var closed = RecentlyClosed()
        selection.show(a, in: space)
        // a opens a link in a new tab just below it, and you go to it.
        let c = tab("c")
        selection.placement.place(c, in: space, at: selection.placement.indexForChild(of: a, in: space), opener: a)
        selection.show(c, in: space)
        #expect(space.today.map(\.id) == [a.id, c.id, x.id])
        OneWindowRules.close(c, in: [space], selection: &selection, closed: &closed)
        #expect(space.selectedTabID == a.id)
        #expect(space.today.map(\.id) == [a.id, x.id])
        #expect(closed.tabs.map(\.id) == [c.id])
    }

    @Test func afterAClosePreviousIsTheClosedTabAsOnTheMac() {
        // The Mac remembers the tab it moved off (even a closed one) as the previous one. So closing a
        // second link tab right after doesn't jump back to the first one's opener.
        let a = tab("a"), b = tab("b"), c = tab("c")
        b.openerID = a.id
        let space = Space(name: "S", today: [a, b, c])
        var selection = TabSelection()
        var closed = RecentlyClosed()
        selection.show(c, in: space)
        OneWindowRules.close(c, in: [space], selection: &selection, closed: &closed)
        #expect(space.selectedTabID == b.id)
        #expect(selection.previous[space.id] == c.id)
        OneWindowRules.close(b, in: [space], selection: &selection, closed: &closed)
        // Not because b's opener is a (you didn't come from a), but because a is above.
        #expect(space.selectedTabID == a.id)
    }

    @Test func closingATabThatIsntShowingLeavesTheSelection() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        var selection = TabSelection()
        var closed = RecentlyClosed()
        selection.show(a, in: space)
        OneWindowRules.close(b, in: [space], selection: &selection, closed: &closed)
        #expect(space.selectedTabID == a.id)
    }

    @Test func closingAPinnedTabUnloadsItAndShowsNothing() {
        let p = tab("p", pinned: true), a = tab("a")
        let space = Space(name: "S", pinned: [p], today: [a])
        var selection = TabSelection()
        var closed = RecentlyClosed()
        selection.show(p, in: space)
        OneWindowRules.close(p, in: [space], selection: &selection, closed: &closed)
        #expect(space.selectedTabID == nil)
        #expect(space.pinned.map(\.id) == [p.id])
        #expect(closed.tabs.isEmpty)
    }

    @Test func reopeningPutsTheSameTabBackWhereItWas() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", today: [a, b, c])
        var selection = TabSelection()
        var closed = RecentlyClosed()
        OneWindowRules.close(b, in: [space], selection: &selection, closed: &closed)
        let back = OneWindowRules.reopen(into: space, closed: &closed, now: .now)
        #expect(back === b)
        #expect(space.today.map(\.id) == [a.id, b.id, c.id])
        #expect(OneWindowRules.reopen(into: space, closed: &closed, now: .now) == nil)
    }
}

@MainActor @Suite struct OneWindowMoveTests {
    func tab(_ s: String, pinned: Bool = false) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: pinned)
    }

    @Test func movingTheShownTabToAnotherSpaceShowsTheNextOneInTheOldSpace() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let from = Space(name: "A", today: [a, b, c]), to = Space(name: "B")
        var selection = TabSelection()
        selection.show(b, in: from)
        #expect(OneWindowRules.move(b, to: to, in: [from, to], selection: &selection))
        #expect(from.selectedTabID == c.id)
        #expect(to.today.map(\.id) == [b.id])
        #expect(!OneWindowRules.move(b, to: to, in: [from, to], selection: &selection))
    }

    @Test func pinningIntoAnotherSpaceShowsTheNextTabInTheOldSpace() {
        let a = tab("a"), b = tab("b")
        let from = Space(name: "A", today: [a, b]), to = Space(name: "B", pinned: [tab("p", pinned: true)])
        var selection = TabSelection()
        selection.show(b, in: from)
        b.favoriteID = UUID()
        #expect(OneWindowRules.pin(b, in: to, at: PinnedPlace(parent: nil, index: 0), spaces: [from, to],
                                   selection: &selection, showingLive: false))
        #expect(from.selectedTabID == a.id)
        #expect(to.pinned.first?.id == b.id)
        #expect(b.isPinned && b.favoriteID == nil)
    }

    @Test func pinningWithinTheSpaceKeepsItShowing() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "A", today: [a, b])
        var selection = TabSelection()
        selection.show(b, in: space)
        #expect(OneWindowRules.pin(b, in: space, at: PinnedPlace(parent: nil, index: 0), spaces: [space],
                                   selection: &selection, showingLive: false))
        #expect(space.selectedTabID == b.id)
        #expect(space.pinned.map(\.id) == [b.id])
    }

    @Test func noPinningPrivateTabsOrIntoLiveFoldersWhereTheyArentShown() {
        let a = tab("a"), live = tab("l", pinned: true)
        let feed = PinnedFolder(name: "Feed", children: [.tab(live.id)],
                                live: LiveSource(kind: .feed(url: URL(string: "https://x.example/feed")!)))
        let space = Space(name: "A", pinned: [live], today: [a])
        space.pinnedLayout = [.folder(feed)]
        var selection = TabSelection()
        #expect(!OneWindowRules.pin(a, in: space, at: PinnedPlace(parent: feed.id, index: 0), spaces: [space],
                                    selection: &selection, showingLive: false))
        #expect(!OneWindowRules.pin(live, in: space, at: PinnedPlace(parent: nil, index: 0), spaces: [space],
                                    selection: &selection, showingLive: false))
        #expect(!a.isPinned)
        #expect(space.pinnedTree == [.folder(feed)])
        let p = BrowserTab(url: nil, isPrivate: true)
        let priv = Space(name: "P", today: [p], isPrivate: true)
        #expect(!OneWindowRules.pin(p, in: priv, at: PinnedPlace(parent: nil, index: 0), spaces: [priv],
                                    selection: &selection, showingLive: false))
    }

    @Test func aNewFolderHoldingATodayTabPinsItFirst() {
        let a = tab("a"), p = tab("p", pinned: true)
        let space = Space(name: "A", pinned: [p], today: [a])
        var selection = TabSelection()
        let id = OneWindowRules.newPinnedFolder(in: space, holding: a, spaces: [space], selection: &selection,
                                                showingLive: false)
        #expect(id != nil)
        #expect(a.isPinned)
        #expect(space.pinnedTree.first?.folder?.children == [.tab(a.id)])
        #expect(OneWindowRules.newPinnedFolder(in: Space(name: "P", isPrivate: true), holding: nil, spaces: [],
                                               selection: &selection, showingLive: false) == nil)
    }

    @Test func liveFolderEditsAreRefusedWhereTheyArentShown() {
        let live = tab("l", pinned: true), a = tab("a", pinned: true)
        let feed = PinnedFolder(name: "Feed", children: [.tab(live.id)],
                                live: LiveSource(kind: .feed(url: URL(string: "https://x.example/feed")!)))
        let space = Space(name: "A", pinned: [a, live])
        space.pinnedLayout = [.tab(a.id), .folder(feed)]
        #expect(!space.canEditPinned(feed.id, showingLive: false))
        #expect(!space.canEditPinned(live.id, showingLive: false))
        #expect(space.canEditPinned(a.id, showingLive: false))
        #expect(space.canEditPinned(nil, showingLive: false))
        #expect(space.canEditPinned(feed.id, showingLive: true))
    }
}

@MainActor @Suite struct OneWindowSpaceTests {
    @Test func deletingTheCurrentSpaceSelectsTheFirstOrdinaryOne() {
        var spaces = [Space(name: "A"), Space(name: "B"), Space(name: "P", isPrivate: true)]
        var settings = BrowserSettings()
        var selected = spaces[0].id
        #expect(SpaceRules.delete(spaces[0], from: &spaces, settings: &settings, selected: &selected))
        #expect(selected == spaces[0].id)
        #expect(spaces.map(\.name) == ["B", "P"])
        // The last ordinary Space stays.
        #expect(!SpaceRules.delete(spaces[0], from: &spaces, settings: &settings, selected: &selected))
    }

    @Test func deletingAnotherSpaceKeepsTheSelection() {
        var spaces = [Space(name: "A"), Space(name: "B")]
        var settings = BrowserSettings()
        var selected = spaces[0].id
        let a = spaces[0].id
        SpaceRules.delete(spaces[1], from: &spaces, settings: &settings, selected: &selected)
        #expect(selected == a)
    }
}
