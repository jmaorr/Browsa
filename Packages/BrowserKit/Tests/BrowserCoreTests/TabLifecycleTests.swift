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

    func spot(_ p: TabPlacement, asNewTab: Bool = true, below: Bool, privateRequested: Bool = false,
              target: Space, currentSpace: Space, current: BrowserTab?) -> (index: Int, opener: BrowserTab?) {
        p.newTabSpot(asNewTab: asNewTab, belowCurrent: below, privateRequested: privateRequested,
                     target: target, currentSpace: currentSpace, current: current)
    }

    @Test func newTabsGoToTheTopUnlessBelowCurrentIsOn() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", today: [a, b])
        let p = TabPlacement()
        let top = spot(p, below: false, target: space, currentSpace: space, current: a)
        #expect(top.index == 0 && top.opener == nil)
        let below = spot(p, below: true, target: space, currentSpace: space, current: a)
        #expect(below.index == 1 && below.opener === a)
        let none = spot(p, below: true, target: space, currentSpace: space, current: nil)
        #expect(none.index == 0 && none.opener == nil)
        // Only for tabs you ask for, in the Space you're in, and not when a private tab was asked for.
        #expect(spot(p, asNewTab: false, below: true, target: space, currentSpace: space, current: a).opener == nil)
        #expect(spot(p, below: true, target: Space(name: "T"), currentSpace: space, current: a).opener == nil)
        #expect(spot(p, below: true, privateRequested: true, target: space, currentSpace: space, current: a).opener == nil)
    }

    @Test func inThePrivateSpaceANewTabStillGoesBelowTheCurrentOneAsOnTheMac() {
        // The Mac tests the "private tab asked for" argument, not the Space: a plain new tab (⌘T) while
        // you're in Private is private, and lands under the current private tab.
        let a = BrowserTab(url: URL(string: "https://a.example")!, isPrivate: true)
        let priv = Space(name: "Private", today: [a], isPrivate: true)
        let s = spot(TabPlacement(), below: true, target: priv, currentSpace: priv, current: a)
        #expect(s.index == 1 && s.opener === a)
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

    @Test func aReopenedTabIsTheSameTabWithItsOpenerForgotten() {
        let old = tab("a")
        old.interactionState = Data([1, 2, 3])
        old.openerID = UUID()
        let back = RecentlyClosed.revived(old)
        #expect(back === old)
        #expect(back.id == old.id)
        #expect(back.interactionState == Data([1, 2, 3]))
        #expect(back.openerID == nil)
    }

    @Test func reopeningTwoTabsPutsTheSecondUnderTheFirst() {
        // Today is X, A, B, Y. Close B, then A; two new tabs open at the top; reopen twice.
        let x = tab("x"), a = tab("a"), b = tab("b"), y = tab("y")
        let space = Space(name: "S", today: [x, a, b, y])
        var closed = RecentlyClosed()
        for t in [b, a] {
            closed.remember(t, in: space)
            space.today.removeAll { $0.id == t.id }
        }
        space.today.insert(contentsOf: [tab("n1"), tab("n2")], at: 0)
        for _ in 0..<2 {
            let popped = closed.pop()!
            let back = RecentlyClosed.revived(popped.tab)
            space.today.insert(back, at: RecentlyClosed.reopenIndex(for: popped.place, in: space))
        }
        #expect(space.today.map(\.title) == ["n1", "n2", "x", "a", "b", "y"])
    }

    @Test func aTabOpenedFromAReopenedTabGoesBackToItOnClose() {
        // A opened C. A is closed and reopened; you go from A to C and close C: back to A.
        let a = tab("a"), c = tab("c")
        c.openerID = a.id
        let space = Space(name: "S", today: [a, c])
        var closed = RecentlyClosed()
        closed.remember(a, in: space)
        space.today.removeAll { $0.id == a.id }
        let popped = closed.pop()!
        let back = RecentlyClosed.revived(popped.tab)
        space.today.insert(back, at: RecentlyClosed.reopenIndex(for: popped.place, in: space))
        space.today.append(tab("z"))
        #expect(CloseRules.successor(of: c, today: space.today, in: space, previousSelection: back.id)?.id == a.id)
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

    /// Another device does not know which tab this one has selected or on screen, so the newest tab
    /// of a Space stays whoever runs the archive.
    @Test func theNewestTabOfASpaceStaysEvenWithNoSelection() {
        let older = tab("older", hoursAgo: 300), newest = tab("newest", hoursAgo: 100)
        let space = Space(name: "Work", today: [older, newest])
        let only = Space(name: "Travel", today: [tab("only", hoursAgo: 500)])
        var archive: [BrowserTab] = []
        let moved = ArchiveRules.archiveStale(in: [space, only], archive: &archive, now: now, afterHours: 12)
        #expect(moved.map(\.title) == ["older"])
        #expect(space.today.map(\.title) == ["newest"])
        #expect(only.today.map(\.title) == ["only"])
    }

    @Test func wholeHoursForTheEmptyArchiveText() {
        #expect([12.0, 24, 48, 168, 720].map(ArchiveRules.wholeHours) == [12, 24, 48, 168, 720])
        #expect(ArchiveRules.wholeHours(ArchiveRules.never) == nil)
        #expect(ArchiveRules.wholeHours(.infinity) == nil)
        #expect(ArchiveRules.wholeHours(.nan) == nil)
        #expect(ArchiveRules.wholeHours(1e300) == nil)
    }

    @Test func theArchiveKeepsFiveHundred() {
        var archive = (0..<505).map { tab("t\($0)", hoursAgo: 1) }
        _ = ArchiveRules.archiveStale(in: [], archive: &archive, now: now, afterHours: 12)
        #expect(archive.count == 500)
    }
}

@Suite struct TabOffloadRulesTests {
    private func status(isLoaded: Bool = true, isOnScreen: Bool = false,
                        isPictureInPicture: Bool = false, usesDefaultEngine: Bool = true,
                        isBusy: Bool = false, allowsOnScreen: Bool = false) -> TabOffloadStatus {
        TabOffloadRules.status(isLoaded: isLoaded, isOnScreen: isOnScreen,
                               isPictureInPicture: isPictureInPicture,
                               usesDefaultEngine: usesDefaultEngine, isBusy: isBusy,
                               allowsOnScreen: allowsOnScreen)
    }

    @Test func aLoadedBackgroundTabCanBeOffloaded() {
        #expect(status() == .ready)
    }

    @Test func aTabWithoutALivePageIsAlreadyOffloaded() {
        // The missing page is the immediate reason, even if the other facts also look protected.
        #expect(status(isLoaded: false, isOnScreen: true, isBusy: true) == .alreadyOffloaded)
    }

    @Test func anOnScreenTabStaysLoaded() {
        #expect(status(isOnScreen: true) == .onScreen)
    }

    @Test func aTabThatMovesOffCanBeOffloadedOnScreen() {
        #expect(status(isOnScreen: true, allowsOnScreen: true) == .ready)
    }

    @Test func movingOffDoesNotBypassTheOtherProtections() {
        #expect(status(isOnScreen: true, isPictureInPicture: true, allowsOnScreen: true) == .pictureInPicture)
        #expect(status(isOnScreen: true, usesDefaultEngine: false, allowsOnScreen: true) == .otherEngine)
        #expect(status(isOnScreen: true, isBusy: true, allowsOnScreen: true) == .busy)
    }

    @Test func aBusyTabStaysLoaded() {
        #expect(status(isBusy: true) == .busy)
    }

    @Test func aTabWhoseVideoIsOutStaysLoaded() {
        #expect(status(isPictureInPicture: true) == .pictureInPicture)
    }

    @Test func aTabOnAnotherEngineStaysLoaded() {
        #expect(status(usesDefaultEngine: false) == .otherEngine)
    }

    @Test func theHelpNamesTheMostImmediateProtection() {
        #expect(status(isOnScreen: true, isPictureInPicture: true,
                       usesDefaultEngine: false, isBusy: true) == .onScreen)
        #expect(status(isPictureInPicture: true, usesDefaultEngine: false, isBusy: true) == .pictureInPicture)
        #expect(status(usesDefaultEngine: false, isBusy: true) == .otherEngine)
    }
}
