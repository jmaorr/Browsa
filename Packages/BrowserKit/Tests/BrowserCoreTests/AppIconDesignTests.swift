import Foundation
import Testing
@testable import BrowserCore

struct AppIconDesignTests {
    @Test func shapesAreComplete() {
        #expect(OrbShape.all.count == 18)
        #expect(Set(OrbShape.all.map(\.id)).count == 18)
        for shape in OrbShape.all {
            #expect(shape.seed.count == 4)
            #expect(shape.form.count == 8)
        }
    }

    /// The empty Space's orb is Breaker, whose numbers are also in EmptyOrb.metal.
    @Test func breakerIsTheEmptySpacesOrb() {
        #expect(OrbShape.named("breaker")?.form == [1.6, 0.38, 0.4, 0.46, 0.06, 0.72, 1, 1])
    }

    @Test(arguments: [AppIconDesign.Color.flame, .gold, .rgb(0xFF57A2), .rgb(0x00000A)])
    func survivesSaving(color: AppIconDesign.Color) throws {
        let design = AppIconDesign(shape: "sail", color: color, highlights: -0.4, moment: 3.5)
        #expect(try JSONDecoder().decode(AppIconDesign.self, from: JSONEncoder().encode(design)) == design)
    }

    @Test func savedColoursAreReadable() throws {
        let json = String(decoding: try JSONEncoder().encode(AppIconDesign(shape: "sail", color: .rgb(0x0A84FF))), as: UTF8.self)
        #expect(json.contains("#0a84ff"))
    }

    @Test(arguments: ["red", "#12", "#gggggg", "#-12345"])
    func refusesABadColour(text: String) {
        let json = #"{"shape":"sail","color":"\#(text)","highlights":0,"moment":0}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppIconDesign.self, from: Data(json.utf8)) }
    }

    @Test func pickedColourIsTheBody() {
        #expect(AppIconDesign(shape: "sail", color: .rgb(0xFF57A2)).body.hex == 0xFF57A2)
    }

    @Test func momentStaysInRange() {
        let most = AppIconDesign(shape: "cove", color: .gold, moment: AppIconDesign.mostMoment).turn
        #expect(AppIconDesign(shape: "cove", color: .gold, moment: 500).turn == most)
    }

    /// The dark plate falls from top to bottom, keeps macOS's lightness, and leans to the orb's colour without ever
    /// becoming a colour itself.
    @Test(arguments: [0xFF57A2, 0x0A84FF, 0x34C759, 0xDC9A10])
    func darkPlateIsTintedCharcoal(hex: Int) {
        let plate = AppIconDesign(shape: "sail", color: .rgb(hex)).plate(dark: true, deeper: false)
        func spread(_ c: SpaceRGB) -> Double { max(c.red, c.green, c.blue) - min(c.red, c.green, c.blue) }
        func light(_ c: SpaceRGB) -> Double { 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue }
        #expect(light(plate[0]) > light(plate[1]) + 0.08)
        #expect(abs(light(plate[0]) - 0.2) < 0.02)
        for c in plate {
            #expect(spread(c) > 0.01)
            #expect(spread(c) < 0.11)
        }
    }

    @Test func greyOrbHasAGreyPlate() {
        let top = AppIconDesign(shape: "sail", color: .rgb(0x808080)).plate(dark: true, deeper: false)[0]
        #expect(abs(top.red - top.blue) < 0.003)
    }

    /// Hammock and Eclipse came from number 66, and Breaker from 39, so a found orb is the lab's.
    @Test func foundOrbsAreTheLabs() {
        for (a, b) in zip(OrbShape.found(39).seed, OrbShape.named("breaker")!.seed) { #expect(abs(a - b) < 0.00001) }
        #expect(OrbShape.named("n66")?.id == "n66")
        #expect(OrbShape.named("n99999999") == nil)
        #expect(OrbShape.named("nope") == nil)
    }

    @Test func changesStayInRangeAndSurviveSaving() throws {
        var design = AppIconDesign(shape: "sail", color: .gold)
        #expect(!design.isCustomised)
        design.folds = 90
        design.light = 0.5
        #expect(design.isCustomised)
        #expect(design.form[0] == 4)
        #expect(design.form[5] == 0.5)
        #expect(design.form[1] == design.orb?.form[1])
        #expect(try JSONDecoder().decode(AppIconDesign.self, from: JSONEncoder().encode(design)) == design)
    }

    @Test func colourIsNotPartOfThePattern() {
        let pink = AppIconDesign(shape: "sail", color: .rgb(0xFF57A2), highlights: 0.4, moment: 2)
        let gold = AppIconDesign(shape: "sail", color: .gold, moment: 2)
        #expect(pink.pattern == gold.pattern)
        #expect(gold.colored(like: pink) == pink)
        #expect(!AppIconDesign(shape: "sail", color: .gold).isCustomised)
    }

    @Test func playingStartsWhereItIsAndStaysInRange() {
        for shape in OrbShape.all.map(\.id) + ["n12"] {
            let design = AppIconDesign(shape: shape, color: .gold, moment: 7)
            #expect(abs(design.moment(afterPlaying: 0) - 7) < 0.0001)
            #expect(design.moment(afterPlaying: 0.5) > 7)
            for t in stride(from: 0.0, through: 200, by: 0.25) {
                #expect(abs(design.moment(afterPlaying: t)) <= AppIconDesign.mostMoment)
            }
        }
        // A shape that loops is back where it started after one time round.
        #expect(abs(AppIconDesign(shape: "breaker", color: .gold, moment: 7).moment(afterPlaying: OrbShape.period / AppIconDesign.playingSpeed) - 7) < 0.0001)
    }
}
