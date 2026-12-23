import Foundation
import Testing
@testable import BrowserCore

/// Who is asked how Browsa should use the iPhone Duo's screen, and when.
@MainActor @Suite struct LayoutWelcomeRevealTests {
    let defaults: UserDefaults

    init() {
        let name = "LayoutWelcomeRevealTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    func launch(savedTabs: Bool, isDuo: Bool = true) -> LayoutWelcomeReveal {
        let reveal = LayoutWelcomeReveal(defaults: defaults)
        reveal.launched(hasSavedTabs: savedTabs, isDuo: isDuo)
        return reveal
    }

    @Test func someoneNewIsAskedBeforeAnythingElse() {
        let reveal = launch(savedTabs: false)
        #expect(reveal.comesFirst)
        #expect(reveal.due == nil)
        reveal.answered()
        #expect(!reveal.comesFirst)
        #expect(!launch(savedTabs: true).comesFirst)
        #expect(launch(savedTabs: true).due == nil)
    }

    @Test func someoneNewWhoLeavesIsStillNew() {
        _ = launch(savedTabs: false)
        // The browser saved its tabs on the way out.
        #expect(launch(savedTabs: true).comesFirst)
    }

    @Test func someoneWhoUsesBrowsaIsAskedOnceOverTheBrowser() {
        let reveal = launch(savedTabs: true)
        #expect(!reveal.comesFirst)
        #expect(reveal.due == .newFeature)
        reveal.answered()
        #expect(reveal.due == nil)
        #expect(launch(savedTabs: true).due == nil)
    }

    @Test func aLinkIsNotInterrupted() {
        let reveal = launch(savedTabs: true)
        reveal.openedLink()
        #expect(reveal.due == nil)
        reveal.wentToBackground()
        #expect(reveal.due == nil)
        reveal.cameToFront()
        #expect(reveal.due == .newFeature)
        #expect(reveal.visit == 1)
    }

    @Test func onlyADuoAsks() {
        let phone = launch(savedTabs: false, isDuo: false)
        #expect(!phone.comesFirst)
        #expect(phone.due == nil)
        #expect(!phone.isDuo)
        // Used there, then restored to a Duo: no longer new.
        phone.wentToBackground()
        #expect(!launch(savedTabs: true).comesFirst)
        #expect(launch(savedTabs: true).due == .newFeature)
    }

    @Test func aDuoWeDoNotKnowIsFoundByItsSideBar() {
        let reveal = launch(savedTabs: true, isDuo: false)
        reveal.sawVerticalBar()
        #expect(reveal.isDuo)
        #expect(reveal.due == .newFeature)
    }

    /// The UI tests make their own browser and never report a launch.
    @Test func nobodyIsAskedWithoutALaunch() {
        let reveal = LayoutWelcomeReveal(defaults: defaults)
        reveal.sawVerticalBar()
        #expect(reveal.due == nil)
    }
}
