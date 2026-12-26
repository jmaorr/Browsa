import Foundation
import Testing
@testable import BrowserCore
@testable import Suggest

@MainActor @Suite struct TodayFoldersTests {
    private func tab(_ n: String, in folder: UUID? = nil) -> BrowserTab {
        let t = BrowserTab(url: URL(string: "https://\(n).example")!)
        t.todayFolderID = folder
        return t
    }

    @Test func folderSitsWhereItsFirstTabIs() {
        let f = PinnedFolder(name: "Work"), a = tab("a"), b = tab("b", in: f.id), c = tab("c"), d = tab("d", in: f.id)
        let all = [a, b, c, d]
        #expect(TodayOutline.lines(all, all: all, folders: [f]).map(\.id) == [a.id, f.id, b.id, d.id, c.id])
        // An unknown folder's tabs are ordinary tabs.
        #expect(TodayOutline.lines(all, all: all, folders: []).map(\.id) == all.map(\.id))
    }

    @Test func closedFolderStillShowsTheTabOnScreen() {
        let f = PinnedFolder(name: "Work", isOpen: false), a = tab("a", in: f.id), b = tab("b", in: f.id)
        #expect(TodayOutline.lines([a, b], all: [a, b], folders: [f], selected: b.id).map(\.id) == [f.id, b.id])
    }

    @Test func emptyFolderShowsFirstUnlessItsTabsAreInAnotherWindow() {
        let f = PinnedFolder(name: "Work"), a = tab("a"), away = tab("b", in: f.id)
        #expect(TodayOutline.lines([a], all: [a], folders: [f]).map(\.id) == [f.id, a.id])
        #expect(TodayOutline.lines([a], all: [a, away], folders: [f]).map(\.id) == [a.id])
    }

    @Test func foldersAndTheirLookSurviveSaving() throws {
        let f = PinnedFolder(name: "Work", color: "teal", symbol: "star")
        let again = try JSONDecoder().decode(PinnedFolder.self, from: JSONEncoder().encode(f))
        #expect(again.color == "teal" && again.symbol == "star")
    }

    @Test func favouriteKeptToOneSpaceShowsOnlyThere() {
        let one = UUID(), two = UUID(), url = URL(string: "https://a.example")!
        var list: [Favorite] = []
        #expect(FavoriteRules.add(url: url, title: "A", to: &list, in: one, onlyThere: true) != nil)
        #expect(FavoriteRules.shown(list, in: one).count == 1)
        #expect(FavoriteRules.shown(list, in: two).isEmpty)
        // Another Space can have it too, and adding it for all of them leaves one.
        #expect(FavoriteRules.add(url: url, title: "A", to: &list, in: two, onlyThere: true) != nil)
        #expect(list.count == 2)
        #expect(FavoriteRules.add(url: url, title: "A", to: &list, in: UUID()) != nil)
        #expect(list.count == 1 && list[0].spaceID == nil)
    }
}
