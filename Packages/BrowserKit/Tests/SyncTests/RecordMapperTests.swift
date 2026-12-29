import Foundation
import Testing
import BrowserCore
@testable import Sync

@MainActor @Suite struct RecordMapperTests {
    let mapped = RecordMapper.records(from: Fx.rich(), exclusions: Fx.agentExcluded)
    var r: [RecordKey: RecordBody] { mapped.records }

    @Test func spacesCarryTheirLookAndOrderButNothingPerDevice() {
        let home = r[Fx.key(.space, 1)]!
        #expect(home["name"] == .string("Home"))
        #expect(home["symbol"] == .string("star"))
        #expect(home["colorIndex"] == .number(1))
        #expect(home["themeHue"] == .null && home["appearance"] == .null)
        // Grain is only sent once a Space has some, so one without stays as earlier versions wrote it.
        #expect(Set(home.keys) == Set(RecordFields.space).subtracting(["themeGrain", "themeMix"]))
        let work = r[Fx.key(.space, 2)]!
        #expect(home["position"]!.stringValue! < work["position"]!.stringValue!)
    }

    @Test func grainIsSentOnceASpaceHasSome() {
        var snapshot = Fx.rich()
        let i = snapshot.spaces.firstIndex { $0.id == Fx.id(1) }!
        snapshot.spaces[i].themeGrain = 0.4
        let sent = RecordMapper.records(from: snapshot, exclusions: Fx.agentExcluded).records
        #expect(sent[Fx.key(.space, 1)]?["themeGrain"] == .number(0.4))
        let mix = [ThemePoint(hue: 268, strength: 0.9), ThemePoint(hue: 24.5, strength: 0.75)]
        snapshot.spaces[i].themeMix = mix
        let mixed = RecordMapper.records(from: snapshot, exclusions: Fx.agentExcluded).records[Fx.key(.space, 1)]?["themeMix"]
        #expect(mixed?.stringValue.flatMap(ThemePoint.points) == mix)
        #expect(ThemePoint.points("nonsense") == nil)
    }

    @Test func theAgentSpaceAndEverythingInItStaysHere() {
        #expect(r[Fx.key(.space, 3)] == nil)
        #expect(r[Fx.key(.tab, 40)] == nil)
        #expect(mapped.frozen.contains(Fx.key(.space, 3)) && mapped.frozen.contains(Fx.key(.tab, 40)))
    }

    @Test func pinnedFoldersFlattenToPlaces() {
        let top = Place(json: r[Fx.key(.tab, 10)]?["place"])!
        let work = Place(json: r[Fx.key(.folder, 50)]?["place"])!
        let inWork = Place(json: r[Fx.key(.tab, 11)]?["place"])!
        let inner = Place(json: r[Fx.key(.folder, 51)]?["place"])!
        let innerTab = Place(json: r[Fx.key(.tab, 12)]?["place"])!
        let home = Fx.id(1).uuidString
        #expect(top == Place(spaceId: home, section: .pinned, parentId: nil, position: top.position))
        #expect(work.parentId == nil && work.section == .pinned && top.position < work.position)
        #expect(inWork.parentId == Fx.id(50).uuidString && inner.parentId == Fx.id(50).uuidString)
        #expect(inWork.position < inner.position)
        #expect(innerTab.parentId == Fx.id(51).uuidString)
        #expect(r[Fx.key(.folder, 50)]?["name"] == .string("Work"))
        // Whether a folder is open is per device.
        #expect(r[Fx.key(.folder, 50)]?["isOpen"] == nil)
    }

    @Test func liveFoldersAndDeviceOnlyTabsAreFrozenNotSent() {
        for key in [Fx.key(.folder, 60), Fx.key(.tab, 61), Fx.key(.tab, 13), Fx.key(.tab, 22)] {
            #expect(r[key] == nil, "\(key)")
            #expect(mapped.frozen.contains(key), "\(key)")
        }
    }

