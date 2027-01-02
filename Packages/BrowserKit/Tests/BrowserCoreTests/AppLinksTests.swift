import Foundation
import Testing
@testable import BrowserCore

@Suite struct AppLinksTests {
    @Test func anotherAppsLinkAsksEvenWhenTapped() {
        for scheme in ["zoommtg", "itms-apps", "slack"] {
            #expect(!AppLinks.opensWithoutAsking(scheme: scheme, isTap: true, isTyped: false))
            #expect(!AppLinks.opensWithoutAsking(scheme: scheme, isTap: false, isTyped: false))
        }
    }

    @Test func callsAndMessagesOpenOnlyWhenTapped() {
        for scheme in ["tel", "sms", "facetime", "facetime-audio"] {
            #expect(AppLinks.opensWithoutAsking(scheme: scheme, isTap: true, isTyped: false))
            #expect(!AppLinks.opensWithoutAsking(scheme: scheme, isTap: false, isTyped: false))
        }
    }

    @Test func emailAndTypedLinksOpen() {
        #expect(AppLinks.opensWithoutAsking(scheme: "mailto", isTap: false, isTyped: false))
        #expect(AppLinks.opensWithoutAsking(scheme: "zoommtg", isTap: false, isTyped: true))
    }

    @Test func aSavedAnswerNamesItsKindOfLink() {
        #expect(AppLinks.scheme(ofKey: AppLinks.key("zoommtg")) == "zoommtg")
        #expect(AppLinks.scheme(ofKey: "camera") == nil)
    }

    @Test func onlyWebPagesAreSites() {
        #expect(AppLinks.site(URL(string: "https://zoom.us/j/1")) == "zoom.us")
        #expect(AppLinks.site(URL(string: "zoommtg://zoom.us/join")) == nil)
        #expect(AppLinks.site(nil) == nil)
    }
}

@MainActor @Suite struct BackRulesTests {
    private func tabs() -> (BrowserTab, BrowserTab) {
        let from = BrowserTab(url: URL(string: "https://a.example")), to = BrowserTab(url: URL(string: "https://b.example"))
        to.openerID = from.id
        to.isOpenedByLink = true
        return (from, to)
    }

    @Test func aLinksTabGoesBackToWhereItCameFrom() {
        let (from, to) = tabs()
        #expect(BackRules.opener(of: to, in: [from, to])?.id == from.id)
        #expect(BackRules.opener(of: from, in: [from, to]) == nil)
    }

    @Test func notOnceThatTabHasClosed() {
        let (_, to) = tabs()
        #expect(BackRules.opener(of: to, in: [to]) == nil)
    }

    /// New tabs can open below the current one, which then counts as their opener for closing.
    @Test func notForATabYouOpenedYourselfOrPinned() {
        let (from, to) = tabs()
        to.isOpenedByLink = false
        #expect(BackRules.opener(of: to, in: [from, to]) == nil)
        to.isOpenedByLink = true
        to.isPinned = true
        #expect(BackRules.opener(of: to, in: [from, to]) == nil)
    }
}
