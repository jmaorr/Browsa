import Foundation
import Testing
@testable import BrowserCore

@MainActor @Suite struct SpaceRulesTests {
    func spaces() -> [Space] {
        [Space(name: "Personal", colorIndex: 0), Space(name: "Work", colorIndex: 1)]
    }

    @Test func newSpaceIsNamedAfterTheRegularCountAndTakesTheFirstFreeColour() {
        var list = spaces()
        let added = SpaceRules.add(to: &list)
        #expect(added.name == "Space 3")
        #expect(added.colorIndex == 2)
        #expect(added.symbol == "circle.fill")
        #expect(list.last?.id == added.id)
    }

    @Test func whenEveryColourIsUsedTheNewSpaceCountsOnFromTheList() {
        var list = (0..<6).map { Space(name: "S\($0)", colorIndex: $0) }
        let added = SpaceRules.add(to: &list)
        #expect(added.colorIndex == 6)
    }

    @Test func privateStaysLastWhenASpaceIsAdded() {
        var list = spaces() + [Space(name: "Private", isPrivate: true)]
        let added = SpaceRules.add(to: &list)
        #expect(list.map(\.name) == ["Personal", "Work", "Space 3", "Private"])
        // Private doesn't count towards the name.
        #expect(added.name == "Space 3")
    }

    @Test func privateDoesntTakeAColourFromANewSpace() {
        // Private is grey, so its colour number is free for others.
        var list = [Space(name: "Work", colorIndex: 1), Space(name: "Private", colorIndex: 0, isPrivate: true)]
        #expect(SpaceRules.add(to: &list).colorIndex == 0)
    }

    @Test func theEmptyPrivateSpaceComesAndGoesWithTheSetting() {
        var list = spaces()
        SpaceRules.fitPrivateSpace(in: &list, showsWhenEmpty: true)
        #expect(list.map(\.name) == ["Personal", "Work", "Private"])
        #expect(list.last?.isPrivate == true)
        let made = list.last?.id
        // Already there: the same one stays.
        SpaceRules.fitPrivateSpace(in: &list, showsWhenEmpty: true)
        #expect(list.map(\.id).last == made)
        #expect(list.count == 3)
        SpaceRules.fitPrivateSpace(in: &list, showsWhenEmpty: false)
        #expect(list.map(\.name) == ["Personal", "Work"])
    }

    @Test func aPrivateSpaceWithTabsStaysWhateverTheSetting() {
        var list = spaces()
        SpaceRules.fitPrivateSpace(in: &list, showsWhenEmpty: true)
        list[2].today = [BrowserTab(url: nil, isPrivate: true)]
        SpaceRules.fitPrivateSpace(in: &list, showsWhenEmpty: false)
        #expect(list.count == 3)
    }

    @Test func deletingForgetsTheExternalLinksSpaceAndNeverTakesTheLastOne() {
        var list = spaces()
        var settings = BrowserSettings()
        settings.externalLinksSpaceID = list[1].id
        #expect(SpaceRules.delete(list[1], from: &list, settings: &settings))
        #expect(list.map(\.name) == ["Personal"])
        #expect(settings.externalLinksSpaceID == nil)
        #expect(!SpaceRules.delete(list[0], from: &list, settings: &settings))
        #expect(list.count == 1)
    }

    @Test func movingBeforeAnotherSpaceKeepsPrivateLast() {
        var list = spaces() + [Space(name: "Third")] + [Space(name: "Private", isPrivate: true)]
        SpaceRules.move(list[2].id, to: list[0].id, in: &list)
        #expect(list.map(\.name) == ["Third", "Personal", "Work", "Private"])
        // Private can't be moved, nor be a target.
        SpaceRules.move(list[3].id, to: list[0].id, in: &list)
        SpaceRules.move(list[0].id, to: list[3].id, in: &list)
        #expect(list.map(\.name) == ["Third", "Personal", "Work", "Private"])
    }

    @Test func movingByOffsetsCountsOnlyRegularSpaces() {
        var list = spaces() + [Space(name: "Third"), Space(name: "Private", isPrivate: true)]
        SpaceRules.move(fromOffsets: [0], toOffset: 3, in: &list)
        #expect(list.map(\.name) == ["Work", "Third", "Personal", "Private"])
    }

    @Test func aListWithNoRegularSpaceGetsADefaultOneInsteadOfTrapping() {
        var empty: [Space] = []
        let made = SpaceRules.ensureRegularSpace(in: &empty)
        #expect(made?.name == "Personal")
        #expect(empty.count == 1)

        var onlyPrivate = [Space(name: "Private", isPrivate: true)]
        SpaceRules.ensureRegularSpace(in: &onlyPrivate)
        #expect(onlyPrivate.map(\.name) == ["Personal", "Private"])

        var fine = spaces()
        #expect(SpaceRules.ensureRegularSpace(in: &fine) == nil)
        #expect(fine.count == 2)
    }

    @Test func arrayMoveMatchesSwiftUISemantics() {
        #expect([1, 2, 3, 4].movingElements(fromOffsets: [0], toOffset: 4) == [2, 3, 4, 1])
        #expect([1, 2, 3, 4].movingElements(fromOffsets: [3], toOffset: 0) == [4, 1, 2, 3])
        #expect([1, 2, 3, 4].movingElements(fromOffsets: [0, 2], toOffset: 2) == [2, 1, 3, 4])
        #expect([1, 2, 3, 4].movingElements(fromOffsets: [1], toOffset: 1) == [1, 2, 3, 4])
    }
}

@MainActor @Suite struct SpaceColorsTests {
    @Test func untouchedSpaceUsesItsPaletteColour() {
        let s = Space(name: "A", colorIndex: 7)
        #expect(SpaceColors.accent(for: s) == .palette(1))
        #expect(SpaceColors.hue(of: s) == 24)
    }

    @Test func aHuePickedOnTheMacWins() {
        let s = Space(name: "A", colorIndex: 0)
        s.themeHue = 135
        #expect(SpaceColors.hue(of: s) == 135)
        #expect(SpaceColors.accent(for: s) == .rgb(SpaceColors.hsl(135, SpaceColors.saturation, 0.55)))
    }

    @Test func aShadeAloneStillUsesThePaletteHue() {
        let s = Space(name: "A", colorIndex: 2)
        s.themeShade = 0.8
        #expect(SpaceColors.accent(for: s) == .rgb(SpaceColors.hsl(180, SpaceColors.saturation, 0.55)))
    }

    @Test func privateIsGrey() {
        let s = Space(name: "P", isPrivate: true)
        s.themeHue = 10
        #expect(SpaceColors.accent(for: s) == .gray)
    }

    @Test func negativeIndexesWrap() {
        #expect(SpaceColors.paletteIndex(-1) == 5)
    }

    @Test func hslMaths() {
        let red = SpaceColors.hsl(0, 1, 0.5)
        #expect(abs(red.red - 1) < 1e-9 && abs(red.green) < 1e-9 && abs(red.blue) < 1e-9)
        let grey = SpaceColors.hsl(200, 0, 0.4)
        #expect(abs(grey.red - 0.4) < 1e-9 && abs(grey.green - 0.4) < 1e-9 && abs(grey.blue - 0.4) < 1e-9)
    }

    @Test func eightPresets() {
        #expect(SpaceColors.presets.map(\.name) == ["Red", "Orange", "Yellow", "Green", "Blue", "Indigo", "Violet", "Magenta"])
    }
}
