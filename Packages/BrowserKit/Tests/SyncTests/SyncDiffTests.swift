import Foundation
import Testing
import BrowserCore
@testable import Sync

@MainActor @Suite struct SyncDiffTests {
    let base = RecordMapper.records(from: Fx.rich(), exclusions: Fx.agentExcluded).records

    func current(_ s: BrowserSnapshot) -> LocalRecords { RecordMapper.records(from: s, base: base, exclusions: Fx.agentExcluded) }

    @Test func noShadowOrNoStateMeansRejoinNeverDeletes() {
        #expect(SyncDiff.diff(base: nil, current: current(Fx.rich())) == .rejoinNeeded)
        #expect(SyncDiff.diff(base: base, current: nil) == .rejoinNeeded)
    }

    @Test func anEmptyFallbackStateIsJustAStateButTheShadowMustBeThere() {
        // With the shadow present, a fresh state with nothing in it really would delete everything; that's why a
        // missing or unreadable state.json must be reported as nil (rejoin), never as an empty snapshot.
        let fresh = Fx.snapshot(spaces: [Fx.space(500, "Personal")])
        let changes = SyncDiff.diff(base: base, current: current(fresh)).changes
        #expect(changes.contains { $0.isDelete })
    }

    @Test func nothingChangedNothingSent() {
        #expect(SyncDiff.diff(base: base, current: current(Fx.rich())).changes.isEmpty)
    }

    @Test func aNewTabIsACreateWithTheWholeBody() {
        var s = Fx.rich()
        s.spaces[1].today.append(Fx.tab(31))
        let changes = SyncDiff.diff(base: base, current: current(s)).changes
        #expect(changes.count == 1)
        guard case .set(let fields, let create) = changes[0].op else { Issue.record(); return }
        #expect(create)
        #expect(Set(fields.keys) == Set(RecordFields.tab))
        #expect(fields["page"] != nil)
    }

    @Test func aRecordTheShadowDeletedComingBackIsACreate() {
        // Reopening a closed tab keeps its id: the server has a tombstone, the shadow has nothing.
        var shadowBase = base
        shadowBase[Fx.key(.tab, 23)] = nil
        let changes = SyncDiff.diff(base: shadowBase, current: current(Fx.rich())).changes
        #expect(changes == [.create(Fx.key(.tab, 23), current(Fx.rich()).records[Fx.key(.tab, 23)]!)])
    }

    @Test func editsSendOnlyTheFieldsThatChangedAndNeverThePage() {
        var s = Fx.rich()
        s.spaces[0].name = "House"
        s.spaces[0].today[0].url = URL(string: "https://elsewhere.example/")
        s.spaces[0].today[0].customTitle = "Mine"
        let changes = SyncDiff.diff(base: base, current: current(s)).changes
        #expect(changes == [.set(Fx.key(.space, 1), ["name": .string("House")]),
                            .set(Fx.key(.tab, 20), ["customTitle": .string("Mine")])])
    }

    @Test func deletesAreSentButNotForFrozenRecords() {
        var s = Fx.rich()
        s.spaces[0].today.removeAll { $0.id == Fx.id(23) }
        // Tab 21 moves to a device-only address: frozen, not deleted.
        s.spaces[0].today[1].url = URL(string: "file:///Users/me/notes.html")
        let changes = SyncDiff.diff(base: base, current: current(s)).changes
        #expect(changes == [.delete(Fx.key(.tab, 23))])
    }

    @Test func deletingASpaceSendsOnlyTheSpace() {
        var s = Fx.rich()
        s.spaces.remove(at: 1)
        #expect(SyncDiff.diff(base: base, current: current(s)).changes == [.delete(Fx.key(.space, 2))])
    }

    @Test func parentsGoBeforeChildrenAndDeletesChildrenFirst() {
        var s = Fx.rich()
        let newSpace = Fx.space(5, "New", pinned: [Fx.tab(55, pinned: true)],
                                layout: [.folder(PinnedFolder(id: Fx.id(56), name: "A", children: [
                                    .folder(PinnedFolder(id: Fx.id(57), name: "B", children: [.tab(Fx.id(55))]))]))])
        s.spaces.append(newSpace)
        s.spaces[0].pinnedLayout = [.tab(Fx.id(10)), .tab(Fx.id(11)), .tab(Fx.id(12)), .tab(Fx.id(13)),
                                    .folder(PinnedFolder(id: Fx.id(60), name: "Feed", children: [.tab(Fx.id(61))],
                                                         live: LiveSource(kind: .feed(url: URL(string: "https://feed.example/rss")!))))]
        let keys = SyncDiff.diff(base: base, current: current(s)).changes.map(\.key)
        func at(_ k: RecordKey) -> Int { keys.firstIndex(of: k)! }
        #expect(at(Fx.key(.space, 5)) < at(Fx.key(.folder, 56)))
        #expect(at(Fx.key(.folder, 56)) < at(Fx.key(.folder, 57)))
        #expect(at(Fx.key(.folder, 57)) < at(Fx.key(.tab, 55)))
        // The removed folders are deleted after the moves of the tabs out of them, the inner one first.
        #expect(at(Fx.key(.tab, 12)) < at(Fx.key(.folder, 51)))
        #expect(at(Fx.key(.folder, 51)) < at(Fx.key(.folder, 50)))
    }

    @Test func aRefusedRecordIsntSentAgainUntilItChanges() {
        var s = Fx.rich()
        s.spaces[1].today.append(Fx.tab(31))
        let body = current(s).records[Fx.key(.tab, 31)]!
        #expect(SyncDiff.diff(base: base, current: current(s), refused: [Fx.key(.tab, 31): body]).changes.isEmpty)
        s.spaces[1].today[1].customTitle = "Renamed"
        #expect(SyncDiff.diff(base: base, current: current(s), refused: [Fx.key(.tab, 31): body]).changes.count == 1)
    }

    @Test func theOutboxIsLaidOverTheShadowSoAChangeIsFoundOnce() {
        let shadow = Shadow(records: base.map { SyncRecord(kind: $0.key.kind, id: $0.key.id, seq: 1, body: $0.value) })
        var s = Fx.rich()
        s.spaces[0].name = "House"
        var outbox = Outbox()
        let first = SyncDiff.diff(base: shadow.bodies(overlaying: outbox), current: current(s)).changes
        outbox.add(first, shadow: shadow)
        #expect(first.count == 1 && outbox.entries[0].baseSeq == 1)
        #expect(SyncDiff.diff(base: shadow.bodies(overlaying: outbox), current: current(s)).changes.isEmpty)
    }
}
