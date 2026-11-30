import Foundation
import CoreGraphics
import Testing
@testable import BrowserCore
import Suggest

@MainActor @Suite struct GalleryRulesTests {
    @Test func centresOnACurrentTodayTab() {
        let t = BrowserTab(url: URL(string: "https://a.com"))
        let space = Space(name: "S", today: [BrowserTab(url: nil), t], selectedTabID: t.id)
        #expect(GalleryRules.target(for: space) == .card(t.id))
    }

    @Test func opensAtTheTopForPinnedFavouriteOrNoTab() {
        let pinned = BrowserTab(url: URL(string: "https://p.com"), isPinned: true)
        let fav = BrowserTab(url: URL(string: "https://f.com"))
        fav.favoriteID = UUID()
        let space = Space(name: "S", pinned: [pinned], today: [fav], selectedTabID: pinned.id)
        #expect(GalleryRules.target(for: space) == .top)
        space.selectedTabID = fav.id
        #expect(GalleryRules.target(for: space) == .top)
        space.selectedTabID = nil
        #expect(GalleryRules.target(for: space) == .top)
        // A selection that points at a tab no longer there.
        space.selectedTabID = UUID()
        #expect(GalleryRules.target(for: space) == .top)
    }
}

@Suite struct PinnedListMovesTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    let f = UUID(), g = UUID(), live = UUID()

    /// a, [f: b, [g: c]], d, [live: e]
    var layout: [PinnedNode] {
        [.tab(a),
         .folder(PinnedFolder(id: f, name: "Work", children: [.tab(b), .folder(PinnedFolder(id: g, name: "Docs", children: [.tab(c)]))])),
         .tab(d),
         .folder(PinnedFolder(id: live, name: "Feed", children: [.tab(e)],
                              live: LiveSource(kind: .githubPullRequests)))]
    }

    @Test func rowsCarryTheirDepth() {
        let rows = PinnedOutline.rows(layout)
        #expect(rows.map(\.id) == [a, f, b, g, c, d, live, e])
        #expect(rows.map(\.depth) == [0, 0, 1, 1, 2, 0, 0, 1])
        // A closed folder hides what it holds, except the current tab.
        let closed = PinnedOutline.updating(f, in: layout) { $0.isOpen = false }
        #expect(PinnedOutline.rows(closed).map(\.id) == [a, f, d, live, e])
        #expect(PinnedOutline.rows(closed, selected: c).map(\.id) == [a, f, g, c, d, live, e])
    }

    @Test func countsTabsInAFolderAndItsFolders() {
        #expect(PinnedOutline.tabCount(inFolder: f, in: layout) == 2)
        #expect(PinnedOutline.tabCount(inFolder: g, in: layout) == 1)
        #expect(PinnedOutline.tabCount(inFolder: a, in: layout) == 0)
    }

    @Test func moveTargetsLeaveOutTheCurrentFolderItselfAndLiveFolders() {
        #expect(PinnedOutline.moveTargets(for: a, in: layout).map(\.id) == [f, g])
        #expect(PinnedOutline.moveTargets(for: b, in: layout).map(\.id) == [g])
        #expect(PinnedOutline.moveTargets(for: c, in: layout).map(\.id) == [f])
        // A folder can't go into itself or a folder inside it.
        #expect(PinnedOutline.moveTargets(for: f, in: layout).isEmpty)
        #expect(PinnedOutline.moveTargets(for: g, in: layout).isEmpty)
    }

    @Test func reordersAtTheTopLevel() {
        let rows = PinnedOutline.rows(layout)
        // d up above a.
        #expect(PinnedOutline.listMove(d, toOffset: 0, rows: rows, layout: layout) == PinnedPlace(parent: nil, index: 0))
        // a down below the Work folder (and everything in it), before d.
        #expect(PinnedOutline.listMove(a, toOffset: 5, rows: rows, layout: layout) == PinnedPlace(parent: nil, index: 1))
        // The Work folder, with what it holds, to the end of the visible rows.
        #expect(PinnedOutline.listMove(f, toOffset: rows.count, rows: rows, layout: layout) == PinnedPlace(parent: nil, index: 3))
    }

    @Test func reordersInsideAFolder() {
        let rows = PinnedOutline.rows(layout)
        // The Docs folder above b, still inside Work.
        #expect(PinnedOutline.listMove(g, toOffset: 2, rows: rows, layout: layout) == PinnedPlace(parent: f, index: 0))
        #expect(PinnedOutline.listMove(g, before: b, rows: rows, layout: layout) == PinnedPlace(parent: f, index: 0))
    }

    @Test func refusesToChangeLevel() {
        let rows = PinnedOutline.rows(layout)
        // b dragged up to the very top would leave its folder.
        #expect(PinnedOutline.listMove(b, toOffset: 0, rows: rows, layout: layout) == nil)
        // a dragged in between b and Docs would go into the folder.
        #expect(PinnedOutline.listMove(a, toOffset: 3, rows: rows, layout: layout) == nil)
        // Not shown at all.
        #expect(PinnedOutline.listMove(UUID(), toOffset: 0, rows: rows, layout: layout) == nil)
    }

    @Test func aListMoveAppliedKeepsEveryTab() {
        let rows = PinnedOutline.rows(layout)
        let place = PinnedOutline.listMove(d, toOffset: 0, rows: rows, layout: layout)!
        let moved = PinnedOutline.moving(d, to: place, in: layout)
        #expect(PinnedOutline.tabIDs(moved) == [d, a, b, c, e])
    }
}

