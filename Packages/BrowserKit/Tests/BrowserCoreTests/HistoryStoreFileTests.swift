import Foundation
import Testing
@testable import BrowserCore
@testable import Suggest

@Suite struct HistoryStoreFileTests {
    private func file() -> URL { FileManager.default.temporaryDirectory.appending(path: "history-\(UUID().uuidString).json") }

    @Test func keepsWhatWasVisited() async {
        let file = file(), url = URL(string: "https://example.com/a")!
        let first = HistoryStore(fileURL: file)
        await first.recordVisit(url: url, title: "Café menu", source: .typed)
        // Searched before it's saved: the words made for searching aren't part of the file.
        #expect(await first.candidates(matching: "caf", limit: 5).count == 1)
        await first.saveNow()
        let second = HistoryStore(fileURL: file)
        #expect(await second.candidates(matching: "menu", limit: 5).map(\.url) == [url])
        // Added to, not started over, when the first thing that happens is a visit.
        let third = HistoryStore(fileURL: file)
        await third.recordVisit(url: URL(string: "https://example.org")!, title: "Other", source: .link)
        #expect(await third.syncRows().count == 2)
    }

    @Test func onlyWritesWhenSomethingChanged() async throws {
        let file = file(), store = HistoryStore(fileURL: file)
        await store.saveNow()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        await store.recordVisit(url: URL(string: "https://example.com")!, title: "A", source: .link)
        await store.saveNow()
        try Data("untouched".utf8).write(to: file)
        await store.saveNow()
        #expect(try String(contentsOf: file, encoding: .utf8) == "untouched")
        await store.clearAll()
        await store.saveNow()
        #expect(try String(contentsOf: file, encoding: .utf8) == "{}")
    }

    @Test func findsAPageByItsNewTitle() async {
        let store = HistoryStore(fileURL: nil), url = URL(string: "https://example.com")!
        await store.recordVisit(url: url, title: "Before", source: .link)
        #expect(await store.candidates(matching: "before", limit: 5).count == 1)
        await store.updateTitle(url: url, title: "After")
        #expect(await store.candidates(matching: "before", limit: 5).isEmpty)
        #expect(await store.candidates(matching: "after", limit: 5).count == 1)
    }

    /// The quick search finds exactly what `Matcher.quality` does.
    @Test func quickSearchAgreesWithTheMatcher() {
        let titles = ["GitHub · Pull requests", "Cafe\u{301} Zürich", "Swift docs: windows & sidebars", "", "ÉCOLE d’été", "日本語のページ", "a-b_c.d 12*7"]
        let urls = ["https://www.GitHub.com/Foo/Bar?q=1", "https://example.com/", "http://docs.swift.org/window-group/", "https://xn--zrich-kva.ch/caf%C3%A9"].map { URL(string: $0)! }
        let queries = ["g", "git", "github.com/F", "github.com/f", "caf", "café", "cafe", "zür", "swift win", "docs  side", "win swift zzz", "https://www.git", "école", "été",
                       "日本", "12*7", " ", "", "b_c", "bar q", "d’é", "www.", "ub pull", "requests git", "x"]
        for title in titles { for url in urls { for q in queries {
            let quick = SearchText.Query(q).map { SearchText(url: url, title: title).matches($0, url: url, title: title) } ?? false
            #expect(quick == (Matcher.quality(query: q, url: url, title: title) != .none), "\(q) in \(title) at \(url)")
        } } }
    }
}
