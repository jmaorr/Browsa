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

    // MARK: Where folders stay

    /// A Space from a picture of its sidebar: "a F(b c) d". Capitals are folders.
    private func space(_ picture: String) -> (Space, [String: UUID]) {
        let space = Space(name: "S"); var ids: [String: UUID] = [:], today: [BrowserTab] = [], empty: [String] = []
        for word in picture.split(separator: " ", omittingEmptySubsequences: true).map(String.init).joined(separator: " ").matches(of: /([A-Z])\(([a-z ]*)\)|[a-z]/) {
            if let name = word.output.1.map(String.init) {
                let f = PinnedFolder(name: name); space.todayFolders.append(f); ids[name] = f.id
                let inside = word.output.2.map { $0.split(separator: " ").map(String.init) } ?? []
                if inside.isEmpty { empty.append(name) }
                for n in inside { let t = tab(n, in: f.id); ids[n] = t.id; today.append(t) }
            } else { let t = tab(String(word.output.0)); ids[String(word.output.0)] = t.id; today.append(t) }
        }
        space.today = today
        space.holdEmptyFolders(in: picture.filter(\.isLetter).compactMap { ids[String($0)] })
        return (space, ids)
    }

    private func lines(_ s: Space, hiding: UUID? = nil) -> [TodayLine] { TodayOutline.lines(s.today, all: s.today, folders: s.todayFolders, hiding: hiding) }

    private func picture(_ s: Space) -> String {
        var out: [String] = [], open: String?
        func close() { if let o = open { out.append(o.trimmingCharacters(in: .whitespaces) + ")"); open = nil } }
        for line in lines(s) {
            switch line {
            case .folder(let f): close(); open = f.name + "("
            case .tab(let t, let f):
                let n = String(t.url!.host()!.prefix(1))
                if f == nil { close(); out.append(n) } else { open! += n + " " }
            }
        }
        close()
        return out.joined(separator: " ")
    }

    private func drop(_ n: String, at index: Int, in folder: String? = nil, _ s: Space, _ ids: [String: UUID]) {
        let t = s.today.first { $0.id == ids[n] }!
        s.placeToday(t, row: [t], at: index, folder: folder.flatMap { ids[$0] }, lines: lines(s, hiding: t.id)) {
            TabRules.move($0, before: $1, pinned: false, from: s, to: s)
        }
    }

    private func put(_ n: String, into folder: String, _ s: Space, _ ids: [String: UUID]) {
        let l = lines(s, hiding: ids[n])
        drop(n, at: TodayOutline.end(of: ids[folder]!, in: l), in: folder, s, ids)
    }

    @Test(arguments: [("a b F(c) d", "a", "b F(c a) d"), ("a F(b) c d", "d", "a F(b d) c"),
                      ("a b F() c d", "a", "b F(a) c d"), ("a b F() c d", "d", "a b F(d) c"),
                      ("a F()", "a", "F(a)"), ("F(a) b G() c", "a", "F() b G(a) c")])
    func puttingATabInAFolderLeavesTheFolderThere(_ before: String, _ n: String, _ after: String) {
        let (s, ids) = space(before)
        #expect(picture(s) == before)
        put(n, into: after.contains("G(") ? "G" : "F", s, ids)
        #expect(picture(s) == after)
    }

    @Test(arguments: [("a F(b) c d", "b", 4, "a F() c d b"), ("a F(b) c d", "b", 0, "b a F() c d"), ("a F(b) c", "b", 2, "a F() b c"),
                      ("a F(b) c", "b", 1, "a b F() c"), ("a F(b c) d", "b", 4, "a F(c) d b"), ("a F(b c) d", "b", 0, "b a F(c) d")])
    func takingATabOutLeavesTheFolderThere(_ before: String, _ n: String, _ index: Int, _ after: String) {
        let (s, ids) = space(before)
        drop(n, at: index, s, ids)
        #expect(picture(s) == after)
    }

    @Test func aFolderWhoseTabsAreScatteredStaysWhenItsFirstLeaves() {
        let (s, ids) = space("F(a b) c d")
        s.today = [s.today[0], s.today[2], s.today[1], s.today[3]]
        #expect(picture(s) == "F(a b) c d")
        drop("a", at: 4, s, ids)
        #expect(picture(s) == "F(b) c d a")
    }

    @Test func anEmptyFolderKeepsItsPlaceAsTabsComeAndGo() {
        let (s, ids) = space("a F(b) c d")
        s.today.removeAll { $0.id == ids["b"] }
        #expect(picture(s) == "a F() c d")
        s.today.insert(tab("n"), at: 0)
        #expect(picture(s) == "n a F() c d")
        // The tab it stood before moves away, then closes.
        drop("c", at: 0, s, ids)
        #expect(picture(s) == "c n a F() d")
        s.today.removeAll { $0.id == ids["d"] }
        #expect(picture(s) == "c n a F()")
    }

    @Test func foldersMoveWithOrWithoutTabs() {
        for (before, index, after) in [("a F() b c", 3, "a b c F()"), ("a F(b c) d", 2, "a d F(b c)"), ("a F() b c", 0, "F() a b c"), ("F() G() a", 1, "G() F() a")] {
            let (s, ids) = space(before)
            s.placeTodayFolder(ids["F"]!, at: index, lines: lines(s, hiding: ids["F"])) { TabRules.move($0, before: $1, pinned: false, from: s, to: s) }
            #expect(picture(s) == after)
        }
    }

    /// Whatever is dragged where, everything else keeps its order.
    @Test func nothingElseEverMoves() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let (s, ids) = space("a F(b c) d G() e H(f) g")
            for _ in 0..<12 {
                let n = ["a", "b", "c", "d", "e", "f", "g"].randomElement(using: &random)!
                let rest = lines(s, hiding: ids[n]), index = Int.random(in: 0...rest.count, using: &random)
                // As the sidebar does: between a folder's tabs it's in it, after its last (or an empty one's line) it may be.
                let after = index > 0 ? (rest[index - 1].folderID ?? (rest[index - 1].isFolder ? rest[index - 1].id : nil)) : nil
                let inside = index < rest.count ? rest[index].folderID : nil
                let folder = inside ?? (Bool.random(using: &random) ? after : nil)
                let t = s.today.first { $0.id == ids[n] }!
                s.placeToday(t, row: [t], at: index, folder: folder, lines: rest) { TabRules.move($0, before: $1, pinned: false, from: s, to: s) }
                var expected = rest.map(\.id); expected.insert(t.id, at: index)
                #expect(lines(s).map(\.id) == expected)
                #expect(t.todayFolderID == folder)
            }
        }
    }

    @Test func aTabOpenedFromInsideAFolderGoesBelowIt() {
        let (s, ids) = space("F(a b) c")
        var opening = TabPlacement()
        let new = tab("n")
        opening.place(new, in: s, at: 1, opener: s.today[0])
        #expect(picture(s) == "F(a b) n c")
        s.today.removeAll { $0.id == ids["a"] }
        #expect(picture(s) == "F(b) n c")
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
        // Its Space is there: still only there. Its Space is gone: everywhere, rather than nowhere.
        #expect(FavoriteRules.shown(list, in: two, of: [Space(id: one, name: "One"), Space(id: two, name: "Two")]).isEmpty)
        #expect(FavoriteRules.shown(list, in: two, of: [Space(id: two, name: "Two")]).count == 1)
        // Another Space can have it too, and adding it for all of them leaves one.
        #expect(FavoriteRules.add(url: url, title: "A", to: &list, in: two, onlyThere: true) != nil)
        #expect(list.count == 2)
        #expect(FavoriteRules.add(url: url, title: "A", to: &list, in: UUID()) != nil)
        #expect(list.count == 1 && list[0].spaceID == nil)
    }
}
