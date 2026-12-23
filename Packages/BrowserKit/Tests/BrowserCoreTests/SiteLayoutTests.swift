import Testing
@testable import BrowserCore

@Suite struct SiteLayoutTests {
    @Test func onlyTheChosenSiteChanges() {
        var sites: [String: Bool] = [:]
        SiteLayout.remember(false, for: "example.com", usually: true, in: &sites)
        #expect(SiteLayout.fullWidth(for: "example.com", in: sites) == false)
        #expect(SiteLayout.fullWidth(for: "other.com", in: sites) == nil)
    }

    @Test func worksTheOtherWayRound() {
        var sites: [String: Bool] = [:]
        SiteLayout.remember(true, for: "example.com", usually: false, in: &sites)
        #expect(SiteLayout.fullWidth(for: "example.com", in: sites) == true)
    }

    @Test func theUsualLayoutIsForgotten() {
        var sites = ["example.com": false]
        SiteLayout.remember(true, for: "example.com", usually: true, in: &sites)
        #expect(sites.isEmpty)
    }

    /// Changing the usual layout to match leaves the site's choice, which can still be changed.
    @Test func aChoiceOutlivesAChangeOfTheUsualLayout() {
        var sites = ["example.com": false]
        SiteLayout.remember(true, for: "example.com", usually: false, in: &sites)
        #expect(sites == ["example.com": true])
    }

    @Test func aPageWithNoSiteGoesWithTheUsualLayout() {
        #expect(SiteLayout.fullWidth(for: nil, in: ["": true]) == nil)
        #expect(SiteLayout.fullWidth(for: "", in: ["": true]) == nil)
    }
}
