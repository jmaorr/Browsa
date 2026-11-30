import Foundation
import Testing
@testable import BrowserCore

@MainActor @Suite struct TabRulesTests {
    func tab(_ s: String, pinned: Bool = false) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: pinned)
    }

    @Test func pinningGoesToTheEndOfPinnedAndUnpinningToTheTopOfToday() {
        let a = tab("a"), b = tab("b"), p = tab("p", pinned: true)
        let space = Space(name: "S", pinned: [p], today: [a, b])
        #expect(TabRules.togglePinned(b, in: space))
        #expect(space.pinned.map(\.id) == [p.id, b.id])
        #expect(space.today.map(\.id) == [a.id])
        #expect(b.isPinned)
        #expect(TabRules.togglePinned(p, in: space))
        #expect(space.today.map(\.id) == [p.id, a.id])
        #expect(!p.isPinned)
    }

    @Test func privateTabsNeverPin() {
        let t = BrowserTab(url: nil, isPrivate: true)
        let space = Space(name: "P", today: [t], isPrivate: true)
        #expect(!TabRules.togglePinned(t, in: space))
        #expect(!t.isPinned)
    }

    @Test func draggingBeforeATabOrToTheEndOfASection() {
        let a = tab("a"), b = tab("b"), p = tab("p", pinned: true)
        let space = Space(name: "S", pinned: [p], today: [a, b])
        #expect(TabRules.move(b, before: a, pinned: false, from: space, to: space))
        #expect(space.today.map(\.id) == [b.id, a.id])
        #expect(TabRules.move(a, before: nil, pinned: true, from: space, to: space))
        #expect(space.pinned.map(\.id) == [p.id, a.id])
        #expect(a.isPinned)
    }

    @Test func draggingBetweenPrivateAndOrdinarySpacesIsRefused() {
        let a = tab("a")
        let from = Space(name: "S", today: [a])
        let to = Space(name: "P", isPrivate: true)
        #expect(!TabRules.move(a, before: nil, pinned: false, from: from, to: to))
        #expect(from.today.count == 1)
    }

    @Test func movingToAnotherSpaceLandsAtTheTopOfItsTodayUnpinned() {
        let p = tab("p", pinned: true), x = tab("x")
        let from = Space(name: "A", pinned: [p], selectedTabID: p.id)
        let to = Space(name: "B", today: [x])
        #expect(TabRules.move(p, from: from, to: to))
        #expect(from.pinned.isEmpty)
        #expect(from.selectedTabID == nil)
        #expect(to.today.map(\.id) == [p.id, x.id])
        #expect(!p.isPinned)
        // Not into Private, and not to where it already is.
        #expect(!TabRules.canMove(x, from: to, to: Space(name: "P", isPrivate: true)))
        #expect(!TabRules.canMove(x, from: to, to: to))
    }

    @Test func reorderingTheListedTodayLeavesFavouriteTabsWhereTheyAre() {
        let a = tab("a"), f = tab("f"), b = tab("b"), c = tab("c")
        f.favoriteID = UUID()
        let space = Space(name: "S", today: [a, f, b, c])
        TabRules.moveListedToday(in: space, fromOffsets: [2], toOffset: 0)
        #expect(space.today.map(\.id) == [c.id, f.id, a.id, b.id])
        #expect(space.listedToday.map(\.id) == [c.id, a.id, b.id])
    }

    @Test func movingWithinTodayBeforeAnotherTab() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", today: [a, b, c])
        TabRules.moveToday(a, before: c, in: space)
        #expect(space.today.map(\.id) == [b.id, c.id, a.id])
        TabRules.moveToday(a, before: b, in: space)
        #expect(space.today.map(\.id) == [a.id, b.id, c.id])
    }

    @Test func duplicateCopiesTheAddressAndNameOnly() {
        let a = tab("a")
        a.customTitle = "Mine"
        let copy = TabRules.duplicate(a)
        #expect(copy.id != a.id)
        #expect(copy.url == a.url)
        #expect(copy.customTitle == nil)
        #expect(!copy.isPinned)
    }

    @Test func renameKeepsTheTitleOnlyWhenItDiffers() {
        let a = tab("a")
        TabRules.rename(a, to: "  Mine ")
        #expect(a.customTitle == "Mine")
        TabRules.rename(a, to: "a")
        #expect(a.customTitle == nil)
        TabRules.rename(a, to: "x")
        TabRules.rename(a, to: "")
        #expect(a.customTitle == nil)
    }
}

@MainActor @Suite struct PinnedFolderEditTests {
    func tab(_ s: String) -> BrowserTab {
        BrowserTab(url: URL(string: "https://\(s).example")!, title: s, isPinned: true)
    }

