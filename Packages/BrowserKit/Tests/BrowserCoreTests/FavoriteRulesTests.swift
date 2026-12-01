import Foundation
import Testing
import Suggest
@testable import BrowserCore

@MainActor @Suite struct FavoriteRulesTests {
    let gh = URL(string: "https://github.com")!
    let yt = URL(string: "https://www.youtube.com")!

    @Test func addingSkipsAnAddressAlreadyThereAndCountsOnTheOrder() {
        var favs: [Favorite] = []
        #expect(FavoriteRules.add(url: gh, title: "GitHub", to: &favs) != nil)
        #expect(FavoriteRules.add(url: URL(string: "https://github.com/")!, title: "Again", to: &favs) == nil)
        #expect(FavoriteRules.add(url: yt, title: "YouTube", to: &favs)?.order == 1)
        #expect(favs.count == 2)
        #expect(FavoriteRules.isFavorite(gh, in: favs))
    }

    @Test func twentyIsTheMostYouCanAdd() {
        var favs: [Favorite] = []
        for i in 0..<FavoriteRules.limit {
            #expect(FavoriteRules.add(url: URL(string: "https://site\(i).example")!, title: "\(i)", to: &favs) != nil)
        }
        #expect(FavoriteRules.limit == 20)
        #expect(FavoriteRules.isFull(favs))
        // No twenty-first, by the button or by making a tab a favourite.
        #expect(FavoriteRules.add(url: gh, title: "GitHub", to: &favs) == nil)
        let tab = BrowserTab(url: gh)
        let space = Space(name: "S", today: [tab])
        #expect(!FavoriteRules.canMakeFavorite(tab, in: favs))
        #expect(FavoriteRules.makeFavorite(tab, in: &favs, space: space) == nil)
        #expect(favs.count == 20)
        #expect(tab.favoriteID == nil)
        // A tab on an address that is already a favourite can still take its tile.
        let own = BrowserTab(url: URL(string: "https://site3.example")!)
        let other = Space(name: "T", today: [own])
        #expect(FavoriteRules.makeFavorite(own, in: &favs, space: other)?.isNew == false)
        // Room again once one goes.
        FavoriteRules.remove(favs[0], from: &favs, tabs: [])
        #expect(FavoriteRules.add(url: gh, title: "GitHub", to: &favs) != nil)
    }

    @Test func removingTurnsItsTabsBackIntoTodayTabs() {
        var favs: [Favorite] = []
        let fav = FavoriteRules.add(url: gh, title: "GitHub", to: &favs)!
        let owned = BrowserTab(url: gh)
        owned.favoriteID = fav.id
        let other = BrowserTab(url: yt)
        let space = Space(name: "A", today: [owned, other])
        #expect(space.listedToday.map(\.id) == [other.id])
        FavoriteRules.remove(fav, from: &favs, tabs: space.allTabs)
        #expect(favs.isEmpty)
        #expect(owned.favoriteID == nil)
        #expect(space.listedToday.map(\.id) == [owned.id, other.id])
    }

    @Test func renameClearsOnEmpty() {
        var favs: [Favorite] = []
        let fav = FavoriteRules.add(url: gh, title: "GitHub", to: &favs)!
        FavoriteRules.rename(fav.id, to: "Code", in: &favs)
        #expect(favs[0].customName == "Code")
        FavoriteRules.rename(fav.id, to: "", in: &favs)
        #expect(favs[0].customName == nil)
    }

    @Test func reorderBeforeATileOrToTheEnd() {
        var favs: [Favorite] = []
        let a = FavoriteRules.add(url: gh, title: "A", to: &favs)!
        let b = FavoriteRules.add(url: yt, title: "B", to: &favs)!
        let c = FavoriteRules.add(url: URL(string: "https://apple.com")!, title: "C", to: &favs)!
        FavoriteRules.move(c, before: a, in: &favs)
        #expect(FavoriteRules.sorted(favs).map(\.id) == [c.id, a.id, b.id])
        #expect(favs.map(\.order) == [0, 1, 2])
        FavoriteRules.move(c, before: nil, in: &favs)
        #expect(FavoriteRules.sorted(favs).map(\.id) == [a.id, b.id, c.id])
        FavoriteRules.move(fromOffsets: [2], toOffset: 0, in: &favs)
        #expect(FavoriteRules.sorted(favs).map(\.id) == [c.id, a.id, b.id])
    }

