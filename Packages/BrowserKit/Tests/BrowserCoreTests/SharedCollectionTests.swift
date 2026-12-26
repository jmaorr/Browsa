import Testing
import Foundation
@testable import BrowserCore

@Suite struct SharedCollectionTests {
    private func page(_ t: String, _ u: String) -> SharedCollection.Item { .init(title: t, url: URL(string: u)!) }

    @Test func aLinkBringsBackWhatWentIn() throws {
        let made = SharedCollection(name: "Trip ✈️", items: [page("Trains", "https://ns.nl/a?b=1#c"), .init(folder: "Eat", children: [page("Bakery", "https://example.com/é")])])
        let link = try #require(made.link())
        #expect(link.absoluteString.hasPrefix("https://browsa.app/c/#"))
        let read = try #require(SharedCollection(link: link))
        #expect(read == made.cleaned())
        #expect(read.count == 2)
    }

    @Test func onlyWebPagesAndNoSignIns() {
        let c = SharedCollection(name: "x", items: [page("a", "file:///etc/passwd"), page("b", "javascript:alert(1)"), page("c", "browsa://note/1"),
                                                    page("d", "https://me:secret@example.com/x"), .init(folder: "empty", children: [])]).cleaned()
        #expect(c.i == [page("d", "https://example.com/x")])
        #expect(SharedCollection(name: "x", items: [page("a", "file:///a")]).link() == nil)
    }

    @Test func otherLinksAndBrokenOnesAreRefused() {
        for s in ["https://browsa.app/c/", "https://browsa.app/c/#", "https://browsa.app/c/#%%%", "https://browsa.app/c/#abcd", "https://evil.example/c/#abcd", "http://browsa.app/c/#abcd"] {
            #expect(URL(string: s).flatMap(SharedCollection.init(link:)) == nil)
        }
    }

    @Test func itStopsAtItsLimits() {
        let many = SharedCollection(name: "x", items: (0..<900).map { page("\($0)", "https://example.com/\($0)") })
        #expect(many.cleaned().count == 300)
        var deep = SharedCollection.Item(folder: "f", children: [page("a", "https://a.com")])
        for _ in 0..<10 { deep = .init(folder: "f", children: [deep]) }
        #expect(SharedCollection(name: "x", items: [deep]).cleaned().count == 0)
    }
}
