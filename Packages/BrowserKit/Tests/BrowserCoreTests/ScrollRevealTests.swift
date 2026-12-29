import Testing
@testable import BrowserCore

@Suite struct ScrollRevealTests {
    @Test func scrollingUpALittleWayShows() {
        var reveal = ScrollReveal()
        #expect(reveal.scrolled(by: -60) == nil)
        #expect(reveal.scrolled(by: -40) == .show)
    }

    @Test func scrollingDownHidesSooner() {
        var reveal = ScrollReveal()
        #expect(reveal.scrolled(by: 20) == nil)
        #expect(reveal.scrolled(by: 10) == .hide)
    }

    @Test func smallCorrectionsWhileReadingDoNothing() {
        var reveal = ScrollReveal()
        for _ in 0..<20 {
            #expect(reveal.scrolled(by: -25) == nil)
            #expect(reveal.scrolled(by: 25) == nil)
        }
    }

    @Test func goingDownFirstDoesNotDelayComingBack() {
        var reveal = ScrollReveal()
        #expect(reveal.scrolled(by: 5000) == .hide)
        #expect(reveal.scrolled(by: -100) == .show)
    }

    @Test func nonsenseIsIgnored() {
        var reveal = ScrollReveal()
        #expect(reveal.scrolled(by: .nan) == nil)
        #expect(reveal.scrolled(by: -.infinity) == nil)
        #expect(reveal.scrolled(by: -100) == .show)
    }
}
