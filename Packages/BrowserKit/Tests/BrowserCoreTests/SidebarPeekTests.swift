import Foundation
import Testing
@testable import BrowserCore

@Suite struct SidebarPeekTests {
    /// Runs checks every `checkEvery` with the same holds and says how many it took to hide.
    private func checksUntilHidden(_ holds: SidebarPeek.Holds, limit: Int = 100) -> Int? {
        var away: TimeInterval = 0
        for n in 1...limit {
            away = SidebarPeek.away(after: holds, previous: away, step: SidebarPeek.checkEvery)
            if SidebarPeek.shouldHide(away: away) { return n }
        }
        return nil
    }

    /// The bug this rule replaced: the pointer was never over the sidebar, and it still has to hide.
    @Test func hidesWhenThePointerWasNeverInside() {
        let checks = checksUntilHidden(.init(pointerInside: false))
        #expect(checks == Int((SidebarPeek.hideDelay / SidebarPeek.checkEvery).rounded(.up)))
    }

    @Test func staysWhileThePointerIsInside() {
        #expect(checksUntilHidden(.init(pointerInside: true)) == nil)
    }

    @Test func staysWhileSomethingElseHoldsIt() {
        #expect(checksUntilHidden(.init(pointerInside: false, popoverOpen: true)) == nil)
        #expect(checksUntilHidden(.init(pointerInside: false, tracking: true)) == nil)
        #expect(checksUntilHidden(.init(pointerInside: false, heldOpen: true)) == nil)
    }

    @Test func aBriefExitDoesNotHide() {
        var away: TimeInterval = 0
        let out = SidebarPeek.Holds(pointerInside: false), back = SidebarPeek.Holds(pointerInside: true)
        for _ in 0..<3 { away = SidebarPeek.away(after: out, previous: away, step: SidebarPeek.checkEvery) }
        #expect(!SidebarPeek.shouldHide(away: away))
        away = SidebarPeek.away(after: back, previous: away, step: SidebarPeek.checkEvery)
        #expect(away == 0)
        // Leaving again counts from the start.
        for _ in 0..<3 { away = SidebarPeek.away(after: out, previous: away, step: SidebarPeek.checkEvery) }
        #expect(!SidebarPeek.shouldHide(away: away))
    }
}
