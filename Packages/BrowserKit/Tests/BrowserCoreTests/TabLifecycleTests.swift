import Foundation
import Testing
@testable import BrowserCore

@MainActor @Suite struct TabPlacementTests {
    func tab(_ s: String, pinned: Bool = false) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: pinned)
    }

    @Test func childTabsFollowTheirOpenerInTheOrderTheyWereOpened() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        var placement = TabPlacement()
        let c1 = tab("c1"), c2 = tab("c2")
        placement.place(c1, in: space, at: placement.indexForChild(of: a, in: space), opener: a)
        placement.place(c2, in: space, at: placement.indexForChild(of: a, in: space), opener: a)
        #expect(space.today.map(\.id) == [a.id, c1.id, c2.id, b.id])
        #expect(c2.openerID == a.id)
        // Moving to another tab ends the run: the next link goes straight after the opener again.
        placement.selectionChanged(to: b.id)
        let c3 = tab("c3")
        placement.place(c3, in: space, at: placement.indexForChild(of: a, in: space), opener: a)
        #expect(space.today.map(\.id) == [a.id, c3.id, c1.id, c2.id, b.id])
    }

    @Test func linksFromPinnedOrFavouriteTabsStartAtTheTop() {
        let p = tab("p", pinned: true), f = tab("f"), a = tab("a")
        f.favoriteID = UUID()
        let space = Space(name: "S", pinned: [p], today: [f, a])
        let placement = TabPlacement()
        #expect(placement.indexForChild(of: p, in: space) == 0)
        #expect(placement.indexForChild(of: f, in: space) == 0)
    }

    @Test func newTabsGoToTheTopUnlessBelowCurrentIsOn() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        let placement = TabPlacement()
        let top = placement.newTabSpot(in: space, current: a, belowCurrent: false)
        #expect(top.index == 0 && top.opener == nil)
        let below = placement.newTabSpot(in: space, current: a, belowCurrent: true)
        #expect(below.index == 1 && below.opener === a)
        // No current tab: the top.
        let none = placement.newTabSpot(in: space, current: nil, belowCurrent: true)
        #expect(none.index == 0 && none.opener == nil)
    }

    @Test func placingClampsTheIndex() {
        let space = Space(name: "S")
        var placement = TabPlacement()
        let t = tab("t")
        placement.place(t, in: space, at: 9, opener: nil)
        #expect(space.today.map(\.id) == [t.id])
        #expect(placement.linkRun == nil)
    }
}

@MainActor @Suite struct CloseRulesTests {
    func tab(_ s: String, pinned: Bool = false) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: pinned)
    }

    @Test func backToTheOpenerWhenYouCameStraightFromIt() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        c.openerID = a.id
        let space = Space(name: "S", today: [a, b, c])
        #expect(CloseRules.successor(of: c, today: space.today, in: space, previousSelection: a.id)?.id == a.id)
        // Came from somewhere else: the tab above (nothing below c).
        #expect(CloseRules.successor(of: c, today: space.today, in: space, previousSelection: b.id)?.id == b.id)
    }

    @Test func belowThenAboveThenTheLastPinned() {
        let p1 = tab("p1", pinned: true), p2 = tab("p2", pinned: true), a = tab("a"), b = tab("b")
        let space = Space(name: "S", pinned: [p1, p2], today: [a, b])
        #expect(CloseRules.successor(of: a, today: space.today, in: space, previousSelection: nil)?.id == b.id)
        #expect(CloseRules.successor(of: b, today: space.today, in: space, previousSelection: nil)?.id == a.id)
        let only = Space(name: "S", pinned: [p1, p2], today: [a])
        #expect(CloseRules.successor(of: a, today: only.today, in: only, previousSelection: nil)?.id == p2.id)
    }

    @Test func closingAPinnedTabShowsNothing() {
        let p = tab("p", pinned: true), a = tab("a")
        let space = Space(name: "S", pinned: [p], today: [a])
        #expect(CloseRules.successor(of: p, today: space.today, in: space, previousSelection: nil) == nil)
    }

    @Test func tabsShownInAnotherWindowAreSkipped() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", today: [a, b, c])
        let next = CloseRules.successor(of: a, today: space.today, in: space, previousSelection: nil,
                                        isAvailable: { $0.id != b.id })
        #expect(next?.id == c.id)
    }

    @Test func anOpenerThisWindowDoesntListIsSkipped() {
        let a = tab("a"), x = tab("x"), b = tab("b")
        b.openerID = a.id
        let space = Space(name: "S", today: [a, x, b])
        #expect(CloseRules.successor(of: b, today: space.today, in: space, previousSelection: a.id)?.id == a.id)
        #expect(CloseRules.successor(of: b, today: space.today, in: space, previousSelection: a.id,
                                     isListed: { $0.id != a.id })?.id == x.id)
        // An opener that's been closed (not in the Space any more) can't be gone back to.
        let gone = Space(name: "S", today: [x, b])
        #expect(CloseRules.successor(of: b, today: gone.today, in: gone, previousSelection: a.id)?.id == x.id)
    }
}

@MainActor @Suite struct RecentlyClosedTests {
    func tab(_ s: String) -> BrowserTab { BrowserTab(url: URL(string: "https://\(s).example")!, title: s) }

