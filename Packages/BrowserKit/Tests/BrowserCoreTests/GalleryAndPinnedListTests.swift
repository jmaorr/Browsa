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
    /// A phone-sized viewport whose centre is at y = 422, scrolled to the middle of a long grid.
    let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
    var middle: GalleryLanding.Scroll { .init(viewport: viewport, offset: 900, minOffset: 0, maxOffset: 3000) }
    var atTop: GalleryLanding.Scroll { .init(viewport: viewport, offset: 0, minOffset: 0, maxOffset: 3000) }
    var atBottom: GalleryLanding.Scroll { .init(viewport: viewport, offset: 3000, minOffset: 0, maxOffset: 3000) }
    /// Centred: 272 + 300 / 2 = 422.
    let centred = CGRect(x: 16, y: 272, width: 170, height: 300)

    private func step(_ frame: CGRect?, _ previous: CGRect?, _ scroll: GalleryLanding.Scroll?,
                      at elapsed: TimeInterval = 0.02, asked: TimeInterval = 0, placed: Bool = false) -> GalleryLanding.Step {
        GalleryLanding.next(frame: frame, previous: previous, scroll: scroll, elapsed: elapsed,
                            asked: asked, placed: placed)
    }

    @Test func placesASettledCardThenFlies() {
        // The request to open on the card never arrived: it sits 100 points below the centre.
        let low = centred.offsetBy(dx: 0, dy: 100)
        #expect(step(low, low, middle) == .scroll(to: 1000))
        // The grid is moving, then still, at the offset asked for.
        let moved = GalleryLanding.Scroll(viewport: viewport, offset: 1000, minOffset: 0, maxOffset: 3000)
        #expect(step(centred, low, moved, placed: true) == .wait)
        #expect(step(centred, centred, moved, placed: true) == .fly(centred))
    }

    @Test func aCentredCardIsStillPlacedOnce() {
        // Even where it belongs, the gallery scrolls there itself, so a late request can't move it.
        #expect(step(centred, centred, middle) == .scroll(to: 900))
        #expect(step(centred, centred, middle, placed: true) == .fly(centred))
        // Half a point of jitter still counts as settled.
        #expect(step(centred, centred.offsetBy(dx: 0, dy: 0.3), middle, placed: true) == .fly(centred))
    }

    @Test func waitsWhileTheFrameIsNewMovingOrUnmeasured() {
        #expect(step(centred, nil, middle) == .wait)
        #expect(step(centred, centred.offsetBy(dx: 0, dy: 900), middle) == .wait)
        #expect(step(nil, nil, middle, at: 0.05) == .wait)
        #expect(step(centred, centred, nil) == .wait)
    }

    @Test func aCardThatCantBeCentredGoesAsNearAsTheEndsAllow() {
        // First row: above the centre with the scroll view at its top.
        let first = CGRect(x: 16, y: 120, width: 170, height: 200)
        #expect(GalleryLanding.offset(centring: first, in: atTop) == 0)
        #expect(step(first, first, atTop, placed: true) == .fly(first))
        // Last row: below the centre with the scroll view at its bottom.
        let last = CGRect(x: 16, y: 600, width: 170, height: 200)
        #expect(GalleryLanding.offset(centring: last, in: atBottom) == 3000)
        #expect(step(last, last, atBottom, placed: true) == .fly(last))
        // The same position with room left to scroll is sent to the centre.
        #expect(step(last, last, middle, placed: true) == .scroll(to: 1178))
    }

    @Test func keepsAskingForACardNotLaidOut() {
        #expect(step(nil, nil, middle, at: 0.07) == .rescroll)
        #expect(step(nil, nil, middle, at: 0.09, asked: 0.07) == .wait)
        // The first answer stopped short of the card.
        #expect(step(nil, nil, middle, at: 0.14, asked: 0.07) == .rescroll)
        // Laid out off screen: placed like any other.
        let below = centred.offsetBy(dx: 0, dy: 1200)
        #expect(step(below, below, middle, at: 0.1, asked: 0.07) == .scroll(to: 2100))
    }

    @Test func outOfTime() {
        #expect(step(nil, nil, middle, at: 0.3) == .giveUp)
        // Still and on screen, though not where it was sent: land there.
        let low = centred.offsetBy(dx: 0, dy: 100)
        #expect(step(low, low, middle, at: 0.3, placed: true) == .fly(low))
        // Still but off screen: nothing to land on.
        let below = centred.offsetBy(dx: 0, dy: 1200)
        #expect(step(below, below, middle, at: 0.3, placed: true) == .giveUp)
        // Where it belongs at the last moment still flies.
        #expect(step(centred, centred, middle, at: 0.4, placed: true) == .fly(centred))
    }

    @Test func neverFliesToAGridScrolledSideways() {
        var shifted = middle
        shifted.sideways = 16
        #expect(step(centred, centred, shifted, placed: true) == .scroll(to: 900))
        #expect(step(centred, centred, middle, placed: true) == .fly(centred))
    }

    @Test func aSlowFrameDoesntUseUpTheTime() {
        #expect(GalleryLanding.counted(0.008) == 0.008)
        // Over a third of a second drawing the first frame, and there's still time to place the card.
        let elapsed = GalleryLanding.counted(0.35)
        let below = centred.offsetBy(dx: 0, dy: 1200)
        #expect(step(below, below, middle, at: elapsed) == .scroll(to: 2100))
    }

    @Test func aTileInSightIsLeftWhereItIs() {
        func next(_ tile: CGRect, placed: Bool) -> GalleryLanding.Step {
            GalleryLanding.next(frame: tile, previous: tile, scroll: atTop, elapsed: 0.02, asked: 0, placed: placed,
                                leftAloneIn: CGRect(x: 0, y: 0, width: 390, height: 744))
        }
        // Below the middle, but in sight: the gallery stays at its top.
        let tile = CGRect(x: 16, y: 600, width: 358, height: 44)
        #expect(next(tile, placed: false) == .scroll(to: 0))
        #expect(next(tile, placed: true) == .fly(tile))
        // Behind the bar: brought to the middle, like a card.
        let hidden = tile.offsetBy(dx: 0, dy: 120)
        #expect(next(hidden, placed: false) == .scroll(to: 320))
    }

    @Test func aShortGridStaysPut() {
        // Content shorter than the viewport: no scrolling at all, so any card on screen is right.
        let still = GalleryLanding.Scroll(viewport: viewport, offset: 0, minOffset: 0, maxOffset: -200)
        let card = CGRect(x: 16, y: 600, width: 170, height: 200)
        #expect(step(card, card, still) == .scroll(to: 0))
        #expect(step(card, card, still, placed: true) == .fly(card))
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