@Suite struct SpaceSymbolsTests {
    @Test func oneListWithNoRepeatsAndTheDefaultsInIt() {
        #expect(Set(SpaceSymbols.all).count == SpaceSymbols.all.count)
        // The symbols new Spaces get on both apps are offered.
        #expect(SpaceSymbols.all.contains("house.fill"))
        #expect(SpaceSymbols.all.contains("briefcase.fill"))
    }

    @Test func everyIconHasASpokenName() {
        for symbol in SpaceSymbols.all { #expect(SpaceSymbols.spokenNames[symbol] != nil, "\(symbol)") }
        #expect(SpaceSymbols.spokenName("chevron.left.forwardslash.chevron.right") == "Code")
        #expect(SpaceSymbols.spokenName("star.circle.fill") == "star circle")
    }
}

@Suite struct GalleryLandingTests {
    let visible = CGRect(x: 0, y: 0, width: 390, height: 844)
    let card = CGRect(x: 16, y: 400, width: 170, height: 300)

    @Test func fliesOnlyToASettledFrameOnScreen() {
        #expect(GalleryLanding.next(frame: card, previous: card, visible: visible, elapsed: 0.02, rescrolled: false) == .fly(card))
        // Half a point of jitter still counts as settled.
        let jitter = card.offsetBy(dx: 0, dy: 0.3)
        #expect(GalleryLanding.next(frame: jitter, previous: card, visible: visible, elapsed: 0.02, rescrolled: false) == .fly(jitter))
    }

    @Test func waitsWhileTheFrameIsNewOrMoving() {
        // First sighting: nothing to compare with yet.
        #expect(GalleryLanding.next(frame: card, previous: nil, visible: visible, elapsed: 0.02, rescrolled: false) == .wait)
        // The scroll moved it since last frame (the stale frame at offset 0 case).
        let before = card.offsetBy(dx: 0, dy: 900)
        #expect(GalleryLanding.next(frame: card, previous: before, visible: visible, elapsed: 0.03, rescrolled: false) == .wait)
        // Not laid out yet, early on.
        #expect(GalleryLanding.next(frame: nil, previous: nil, visible: visible, elapsed: 0.05, rescrolled: false) == .wait)
    }

    @Test func rescrollsOnceWhenSettledOffScreenOrMissing() {
        let below = card.offsetBy(dx: 0, dy: 1200)
        #expect(GalleryLanding.next(frame: below, previous: below, visible: visible, elapsed: 0.05, rescrolled: false) == .rescroll)
        #expect(GalleryLanding.next(frame: below, previous: below, visible: visible, elapsed: 0.08, rescrolled: true) == .wait)
        #expect(GalleryLanding.next(frame: nil, previous: nil, visible: visible, elapsed: 0.13, rescrolled: false) == .rescroll)
    }

    @Test func aCardThatCantBeCentredIsLandedOnWhereItIs() {
        // First row: near the top, not centred, but on screen.
        let top = CGRect(x: 16, y: 120, width: 170, height: 300)
        #expect(GalleryLanding.next(frame: top, previous: top, visible: visible, elapsed: 0.02, rescrolled: false) == .fly(top))
    }

