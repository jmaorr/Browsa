import Foundation
import Testing
import BrowserCore
import Suggest
@testable import Sync

@MainActor @Suite struct SnapshotBuilderTests {
    let ex = Fx.agentExcluded
    var records: [RecordKey: RecordBody] { RecordMapper.records(from: Fx.rich(), exclusions: ex).records }

    func remap(_ s: BrowserSnapshot, base: [RecordKey: RecordBody]) -> [RecordKey: RecordBody] {
        RecordMapper.records(from: s, base: base, exclusions: ex).records
    }

    @Test func rebuildingFromItsOwnRecordsChangesNothing() {
        let old = Fx.rich()
        let (s, report) = SnapshotBuilder.build(from: records, onto: old, exclusions: ex)
        #expect(remap(s, base: records) == records)
        #expect(report.removedOpenTabIDs.isEmpty && report.held.isEmpty && report.remotePages.isEmpty)
        // Per-device things and things kept here are untouched.
        #expect(s.spaces.map(\.id) == old.spaces.map(\.id))
        #expect(s.spaces[0].selectedTabID == Fx.id(20))
        #expect(s.spaces[0].today.map(\.id) == old.spaces[0].today.map(\.id))
        #expect(s.spaces[0].today[0].interactionState == Data([1, 2]))
        #expect(s.spaces[0].today[1].windowKey == Fx.id(99))
        #expect(s.spaces[0].pinned.map(\.id) == old.spaces[0].pinned.map(\.id))
        #expect(PinnedOutline.folder(Fx.id(50), in: s.spaces[0].pinnedLayout!)?.isOpen == false)
        #expect(PinnedOutline.folder(Fx.id(60), in: s.spaces[0].pinnedLayout!)?.live != nil)
        #expect(s.settings?.allowLocalCertificateErrors == true)
        #expect(s.archive.map(\.id) == old.archive.map(\.id))
        #expect(s.favorites.map(\.id) == old.favorites.map(\.id))
    }

    @Test func aNewDeviceBuildsTheSameThingFromRecordsAlone() {
        let empty = Fx.snapshot(spaces: [], settings: nil)
        let (s, report) = SnapshotBuilder.build(from: records, onto: empty)
        #expect(remap(s, base: records) == records)
        #expect(s.spaces.map(\.name) == ["Home", "Work"])
        #expect(s.spaces[0].pinnedLayout != nil)
        #expect(PinnedOutline.tabIDs(s.spaces[0].pinnedLayout!) == [Fx.id(10), Fx.id(11), Fx.id(12)])
        #expect(s.settings?.searchEngine == .duckDuckGo)
        #expect(s.settings?.allowLocalCertificateErrors == false)
        #expect(report.remotePages[Fx.id(20)] == URL(string: "https://site20.example/"))
    }

    @Test func aRemotePageIsAppliedOnlyWhenItArrivesAndClearsTheRestoreState() {
        var r = records
        r[Fx.key(.tab, 20)]!["page"] = .object(["url": .string("https://new.example/"), "title": .string("New")])
        // Not named as an arriving page: the tab keeps its own address (it sends its own by explicit calls).
        let (kept, _) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(kept.spaces[0].today[0].url == URL(string: "https://site20.example/"))
        let (s, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex, remotePages: [Fx.id(20)])
        #expect(s.spaces[0].today[0].url == URL(string: "https://new.example/"))
        #expect(s.spaces[0].today[0].title == "New")
        #expect(s.spaces[0].today[0].interactionState == nil)
        #expect(report.remotePages == [Fx.id(20): URL(string: "https://new.example/")!])
    }