    @Test func tabsCarryPlacePageTimeFavouriteAndName() {
        let t = r[Fx.key(.tab, 21)]!
        #expect(Set(t.keys) == Set(RecordFields.tab))
        #expect(t["page"] == .object(["url": .string("https://site21.example/"), "title": .string("Tab 21")]))
        #expect(t["lastActive"] == .number(1_764_460_800_000))
        #expect(t["favouriteId"] == .string(Fx.id(70).uuidString))
        let today = Place(json: t["place"])!
        #expect(today.section == .today && today.parentId == nil)
        #expect(Place(json: r[Fx.key(.tab, 20)]?["place"])!.position < today.position)
    }

    @Test func theArchiveIsOneListUnderTheReservedSpace() {
        let a = Place(json: r[Fx.key(.tab, 80)]?["place"])!
        let b = Place(json: r[Fx.key(.tab, 81)]?["place"])!
        #expect(a.spaceId == SyncIDs.archiveSpace && a.section == .archive)
        #expect(a.position < b.position)   // newest first, as the archive shows
    }

    @Test func favouritesSavedSitesAndSettings() {
        #expect(r[Fx.key(.favourite, 71)]?["name"] == .string("News"))
        #expect(r[Fx.key(.favourite, 70)]!["position"]!.stringValue! < r[Fx.key(.favourite, 71)]!["position"]!.stringValue!)
        #expect(r[Fx.key(.saved, 90)] == ["url": .string("https://read.example"), "title": .string("Read"),
                                          "savedAt": .number(1_764_000_000_000)])
        #expect(r[RecordKey(.setting, "searchEngine")]?["value"] != nil)
        #expect(r[RecordKey(.setting, "externalLinksSpaceID")]?["value"] == .string(Fx.id(2).uuidString))
        #expect(r[RecordKey(.setting, "allowLocalCertificateErrors")] == nil)
        #expect(r[RecordKey(.setting, "profiles")] == nil)
        #expect(r[RecordKey(.setting, "sitePermissions")] == nil)
    }

    @Test func fieldsFromANewerVersionAreKept() {
        var base = r
        base[Fx.key(.tab, 20)]!["pinnedColour"] = .string("red")
        base[Fx.key(.space, 1)]!["wallpaper"] = .object(["kind": .string("gradient")])
        let again = RecordMapper.records(from: Fx.rich(), base: base, exclusions: Fx.agentExcluded)
        #expect(again.records[Fx.key(.tab, 20)]?["pinnedColour"] == .string("red"))
        #expect(again.records[Fx.key(.space, 1)]?["wallpaper"] == .object(["kind": .string("gradient")]))
        #expect(SyncDiff.diff(base: base, current: again).changes.isEmpty)
    }

    @Test func positionsAreKeptSoAMoveChangesOneRecord() {
        var s = Fx.rich()
        // Move the last Today tab to the top.
        s.spaces[0].today = [s.spaces[0].today[3]] + s.spaces[0].today[0..<3]
        let moved = RecordMapper.records(from: s, base: r, exclusions: Fx.agentExcluded)
        let changes = SyncDiff.diff(base: r, current: moved).changes
        #expect(changes.map(\.key) == [Fx.key(.tab, 23)])
        #expect(changes.first.map { if case .set(let f, false) = $0.op { Array(f.keys) } else { [] } } == ["place"])
    }

    @Test func aTabOnAFavouriteThisDeviceDoesntHaveKeepsTheLink() {
        var base = r
        base[Fx.key(.tab, 20)]!["favouriteId"] = .string(Fx.id(77).uuidString)   // not among the favourites here
        let again = RecordMapper.records(from: Fx.rich(), base: base, exclusions: Fx.agentExcluded)
        #expect(again.records[Fx.key(.tab, 20)]?["favouriteId"] == .string(Fx.id(77).uuidString))
    }
}
