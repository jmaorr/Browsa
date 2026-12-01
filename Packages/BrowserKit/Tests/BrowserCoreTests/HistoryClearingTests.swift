import Testing
@testable import BrowserCore

@Suite struct HistoryClearingTests {
    @Test func withoutSyncBothClearTheArchiveAsBefore() {
        #expect(HistoryClearing.plan(fromSettings: true, syncRunning: false)
                == .init(clearArchive: true, tellOtherDevices: false, markBulkDelete: false))
        #expect(HistoryClearing.plan(fromSettings: false, syncRunning: false)
                == .init(clearArchive: true, tellOtherDevices: false, markBulkDelete: false))
    }

    @Test func withSyncOnlySettingsReachesOtherDevicesAndQuitLeavesTheSharedArchive() {
        #expect(HistoryClearing.plan(fromSettings: true, syncRunning: true)
                == .init(clearArchive: true, tellOtherDevices: true, markBulkDelete: true))
        #expect(HistoryClearing.plan(fromSettings: false, syncRunning: true)
                == .init(clearArchive: false, tellOtherDevices: false, markBulkDelete: false))
    }
}
