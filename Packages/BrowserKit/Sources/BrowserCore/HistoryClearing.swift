import Foundation

/// What clearing history does, by where it came from. The Mac clears history (and its archive) both from Settings
/// and, if asked, each time it quits.
///
/// With Browsa Sync running, the archive is shared by every device. The Settings button is the user clearing
/// their history everywhere: the archive empties and the other devices clear too. Clearing on quit is this Mac's
/// own habit: its local history goes as before, but the shared archive is left alone, so quitting one Mac never
/// empties the archive (or the history) on the others. Without Sync, both do what they always did.
public enum HistoryClearing {
    public struct Plan: Equatable, Sendable {
        /// Empty the archive.
        public var clearArchive: Bool
        /// Send the "history cleared" marker to the other devices.
        public var tellOtherDevices: Bool
        /// Mark the next save as a mass delete the user meant (the archive emptying).
        public var markBulkDelete: Bool
    }

    public static func plan(fromSettings: Bool, syncRunning: Bool) -> Plan {
        if fromSettings {
            return Plan(clearArchive: true, tellOtherDevices: syncRunning, markBulkDelete: syncRunning)
        }
        return Plan(clearArchive: !syncRunning, tellOtherDevices: false, markBulkDelete: false)
    }
}