    @Test func givesUpAfterTheTimeLimit() {
        let below = card.offsetBy(dx: 0, dy: 1200)
        #expect(GalleryLanding.next(frame: below, previous: below, visible: visible, elapsed: 0.25, rescrolled: true) == .giveUp)
        #expect(GalleryLanding.next(frame: nil, previous: nil, visible: visible, elapsed: 0.3, rescrolled: true) == .giveUp)
        // A good frame at the last moment still flies.
        #expect(GalleryLanding.next(frame: card, previous: card, visible: visible, elapsed: 0.3, rescrolled: true) == .fly(card))
    }
}

@MainActor @Suite struct FavoriteMoveOutTests {
    let url = URL(string: "https://example.com")!

    private func setUp() -> (Space, Space, BrowserTab, BrowserTab, [Favorite]) {
        var favs: [Favorite] = []
        let fav = FavoriteRules.add(url: url, title: "Example", to: &favs)!
        let owned = BrowserTab(url: url); owned.favoriteID = fav.id
        let elsewhere = BrowserTab(url: url); elsewhere.favoriteID = fav.id
        let a = BrowserTab(url: URL(string: "https://a.com")), p = BrowserTab(url: URL(string: "https://p.com"), isPinned: true)
        let here = Space(name: "Here", pinned: [p], today: [a, owned])
        let there = Space(name: "There", today: [elsewhere])
        return (here, there, owned, elsewhere, favs)
    }

    @Test func toPinnedPutsTheOwnedTabAtTheEndOfThePinned() {
        var (here, there, owned, elsewhere, favs) = setUp()
        let tab = FavoriteRules.moveOut(favs[0], toPinned: true, in: here, favorites: &favs,
                                        tabs: here.allTabs + there.allTabs)
        #expect(tab?.id == owned.id)
        #expect(favs.isEmpty)
        #expect(here.pinned.last?.id == owned.id && owned.isPinned && owned.favoriteID == nil)
        #expect(!here.today.contains { $0.id == owned.id })
        // The other Space's tab is an ordinary Today tab now.
        #expect(elsewhere.favoriteID == nil && there.listedToday.map(\.id) == [elsewhere.id])
    }

    @Test func toTodayPutsItAtTheTop() {
        var (here, there, owned, _, favs) = setUp()
        FavoriteRules.moveOut(favs[0], toPinned: false, in: here, favorites: &favs, tabs: here.allTabs + there.allTabs)
        #expect(here.listedToday.first?.id == owned.id && !owned.isPinned)
        #expect(favs.isEmpty)
    }

    @Test func needsAnOwnedTabInThisSpace() {
        var (_, there, _, _, favs) = setUp()
        let empty = Space(name: "Empty")
        #expect(FavoriteRules.moveOut(favs[0], toPinned: true, in: empty, favorites: &favs, tabs: there.allTabs) == nil)
        #expect(favs.count == 1)
    }

    @Test func neverPinsInPrivate() {
        var favs: [Favorite] = []
        let fav = FavoriteRules.add(url: url, title: "Example", to: &favs)!
        let tab = BrowserTab(url: url, isPrivate: true); tab.favoriteID = fav.id
        let priv = Space(name: "Private", today: [tab], isPrivate: true)
        #expect(FavoriteRules.moveOut(fav, toPinned: true, in: priv, favorites: &favs, tabs: [tab]) == nil)
        #expect(favs.count == 1)
    }
}

@MainActor @Suite struct ShownTabsTests {
    @Test func leavesOutLiveFolderTabsWhereThoseArentShown() {
        let a = BrowserTab(url: nil, isPinned: true), inLive = BrowserTab(url: nil, isPinned: true)
        let t = BrowserTab(url: nil)
        let space = Space(name: "S", pinned: [a, inLive], today: [t])
        space.setPinnedLayout([.tab(a.id), .folder(PinnedFolder(name: "Feed", children: [.tab(inLive.id)],
                                                               live: LiveSource(kind: .githubPullRequests)))])
        #expect(space.shownTabs(showingLive: false).map(\.id) == [a.id, t.id])
        #expect(space.shownTabs(showingLive: true).map(\.id) == [a.id, inLive.id, t.id])
    }
}