    @Test func movesBetweenSectionsFoldersAndSpaces() {
        var r = records
        let home = Fx.id(1).uuidString, work = Fx.id(2).uuidString
        r[Fx.key(.tab, 20)]!["place"] = Place(spaceId: work, section: .today, position: "Zz").json         // to Work, top
        r[Fx.key(.tab, 23)]!["place"] = Place(spaceId: home, section: .pinned, parentId: Fx.id(51).uuidString, position: "a5").json
        r[Fx.key(.tab, 10)]!["place"] = Place(spaceId: SyncIDs.archiveSpace, section: .archive, position: "Zz").json
        let (s, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(s.spaces[1].today.map(\.id) == [Fx.id(20), Fx.id(30)])
        #expect(PinnedOutline.path(of: Fx.id(23), in: s.spaces[0].pinnedLayout!) == [Fx.id(50), Fx.id(51)])
        #expect(s.spaces[0].pinned.first { $0.id == Fx.id(23) }?.isPinned == true)
        #expect(s.archive.first?.id == Fx.id(10) && s.archive.first?.isPinned == false)
        #expect(report.removedOpenTabIDs == [Fx.id(10)])
        #expect(remap(s, base: r) == r)
    }

    @Test func deletesRemoveAndReportTheTabsThatWereOpen() {
        var r = records
        r[Fx.key(.tab, 20)] = nil
        r[Fx.key(.space, 2)] = nil
        r[Fx.key(.tab, 30)] = nil
        let (s, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(!s.spaces.contains { $0.id == Fx.id(2) })
        #expect(report.removedOpenTabIDs == [Fx.id(20), Fx.id(30)])
        // The localhost and browsa:// tabs stay where they were.
        #expect(s.spaces[0].today.map(\.id) == [Fx.id(21), Fx.id(22), Fx.id(23)])
        #expect(s.spaces[0].pinned.contains { $0.id == Fx.id(13) })
    }

    @Test func recordsThatCantBePlacedYetAreHeldNotDropped() {
        var r = records
        r[Fx.key(.tab, 33)] = ["place": Place(spaceId: Fx.id(9).uuidString, section: .today, position: "a0").json]
        r[Fx.key(.tab, 34)] = ["place": Place(spaceId: Fx.id(1).uuidString, section: .pinned, parentId: Fx.id(58).uuidString, position: "a0").json]
        let (_, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(report.held == [Fx.key(.tab, 33), Fx.key(.tab, 34)])
    }

    @Test func theLowerTabIdKeepsAFavourite() {
        var r = records
        r[Fx.key(.tab, 20)]!["favouriteId"] = .string(Fx.id(70).uuidString)   // tab 21 also names it
        let (s, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(s.spaces[0].today[0].favoriteID == Fx.id(70))
        #expect(s.spaces[0].today[1].favoriteID == nil)
        #expect(report.releasedFavouriteTabIDs == [Fx.id(21)])
    }

    @Test func anUnknownFavouriteCountsAsNone() {
        var r = records
        r[Fx.key(.tab, 20)]!["favouriteId"] = .string(Fx.id(77).uuidString)
        let (s, _) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(s.spaces[0].today[0].favoriteID == nil)
        // And it doesn't look like an edit to clear it.
        #expect(SyncDiff.diff(base: r, current: RecordMapper.records(from: s, base: r, exclusions: ex)).changes.isEmpty)
    }

    @Test func thereIsAlwaysAnOrdinarySpace() {
        var r = records
        for key in r.keys where key.kind == .space || key.kind == .tab || key.kind == .folder { r[key] = nil }
        let (s, report) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        let made = try! #require(report.createdSpaceID)
        #expect(s.spaces.first?.id == made && s.spaces.first?.name == "Personal")
        #expect(s.spaces.contains { $0.id == Fx.id(3) })   // the Agent Space is still there
    }

    @Test func remoteSettingsApplyAndLocalOnesStay() {
        var r = records
        r[RecordKey(.setting, "archiveAfterHours")] = ["value": .number(48)]
        r[RecordKey(.setting, "futureThing")] = ["value": .bool(true)]
        let (s, _) = SnapshotBuilder.build(from: r, onto: Fx.rich(), exclusions: ex)
        #expect(s.settings?.archiveAfterHours == 48)
        #expect(s.settings?.allowLocalCertificateErrors == true)
    }
}