    @Test func newFolderTakesTheTabsPlaceAndHoldsIt() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", pinned: [a, b, c])
        let id = space.newPinnedFolder(holding: b.id)!
        #expect(space.pinnedTree.map(\.id) == [a.id, id, c.id])
        #expect(PinnedOutline.folder(id, in: space.pinnedTree)?.children == [.tab(b.id)])
        #expect(PinnedOutline.folder(id, in: space.pinnedTree)?.name == "New Folder")
    }

    @Test func noFoldersInPrivate() {
        let space = Space(name: "P", isPrivate: true)
        #expect(space.newPinnedFolder() == nil)
    }

    @Test func renameOpenCloseAndDelete() {
        let a = tab("a"), b = tab("b")
        let space = Space(name: "S", pinned: [a, b])
        let id = space.newPinnedFolder(holding: a.id)!
        #expect(!space.renamePinnedFolder(id, to: "   "))
        #expect(space.renamePinnedFolder(id, to: " Work "))
        #expect(PinnedOutline.folder(id, in: space.pinnedLayout)?.name == "Work")
        space.setPinnedFolder(id, open: false)
        #expect(PinnedOutline.folder(id, in: space.pinnedLayout)?.isOpen == false)
        space.removePinnedFolder(id)
        // What it held stays pinned where the folder was.
        #expect(space.pinnedTree == [.tab(a.id), .tab(b.id)])
        #expect(space.pinned.map(\.id) == [a.id, b.id])
    }

    @Test func movingIntoAFolderKeepsPinnedInSidebarOrder() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", pinned: [a, b, c])
        let id = space.newPinnedFolder(holding: a.id)!
        space.movePinned(c.id, toFolder: id)
        #expect(PinnedOutline.folder(id, in: space.pinnedTree)?.children == [.tab(a.id), .tab(c.id)])
        // ⌘1…⌘9 follow the sidebar: a, c (in the folder), then b.
        #expect(space.pinned.map(\.id) == [a.id, c.id, b.id])
    }

    @Test func outOfAFolderLandsJustBelowTheOutermostFolder() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", pinned: [a, b, c])
        let outer = space.newPinnedFolder(holding: a.id)!
        let inner = space.newPinnedFolder(at: PinnedPlace(parent: outer, index: 1))!
        space.movePinned(b.id, toFolder: inner)
        #expect(PinnedOutline.path(of: b.id, in: space.pinnedTree) == [outer, inner])
        space.movePinned(b.id, toFolder: nil)
        #expect(space.pinnedTree.map(\.id) == [outer, b.id, c.id])
        // Already at the top level: stays put.
        space.movePinned(c.id, toFolder: nil)
        #expect(space.pinnedTree.map(\.id) == [outer, b.id, c.id])
    }

    @Test func reorderWithinALevelAndNoFolderIntoItself() {
        let a = tab("a"), b = tab("b"), c = tab("c")
        let space = Space(name: "S", pinned: [a, b, c])
        space.movePinned(c.id, to: PinnedPlace(parent: nil, index: 0))
        #expect(space.pinned.map(\.id) == [c.id, a.id, b.id])
        let f = space.newPinnedFolder()!
        let g = space.newPinnedFolder(at: PinnedPlace(parent: f, index: 0))!
        space.movePinned(f, to: PinnedPlace(parent: g, index: 0))
        #expect(PinnedOutline.path(of: g, in: space.pinnedTree) == [f])
    }

    @Test func liveFoldersCanBeToldApartAndRideAlong() {
        let a = tab("a"), b = tab("b")
        let live = PinnedFolder(name: "Feed", children: [.tab(b.id)],
                                live: LiveSource(kind: .feed(url: URL(string: "https://x.example/feed")!)))
        let space = Space(name: "S", pinned: [a, b])
        space.pinnedLayout = [.tab(a.id), .folder(live)]
        // iOS offers only ordinary folders as places to move a tab, and asks before editing one.
        #expect(space.ordinaryPinnedFolders.map(\.id).isEmpty)
        #expect(space.isLivePinned(live.id))
        #expect(space.isLivePinned(b.id))
        #expect(!space.isLivePinned(a.id))
        // Pinning elsewhere carries the Live Folder through untouched.
        let c = tab("c")
        space.pinned.append(c)
        space.setPinnedLayout(space.pinnedTree)
        #expect(space.pinnedTree == [.tab(a.id), .folder(live), .tab(c.id)])
        space.pinned.removeAll { $0.id == c.id }
        space.setPinnedLayout(space.pinnedTree)
        // Rows for a device that doesn't show Live Folders leave the folder and its tabs out.
        #expect(space.pinnedRows(selected: nil, showingLive: false).map(\.id) == [a.id])
        #expect(space.pinnedRows(selected: nil, showingLive: true).map(\.id) == [a.id, live.id, b.id])
    }
}
