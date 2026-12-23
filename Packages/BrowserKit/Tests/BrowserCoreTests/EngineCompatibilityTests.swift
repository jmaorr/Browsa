import Testing
import Foundation
@testable import BrowserCore

@Suite struct EngineCompatibilityTests {
    func u(_ s: String) -> URL { URL(string: s)! }

    @Test func aSiteCoversItsSubdomainsAndTheLongestNameWins() {
        var r = EngineRules()
        r.set(.chromium, for: "www.shop.nl")
        r.set(.webkit, for: "help.shop.nl")
        #expect(r.engine(for: u("https://shop.nl/a")) == .chromium)
        #expect(r.engine(for: u("https://app.shop.nl")) == .chromium)
        #expect(r.engine(for: u("https://help.shop.nl")) == .webkit)
        #expect(r.engine(for: u("https://notshop.nl")) == .webkit)
        r.standard = .chromium
        #expect(r.engine(for: u("https://other.com")) == .chromium)
        #expect(r.engine(for: u("browsa://library")) == .webkit)
        #expect(r.engine(for: nil) == .webkit)
    }

    @Test func onlyAClickToAnotherSiteLeavesChromium() {
        var r = EngineRules()
        r.set(.chromium, for: "app.com")
        let page = u("https://app.com/x")
        #expect(r.leavesChromium(from: page, to: u("https://news.com"), clicked: true))
        #expect(!r.leavesChromium(from: page, to: u("https://news.com"), clicked: false))
        #expect(!r.leavesChromium(from: page, to: u("https://accounts.google.com/o/oauth2"), clicked: true))
        #expect(!r.leavesChromium(from: page, to: u("https://github.com/login/oauth"), clicked: true))
        #expect(r.leavesChromium(from: page, to: u("https://github.com/apple"), clicked: true))
        #expect(!r.leavesChromium(from: page, to: u("https://app.com/y"), clicked: true))
        r.standard = .chromium
        #expect(!r.leavesChromium(from: page, to: u("https://news.com"), clicked: true))
    }

    @Test func noticesAreRecognised() {
        for t in ["Your browser is not supported. Please use Chrome.", "Unsupported browser", "Sorry, we don’t support Safari yet",
                  "This app only works in Google Chrome", "Please switch to a supported browser", "Safari isn't currently supported"] {
            #expect(PageTrouble.judge(text: t, things: 3) == .asksForAnotherBrowser, "\(t)")
        }
    }

    @Test func ordinaryPagesAreLeftAlone() {
        #expect(PageTrouble.judge(text: "Welcome to our shop. We support local farms.", things: 9) == nil)
        #expect(PageTrouble.judge(text: "Chrome bumpers and browser games", things: 1) == nil)
        #expect(PageTrouble.judge(text: String(repeating: "A long article. ", count: 100) + "Your browser is not supported.", things: 4) == nil)
        #expect(PageTrouble.judge(text: "", things: 2) == nil)
        #expect(PageTrouble.judge(text: " \n", things: 0) == .blank)
    }
}