    @Test func openingGoesToTheOwnedTabFirst() {
        let fav = Favorite(url: gh, title: "GitHub", order: 0)
        let plain = BrowserTab(url: gh)
        let owned = BrowserTab(url: URL(string: "https://github.com/somewhere")!)
        owned.favoriteID = fav.id
        let space = Space(name: "A", today: [plain, owned])
        #expect(FavoriteRules.opening(fav, in: space) == .select(owned))
    }

    @Test func openingFallsBackToAListedTabOnTheAddress() {
        let fav = Favorite(url: gh, title: "GitHub", order: 0)
        let pinned = BrowserTab(url: URL(string: "https://github.com/")!, isPinned: true)
        let space = Space(name: "A", pinned: [pinned])
        #expect(FavoriteRules.opening(fav, in: space) == .select(pinned))
        // A tab this window doesn't list doesn't count.
        #expect(FavoriteRules.opening(fav, in: space, isListed: { _ in false }) == .openNew)
    }

    @Test func openingElseMakesANewTab() {
        let fav = Favorite(url: gh, title: "GitHub", order: 0)
        let space = Space(name: "A", today: [BrowserTab(url: yt)])
        #expect(FavoriteRules.opening(fav, in: space) == .openNew)
    }

    @Test func aFavouriteTileIsLitWhileItsTabIsCurrent() {
        let fav = Favorite(url: gh, title: "GitHub", order: 0)
        let owned = BrowserTab(url: gh)
        owned.favoriteID = fav.id
        #expect(FavoriteRules.isLit(fav, current: owned))
        #expect(!FavoriteRules.isLit(fav, current: BrowserTab(url: gh)))
        #expect(!FavoriteRules.isLit(fav, current: nil))
    }

    @Test func makingATabAFavouriteGivesItToTheNewTile() {
        var favs: [Favorite] = []
        let a = BrowserTab(url: gh)
        let space = Space(name: "S", today: [a])
        #expect(FavoriteRules.canMakeFavorite(a, in: favs))
        let made = FavoriteRules.makeFavorite(a, in: &favs, space: space)
        #expect(made?.isNew == true)
        #expect(a.favoriteID == made?.favorite.id)
        #expect(space.listedToday.isEmpty)
        #expect(!FavoriteRules.canMakeFavorite(BrowserTab(url: gh), in: favs))
        #expect(!FavoriteRules.canMakeFavorite(BrowserTab(url: yt, isPrivate: true), in: favs))
        #expect(!FavoriteRules.canMakeFavorite(BrowserTab(url: nil), in: favs))
    }

    @Test func aPinnedTabMadeAFavouriteGoesToTheEndOfToday() {
        // The Mac's drag onto the tiles: the pinned tab leaves the pinned section for the end of Today.
        var favs: [Favorite] = []
        let p = BrowserTab(url: gh, isPinned: true), x = BrowserTab(url: yt), y = BrowserTab(url: URL(string: "https://y.example")!)
        let space = Space(name: "S", pinned: [p], today: [x, y])
        FavoriteRules.makeFavorite(p, in: &favs, space: space)
        #expect(space.pinned.isEmpty)
        #expect(space.today.map(\.id) == [x.id, y.id, p.id])
        #expect(!p.isPinned)
        #expect(p.favoriteID == favs.first?.id)
    }

    @Test func droppedBetweenTilesItTakesThatPlace() {
        var favs: [Favorite] = []
        let first = FavoriteRules.add(url: yt, title: "YouTube", to: &favs)!
        let second = FavoriteRules.add(url: URL(string: "https://apple.com")!, title: "Apple", to: &favs)!
        let a = BrowserTab(url: gh)
        let space = Space(name: "S", today: [a])
        let made = FavoriteRules.makeFavorite(a, at: 1, in: &favs, space: space)!
        #expect(FavoriteRules.sorted(favs).map(\.id) == [first.id, made.favorite.id, second.id])
    }

    @Test func anAddressAlreadyAFavouriteStillTakesTheTab() {
        var favs: [Favorite] = []
        let existing = FavoriteRules.add(url: gh, title: "GitHub", to: &favs)!
        let a = BrowserTab(url: gh)
        let made = FavoriteRules.makeFavorite(a, in: &favs, space: Space(name: "S", today: [a]))
        #expect(made?.isNew == false)
        #expect(a.favoriteID == existing.id)
        #expect(favs.count == 1)
    }
}
