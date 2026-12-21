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
        for placement in AddressBarPlacement.allCases { #expect(!placement.title.isEmpty) }
    }

    @Test func freshInstallUsesIndependentDefaultsAndAutomaticFeatures() {
        let d = defaults()
        let stored = LayoutPreferences.stored(d)
        #expect(stored == LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .sidebar))
        #expect(d.object(forKey: LayoutPreferences.tabHoverPreviewsOverrideKey) == nil)
        #expect(d.object(forKey: LayoutPreferences.addressBarAutoHideOverrideKey) == nil)
        #expect(!LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .sidebar, tabDensity: .comfortable))
        #expect(LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .sidebar, tabDensity: .compact))
        #expect(LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .top, tabDensity: .comfortable))
        #expect(LayoutPreferences.addressBarAutoHide(in: d, placement: .floating))
        #expect(!LayoutPreferences.addressBarAutoHide(in: d, placement: .top))
    }

    @Test func migratesEveryLegacyPresetWithoutActivatingInertFloating() {
        let single = defaults()
        single.set("single", forKey: "toolbarLayout")
        single.set(true, forKey: "floatingAddressBar")
        #expect(LayoutPreferences.stored(single) == LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .floating))

        let multiple = defaults()
        multiple.set("multiple", forKey: "toolbarLayout")
        multiple.set(true, forKey: "floatingAddressBar")
        #expect(LayoutPreferences.stored(multiple) == LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .top))

        let collapsed = defaults()
        collapsed.set("collapsed", forKey: "toolbarLayout")
        #expect(LayoutPreferences.stored(collapsed) == LayoutPreferences(tabLayout: .sidebar, tabDensity: .compact, addressBarPlacement: .top))

        let top = defaults()
        top.set("tabBarOnly", forKey: "toolbarLayout")
        top.set(true, forKey: "floatingAddressBar")
        #expect(LayoutPreferences.stored(top) == LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .tabBar))
    }

    @Test func migratesOlderIndependentFlags() {
        let d = defaults()
        TabLayout.store(.top, in: d)
        d.set(false, forKey: "topBarSidebarDocked")
        #expect(LayoutPreferences.stored(d) == LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .tabBar))

        let docked = defaults()
        TabLayout.store(.top, in: docked)
        docked.set(true, forKey: "topBarSidebarDocked")
        #expect(LayoutPreferences.stored(docked) == LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .top))
    }

    @Test func validatesOnlyCombinationsTheWindowCanHost() {
        #expect(LayoutPreferences(tabLayout: .top, tabDensity: .compact, addressBarPlacement: .sidebar).validated()
            == LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .tabBar))
        #expect(LayoutPreferences(tabLayout: .sidebar, tabDensity: .compact, addressBarPlacement: .floating).validated()
            == LayoutPreferences(tabLayout: .sidebar, tabDensity: .compact, addressBarPlacement: .top))
        #expect(LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .tabBar).validated()
            == LayoutPreferences(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .sidebar))
        #expect(LayoutPreferences(tabLayout: .top, tabDensity: .compact, addressBarPlacement: .floating).validated()
            == LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .floating))
    }

    @Test func existingFeatureChoicesSurviveMigration() {
        let d = defaults()
        d.set("single", forKey: "toolbarLayout")
        d.set(true, forKey: "floatingAddressBar")
        d.set(false, forKey: "tabHoverPreviews")
        d.set(false, forKey: "addressBarAutoHide")
        let stored = LayoutPreferences.stored(d)
        #expect(stored.addressBarPlacement == .floating)
        #expect(!LayoutPreferences.tabHoverPreviews(in: d, tabLayout: stored.tabLayout, tabDensity: stored.tabDensity))
        #expect(!LayoutPreferences.addressBarAutoHide(in: d, placement: stored.addressBarPlacement))
    }

    @Test func savedLayoutAloneDoesNotOptOutOfAutomaticFeatures() {
        let d = defaults()
        d.set("single", forKey: "toolbarLayout")
        d.set(true, forKey: "floatingAddressBar")
        let stored = LayoutPreferences.stored(d)
        #expect(stored.addressBarPlacement == .floating)
        #expect(LayoutPreferences.tabHoverPreviewsOverride(in: d) == nil)
        #expect(LayoutPreferences.addressBarAutoHideOverride(in: d) == nil)
        #expect(LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .sidebar, tabDensity: .compact))
        #expect(LayoutPreferences.addressBarAutoHide(in: d, placement: stored.addressBarPlacement))
    }

    @Test func featureMigrationsAreIndependent() {
        let d = defaults()
        d.set("single", forKey: "toolbarLayout")
        d.set(true, forKey: "floatingAddressBar")
        d.set(false, forKey: "tabHoverPreviews") // No legacy auto-hide key: that choice stays automatic.
        let stored = LayoutPreferences.stored(d)
        #expect(LayoutPreferences.tabHoverPreviewsOverride(in: d) == false)
        #expect(LayoutPreferences.addressBarAutoHideOverride(in: d) == nil)
        #expect(LayoutPreferences.addressBarAutoHide(in: d, placement: stored.addressBarPlacement))
    }

    @Test func explicitFeatureOverridesWinOverAutomaticDefaults() {
        let d = defaults()
        LayoutPreferences.setTabHoverPreviews(false, in: d)
        LayoutPreferences.setAddressBarAutoHide(false, in: d)
        #expect(!LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .top, tabDensity: .compact))
        #expect(!LayoutPreferences.addressBarAutoHide(in: d, placement: .floating))
        LayoutPreferences.setTabHoverPreviews(true, in: d)
        LayoutPreferences.setAddressBarAutoHide(true, in: d)
        #expect(LayoutPreferences.tabHoverPreviews(in: d, tabLayout: .sidebar, tabDensity: .comfortable))
        #expect(LayoutPreferences.addressBarAutoHide(in: d, placement: .sidebar))
    }

    @Test func currentVersionReadsIndependentValuesInsteadOfRemigrating() {
        let d = defaults()
        LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .floating).store(in: d)
        d.set("collapsed", forKey: "toolbarLayout") // Stale value from an older build.
        #expect(LayoutPreferences.stored(d) == LayoutPreferences(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .floating))
    }
}