    @Test func remembersOnlyOrdinaryTabsWithAnAddress() {
        var closed = RecentlyClosed()
        closed.remember(BrowserTab(url: nil), in: nil)
        closed.remember(BrowserTab(url: URL(string: "https://x.example")!, isPinned: true), in: nil)
        closed.remember(BrowserTab(url: URL(string: "https://x.example")!, isPrivate: true), in: nil)
        #expect(closed.tabs.isEmpty)
    }

    @Test func keepsThirty() {
        var closed = RecentlyClosed()
        let first = tab("first")
        closed.remember(first, in: nil)
        for i in 0..<30 { closed.remember(tab("t\(i)"), in: nil) }
        #expect(closed.tabs.count == 30)
        #expect(!closed.tabs.contains { $0.id == first.id })
    }

    @Test func reopensAfterTheTabThatWasAboveIt() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", today: [a, b, c])
        var closed = RecentlyClosed()
        closed.remember(b, in: space)
        space.today.removeAll { $0.id == b.id }
        space.today.insert(tab("new"), at: 0)
        let popped = closed.pop()!
        #expect(popped.tab.id == b.id)
        #expect(RecentlyClosed.reopenIndex(for: popped.place, in: space) == 2)
        #expect(closed.tabs.isEmpty)
    }

    @Test func reopensAtTheTopIfItWasFirstOrInAnotherSpace() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        var closed = RecentlyClosed()
        closed.remember(a, in: space)
        let place = closed.pop()!.place
        #expect(RecentlyClosed.reopenIndex(for: place, in: space) == 0)
        #expect(RecentlyClosed.reopenIndex(for: place, in: Space(name: "Other", today: [b])) == 0)
    }

    @Test func whenTheTabAboveIsGoneItGoesBackToItsOldIndex() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", today: [a, b, c])
        var closed = RecentlyClosed()
        closed.remember(c, in: space)
        space.today = [a]
        #expect(RecentlyClosed.reopenIndex(for: closed.pop()!.place, in: space) == 1)
    }

    @Test func aReopenedTabIsANewTabWithTheOldOnesPage() {
        let old = tab("a")
        old.interactionState = Data([1, 2, 3])
        old.customTitle = "Mine"
        old.favoriteID = UUID()
        old.windowKey = UUID()
        old.openerID = UUID()
        let new = RecentlyClosed.revived(old)
        #expect(new.id != old.id)
        #expect(new.url == old.url && new.title == old.title)
        #expect(new.interactionState == old.interactionState)
        #expect(new.customTitle == "Mine")
        #expect(new.favoriteID == old.favoriteID)
        #expect(new.windowKey == old.windowKey)
        #expect(new.openerID == nil)
    }
}

@MainActor @Suite struct ArchiveRulesTests {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func tab(_ s: String, hoursAgo: Double) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, lastActive: now.addingTimeInterval(-hoursAgo * 3600))
    }

    @Test func theOneListOfPeriods() {
        #expect(ArchiveRules.periods.map(\.title) == ["6 hours", "12 hours", "24 hours", "48 hours", "7 days", "30 days", "Never"])
        #expect(ArchiveRules.periods.map(\.hours).prefix(6) == [6, 12, 24, 48, 168, 720])
        #expect(ArchiveRules.defaultHours == 12)
        #expect(BrowserSettings().archiveAfterHours == ArchiveRules.defaultHours)
    }

    @Test func neverMeansNever() {
        #expect(!ArchiveRules.isStale(lastActive: .distantPast, now: now, afterHours: ArchiveRules.never))
        #expect(ArchiveRules.isStale(lastActive: now.addingTimeInterval(-13 * 3600), now: now, afterHours: 12))
        #expect(!ArchiveRules.isStale(lastActive: now.addingTimeInterval(-11 * 3600), now: now, afterHours: 12))
    }

    @Test func staleTodayTabsMoveToTheArchiveNewestFirstButNotTheSelectedOrOnScreenOnes() {
        let old1 = tab("old1", hoursAgo: 20), old2 = tab("old2", hoursAgo: 30), fresh = tab("fresh", hoursAgo: 1)
        let selected = tab("selected", hoursAgo: 50), shown = tab("shown", hoursAgo: 50)
        let pinned = BrowserTab(url: nil, isPinned: true, lastActive: .distantPast)
        let space = Space(name: "S", pinned: [pinned], today: [old1, fresh, old2, selected, shown], selectedTabID: selected.id)
        let privateSpace = Space(name: "P", today: [tab("p", hoursAgo: 99)], isPrivate: true)
        var archive = [tab("earlier", hoursAgo: 100)]
        let moved = ArchiveRules.archiveStale(in: [space, privateSpace], archive: &archive, now: now,
                                              afterHours: 12, keeping: [shown.id])
        #expect(moved.map(\.title) == ["old1", "old2"])
        #expect(space.today.map(\.title) == ["fresh", "selected", "shown"])
        #expect(archive.map(\.title) == ["old1", "old2", "earlier"])
        #expect(privateSpace.today.count == 1)
        #expect(space.pinned.count == 1)
    }

    @Test func theArchiveKeepsFiveHundred() {
        var archive = (0..<505).map { tab("t\($0)", hoursAgo: 1) }
        _ = ArchiveRules.archiveStale(in: [], archive: &archive, now: now, afterHours: 12)
        #expect(archive.count == 500)
    }
}
