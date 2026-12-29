import Foundation
import Testing
@testable import BrowserCore

@Suite struct LiquidGlassTests {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "liquidGlassTests-\(UUID().uuidString)")!
    }

    @Test func defaultMasterCoversEveryElement() {
        var configuration = LiquidGlassConfiguration()
        #expect(!configuration.isOn)
        #expect(configuration.selectedElements == LiquidGlassElement.all)

        configuration.setMaster(true)
        for element in LiquidGlassElement.allCases {
            #expect(configuration.isEnabled(element))
        }

        configuration.setMaster(false)
        for element in LiquidGlassElement.allCases {
            #expect(!configuration.isEnabled(element))
        }
        #expect(configuration.selectedElements == LiquidGlassElement.all)

        configuration.setMaster(true)
        #expect(configuration.selectedElements == LiquidGlassElement.all)
    }

    @Test func masterRestoresTheLastCustomConfiguration() {
        var configuration = LiquidGlassConfiguration(isMasterOn: true)
        configuration.setElement(.addressBar, enabled: false)
        configuration.setElement(.pinnedTabs, enabled: false)
        configuration.setElement(.radar, enabled: false)
        let expected: Set<LiquidGlassElement> = [.activeTab, .spaceSwitcher]
        #expect(configuration.selectedElements == expected)

        configuration.setMaster(false)
        #expect(!configuration.isOn)
        #expect(configuration.selectedElements == expected)
        for element in LiquidGlassElement.allCases {
            #expect(!configuration.isEnabled(element))
        }

        configuration.setMaster(true)
        #expect(configuration.selectedElements == expected)
        #expect(configuration.isEnabled(.activeTab))
        #expect(configuration.isEnabled(.spaceSwitcher))
        #expect(!configuration.isEnabled(.addressBar))
        #expect(!configuration.isEnabled(.pinnedTabs))
        #expect(!configuration.isEnabled(.radar))
    }

    @Test func configuringWhileOffRetainsTheMasterOffState() {
        var configuration = LiquidGlassConfiguration()
        configuration.setElement(.addressBar, enabled: false)
        #expect(!configuration.isOn)

        configuration.setMaster(true)
        #expect(!configuration.isEnabled(.addressBar))
        #expect(configuration.isEnabled(.activeTab))
        #expect(configuration.isEnabled(.spaceSwitcher))
        #expect(configuration.isEnabled(.pinnedTabs))
        #expect(configuration.isEnabled(.radar))
    }

    @Test func emptySelectionRestoresTheLastNonemptyConfiguration() {
        var configuration = LiquidGlassConfiguration(isMasterOn: true)
        configuration.setElement(.addressBar, enabled: false)
        configuration.setElement(.spaceSwitcher, enabled: false)
        configuration.setElement(.pinnedTabs, enabled: false)
        configuration.setElement(.radar, enabled: false)
        #expect(configuration.selectedElements == [.activeTab])

        configuration.setElement(.activeTab, enabled: false)
        #expect(configuration.selectedElements.isEmpty)
        #expect(!configuration.isOn)
        #expect(configuration.lastNonEmptyElements == [.activeTab])

        configuration.setMaster(true)
        #expect(configuration.selectedElements == [.activeTab])
        #expect(configuration.isEnabled(.activeTab))
    }

    @Test func configurationRoundTripsThroughDefaultsAndLegacyKey() {
        let defaults = defaults()
        var configuration = LiquidGlassConfiguration(isMasterOn: true)
        configuration.setElement(.addressBar, enabled: false)
        configuration.store(in: defaults)

        #expect(LiquidGlassConfiguration.stored(defaults) == configuration)
        #expect(defaults.object(forKey: LiquidGlassConfiguration.legacyPreferencesKey) as? Bool == true)

        configuration.setMaster(false)
        configuration.store(in: defaults)
        let restored = LiquidGlassConfiguration.stored(defaults)
        #expect(restored == configuration)
        #expect(restored.selectedElements == configuration.selectedElements)
        #expect(defaults.object(forKey: LiquidGlassConfiguration.legacyPreferencesKey) as? Bool == false)
    }

    @Test func glassIsOnUntilItIsTurnedOff() {
        let defaults = defaults()
        var configuration = LiquidGlassConfiguration.stored(defaults)
        for element in LiquidGlassElement.allCases {
            #expect(configuration.isEnabled(element))
        }

        configuration.setMaster(false)
        configuration.store(in: defaults)
        #expect(!LiquidGlassConfiguration.stored(defaults).isOn)
    }

    @Test func legacyBoolMigratesToTheDefaultAllElementConfiguration() {
        let defaults = defaults()
        defaults.set(true, forKey: LiquidGlassConfiguration.legacyPreferencesKey)
        let configuration = LiquidGlassConfiguration.stored(defaults)
        #expect(configuration.isOn)
        #expect(configuration.selectedElements == LiquidGlassElement.all)
        for element in LiquidGlassElement.allCases {
            #expect(configuration.isEnabled(element))
        }
    }

    @Test func radarMigrationAddsItOnceAndPreservesOptOut() {
        let defaults = defaults()
        let oldElements = ["activeTab", "addressBar", "spaceSwitcher", "pinnedTabs"]
        defaults.set(true, forKey: LiquidGlassConfiguration.legacyPreferencesKey)
        defaults.set(oldElements, forKey: LiquidGlassConfiguration.elementsPreferencesKey)
        defaults.set(oldElements, forKey: LiquidGlassConfiguration.lastElementsPreferencesKey)

        var configuration = LiquidGlassConfiguration.stored(defaults)
        #expect(configuration.selectedElements == LiquidGlassElement.all)
        #expect(configuration.isEnabled(.radar))

        configuration.setElement(.radar, enabled: false)
        configuration.store(in: defaults)
        let restored = LiquidGlassConfiguration.stored(defaults)
        #expect(!restored.isEnabled(.radar))
        #expect(restored.selectedElements == [.activeTab, .addressBar, .spaceSwitcher, .pinnedTabs])
        #expect(defaults.object(forKey: LiquidGlassConfiguration.versionPreferencesKey) as? Int == LiquidGlassConfiguration.currentStorageVersion)
    }

    @Test func radarMigrationKeepsAnEmptySelectionForLastNonemptyRecovery() {
        let defaults = defaults()
        defaults.set(false, forKey: LiquidGlassConfiguration.legacyPreferencesKey)
        defaults.set([String](), forKey: LiquidGlassConfiguration.elementsPreferencesKey)
        defaults.set(["activeTab"], forKey: LiquidGlassConfiguration.lastElementsPreferencesKey)

        var configuration = LiquidGlassConfiguration.stored(defaults)
        #expect(configuration.selectedElements.isEmpty)
        #expect(configuration.lastNonEmptyElements == [.activeTab, .radar])

        configuration.setMaster(true)
        #expect(configuration.selectedElements == [.activeTab, .radar])
    }

    @Test func unknownStoredElementsAreIgnored() {
        let defaults = defaults()
        defaults.set(true, forKey: LiquidGlassConfiguration.legacyPreferencesKey)
        defaults.set(LiquidGlassConfiguration.currentStorageVersion, forKey: LiquidGlassConfiguration.versionPreferencesKey)
        defaults.set(["activeTab", "elementFromAFutureBuild"], forKey: LiquidGlassConfiguration.elementsPreferencesKey)
        let configuration = LiquidGlassConfiguration.stored(defaults)
        #expect(configuration.selectedElements == [.activeTab])
        #expect(configuration.isEnabled(.activeTab))
        #expect(!configuration.isEnabled(.addressBar))
    }
}
