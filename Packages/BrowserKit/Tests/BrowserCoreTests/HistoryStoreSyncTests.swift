import Foundation
import Testing
import Suggest
@testable import BrowserCore

@Suite struct HistoryStoreSyncTests {
    let a = URL(string: "https://www.example.com/a/")!
    let t0 = Date(timeIntervalSince1970: 1_764_000_000)

    @Test func rowsAreReadByNormalisedAddress() async {
        let store = HistoryStore(fileURL: nil)
        await store.recordVisit(url: a, title: "A", source: .typed, at: t0)
        await store.recordVisit(url: a, title: "A again", source: .link, at: t0.addingTimeInterval(60))
        let rows = await store.syncRows()
        #expect(rows == [HistoryStore.SyncRow(key: "example.com/a", url: a, title: "A again", visitCount: 2,
                                              lastVisit: t0.addingTimeInterval(60))])
    }

    @Test func applyingRowsSetsTotalsAndAddsNewOnes() async {
        let store = HistoryStore(fileURL: nil)
        await store.recordVisit(url: a, title: "A", source: .typed, at: t0)
        let b = URL(string: "https://b.example/")!
        await store.applySyncRows([
            .init(key: "example.com/a", url: a, title: "Newer", visitCount: 5, lastVisit: t0.addingTimeInterval(100)),
            .init(key: "b.example", url: b, title: "B", visitCount: 3, lastVisit: t0),
        ])
        let rows = Dictionary(uniqueKeysWithValues: await store.syncRows().map { ($0.key, $0) })
        #expect(rows["example.com/a"]?.visitCount == 5 && rows["example.com/a"]?.title == "Newer")
        #expect(rows["example.com/a"]?.lastVisit == t0.addingTimeInterval(100))
        #expect(rows["b.example"]?.visitCount == 3)
        #expect(await store.candidates(matching: "b.example", limit: 5).first?.url == b)
    }

    @Test func removingRowsHonoursTheTimeAndOneKey() async {
        let store = HistoryStore(fileURL: nil)
        await store.recordVisit(url: a, title: "A", source: .typed, at: t0)
        await store.recordVisit(url: URL(string: "https://late.example/")!, title: "L", source: .typed, at: t0.addingTimeInterval(500))
        #expect(await store.removeSyncRows(before: t0, key: "late.example").isEmpty)
        #expect(await store.removeSyncRows(before: t0.addingTimeInterval(10)) == ["example.com/a"])
        #expect(await store.syncRows().map(\.key) == ["late.example"])
    }
}
