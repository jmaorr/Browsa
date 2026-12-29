import Foundation
import Testing
@testable import BrowserCore

@Suite("The orb's colours")
struct OrbColorsTests {
    private let pink = SpaceRGB(red: 1, green: 87.0 / 255, blue: 162.0 / 255)
    private func brightness(_ c: SpaceRGB) -> Double { 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue }

    @Test("The colour asked for is on the body, untouched, with one colour for each place")
    func keepsBase() {
        let ramp = OrbColors.ramp(from: pink)
        #expect(ramp.count == OrbColors.places.count)
        #expect(ramp[4] == pink)
    }

    @Test("Every colour climbs from dark to light, up to the crest")
    func climbs() {
        for hue in stride(from: 0.0, to: 360, by: 15) {
            let ramp = OrbColors.ramp(from: SpaceColors.hsl(hue, 0.8, 0.55)).prefix(8).map(brightness)
            // This is a rough brightness, not the even one the ramp climbs by, so it may stand still for a step.
            #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 < $1 + 0.005 }, "hue \(hue)")
        }
    }

    @Test("Everything is a colour a screen can show, black and white included")
    func staysInRange() {
        for base in [SpaceRGB(red: 0, green: 0, blue: 0), SpaceRGB(red: 1, green: 1, blue: 1), pink] {
            for c in OrbColors.ramp(from: base, turn: 1) + OrbColors.ramp(from: base, blend: [pink, base]) {
                #expect([c.red, c.green, c.blue].allSatisfy { $0.isFinite && (0...1).contains($0) })
            }
        }
    }

    @Test("Grey stays grey")
    func grey() {
        for c in OrbColors.ramp(from: SpaceRGB(red: 0.56, green: 0.56, blue: 0.58)) {
            #expect(max(c.red, c.green, c.blue) - min(c.red, c.green, c.blue) < 0.03)
        }
    }

    @Test("A blend's highlights take its last colour")
    func blend() {
        let crest = OrbColors.ramp(from: pink, blend: [SpaceColors.hsl(208, 0.8, 0.55)])[8]
        #expect(crest.blue > crest.red)
    }

    @Test("The same pink as the design")
    func matchesDesign() {
        let ramp = OrbColors.ramp(from: pink)
        #expect(abs(ramp[2].red - 0.506) < 0.01 && abs(ramp[2].blue - 0.291) < 0.01)
        #expect(abs(ramp[9].green - 0.824) < 0.01 && abs(ramp[9].blue - 0.702) < 0.01)
    }
}
