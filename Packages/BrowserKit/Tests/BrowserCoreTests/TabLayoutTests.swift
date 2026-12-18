import Foundation
import Testing
@testable import BrowserCore

@Suite struct TabLayoutTests {
    private func defaults() -> UserDefaults {
        let suite = "tabLayoutTests-\(UUID().uuidString)"
        return UserDefaults(suiteName: suite)!
    }

    @Test func defaultsToSidebarAndComfortable() {
        let d = defaults()
        #expect(TabLayout.stored(d) == .sidebar)
        #expect(TabDensity.stored(d) == .comfortable)
    }

    @Test func roundTripsThroughDefaults() {
        let d = defaults()
        TabLayout.store(.top, in: d)
        TabDensity.store(.compact, in: d)
        #expect(TabLayout.stored(d) == .top)
        #expect(TabDensity.stored(d) == .compact)
    }

    @Test func unknownStoredValueFallsBackAndIsLeftAlone() {
        let d = defaults()
        d.set("bottom", forKey: TabLayout.preferencesKey)
        d.set("cozy", forKey: TabDensity.preferencesKey)
        #expect(TabLayout.stored(d) == .sidebar)
        #expect(TabDensity.stored(d) == .comfortable)
        // The unrecognised value stays put until a listed one is picked.
        #expect(d.string(forKey: TabLayout.preferencesKey) == "bottom")
        #expect(d.string(forKey: TabDensity.preferencesKey) == "cozy")
    }

    @Test func compactTileFillsMostOfTheRailWithEvenMargins() {
        // The rail's tab is a square tile that takes most of the rail's width, with the same
        // margin either side; the drag gap matches the tile.
        let tile = TabDensity.compact.rowHeight
        #expect(tile < TabDensity.compactRailWidth)
        #expect((TabDensity.compactRailWidth - tile) / 2 >= 4)
        #expect(tile >= 40)
        #expect(TabDensity.compact.slotHeight == tile)
    }

    @Test func compactRailIsNarrow() {
        // A rail, not a shrunk sidebar: wide enough for a favicon and its hover close button.
        #expect(TabDensity.compactRailWidth >= 44)
        #expect(TabDensity.compactRailWidth <= 64)
    }

    @Test func everyCaseHasATitle() {
        for layout in TabLayout.allCases {
            #expect(!layout.title.isEmpty)
            #expect(!layout.symbol.isEmpty)
        }
        for density in TabDensity.allCases { #expect(!density.title.isEmpty) }
    }
}
