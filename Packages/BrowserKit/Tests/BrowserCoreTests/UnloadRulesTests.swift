import Foundation
import Testing
@testable import BrowserCore

@Suite struct UnloadRulesTests {
    private func defaults() -> UserDefaults {
        let suite = "unloadRulesTests-\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    @Test func defaultsToAnHour() {
        #expect(UnloadRules.stored(defaults()) == 60)
    }

    @Test func roundTripsThroughDefaults() {
        let d = defaults()
        UnloadRules.store(15, in: d)
        #expect(UnloadRules.stored(d) == 15)
        // Never round-trips too, and isn't read back as the default.
        UnloadRules.store(UnloadRules.never, in: d)
        #expect(UnloadRules.stored(d) == UnloadRules.never)
    }

    @Test func keepsValuesTheListDoesntOffer() {
        // A later build's choice still counts, and stays until a listed one is picked.
        let d = defaults()
        UnloadRules.store(45, in: d)
        #expect(UnloadRules.stored(d) == 45)
    }

    @Test func negativeStoredValueIsReadAsNever() {
        let d = defaults()
        d.set(-5, forKey: UnloadRules.preferencesKey)
        #expect(UnloadRules.stored(d) == UnloadRules.never)
    }

    @Test func neverUnloadsNothing() {
        #expect(!UnloadRules.isIdle(lastActive: .distantPast, now: .now, afterMinutes: UnloadRules.never))
    }

    @Test func idleOnlyOncePastThePeriod() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let hourAgo = now.addingTimeInterval(-3600)
        // Exactly the period: not yet.
        #expect(!UnloadRules.isIdle(lastActive: hourAgo, now: now, afterMinutes: 60))
        // A moment more: idle.
        #expect(UnloadRules.isIdle(lastActive: hourAgo.addingTimeInterval(-1), now: now, afterMinutes: 60))
        // Looked at since: not idle.
        #expect(!UnloadRules.isIdle(lastActive: hourAgo.addingTimeInterval(60), now: now, afterMinutes: 60))
        // A shorter period catches it too.
        #expect(UnloadRules.isIdle(lastActive: hourAgo, now: now, afterMinutes: 30))
    }

    @Test func periodsAreShortestFirstWithNeverLast() {
        // Never (0) sits last, after the timed choices, which ascend.
        let timed = UnloadRules.periods.dropLast().map(\.minutes)
        #expect(timed == timed.sorted())
        #expect(timed.allSatisfy { $0 > UnloadRules.never })
        #expect(UnloadRules.periods.last?.minutes == UnloadRules.never)
    }

    @Test func everyPeriodHasATitleAndTheListCoversTheDefault() {
        for period in UnloadRules.periods {
            #expect(!period.title.isEmpty)
            #expect(period.minutes >= 0)
        }
        #expect(UnloadRules.periods.contains { $0.minutes == UnloadRules.defaultMinutes })
        #expect(UnloadRules.periods.contains { $0.minutes == UnloadRules.never })
    }

    @Test func onlyAValueTheListDoesntHaveGetsItsOwnName() {
        for period in UnloadRules.periods { #expect(UnloadRules.unlistedTitle(period.minutes) == nil) }
        #expect(UnloadRules.unlistedTitle(45) == "45 minutes")
        #expect(UnloadRules.unlistedTitle(180) == "3 hours")
    }
}
