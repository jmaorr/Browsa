import Foundation
import CoreGraphics
import Testing
@testable import BrowserCore

@Suite struct LittleWindowRulesTests {
    private let page = URL(string: "https://example.com/a")!

    @Test func offUntilTurnedOn() {
        #expect(!LittleWindowRules.opensLittleWindow(enabled: false, hasRoutingRule: false, url: page))
        #expect(LittleWindowRules.opensLittleWindow(enabled: true, hasRoutingRule: false, url: page))
    }

    @Test func aRoutingRuleWins() {
        #expect(!LittleWindowRules.opensLittleWindow(enabled: true, hasRoutingRule: true, url: page))
    }

    @Test func onlyWebPages() {
        let file = URL(fileURLWithPath: "/tmp/a.html")
        #expect(!LittleWindowRules.opensLittleWindow(enabled: true, hasRoutingRule: false, url: file))
    }

    @Test func newWindowsStayOnScreenAndStepApart() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 860)
        let first = LittleWindowRules.frame(in: screen, alreadyOpen: 0)
        let second = LittleWindowRules.frame(in: screen, alreadyOpen: 1)
        #expect(first.size == LittleWindowRules.size)
        #expect(second.minX > first.minX && second.minY < first.minY)
        for n in 0..<20 { #expect(screen.contains(LittleWindowRules.frame(in: screen, alreadyOpen: n))) }
    }

    @Test func aSmallScreenGetsASmallerWindow() {
        let screen = CGRect(x: 100, y: 50, width: 700, height: 500)
        let frame = LittleWindowRules.frame(in: screen, alreadyOpen: 3)
        #expect(screen.contains(frame))
        #expect(frame.width == 660 && frame.height == 460)
    }

    @Test func typedAddresses() {
        #expect(LittleWindowRules.destination(for: " example.com/x ") == .url(URL(string: "https://example.com/x")!))
        #expect(LittleWindowRules.destination(for: "https://a.b/c?d=1") == .url(URL(string: "https://a.b/c?d=1")!))
        #expect(LittleWindowRules.destination(for: "localhost:3000") == .url(URL(string: "http://localhost:3000")!))
        #expect(LittleWindowRules.destination(for: "192.168.1.1") == .url(URL(string: "http://192.168.1.1")!))
    }

    @Test func typedSearches() {
        #expect(LittleWindowRules.destination(for: "swift concurrency") == .search("swift concurrency"))
        #expect(LittleWindowRules.destination(for: "weather") == .search("weather"))
        #expect(LittleWindowRules.destination(for: "what is example.com") == .search("what is example.com"))
        #expect(LittleWindowRules.destination(for: "   ") == nil)
    }
}
