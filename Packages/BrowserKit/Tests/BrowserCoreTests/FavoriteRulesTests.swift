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
}
