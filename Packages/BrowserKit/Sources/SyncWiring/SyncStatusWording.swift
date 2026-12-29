import Foundation
import Account
import Sync

/// The status line in Settings › Sync, in plain words, for each state of the client.
public enum SyncStatusWording {
    public static func text(for status: SyncClient.Status) -> String {
        switch status {
        case .idle, .connecting:
            return String(localized: "Connecting…")
        case .catchingUp:
            return String(localized: "Syncing…")
        case .upToDate(let pending):
            return pending == 0 ? String(localized: "Up to date") : String(localized: "Syncing…")
        case .offline(let pending):
            return pending == 0 ? String(localized: "Offline") : String(localized: "Offline, \(changes(pending)) waiting")
        case .storageFull(let pending):
            let waiting = pending == 0 ? "" : String(localized: " (\(changes(pending)) waiting)")
            return String(localized: "Your account is full, so new changes will stay on this \(ThisDevice.name) for now\(waiting).")
        case .cannotSync(.tooManyDeletes(let n)):
            return String(localized: "Sync paused: this would have deleted \(n) items everywhere at once, so nothing was sent. Browsa is fetching your account again to sort it out.")
        case .cannotSync(.seedTooLarge):
            return String(localized: "Can't sync: there's too much on this \(ThisDevice.name) to start your account with.")
        case .stopped(let reason):
            switch reason {
            case .stopped: return String(localized: "Paused")
            case .signedOut: return String(localized: "Signed out. Everything stays on this \(ThisDevice.name).")
            case .sessionLost: return String(localized: "You've been signed out. Sign in again to keep syncing.")
            case .accountDeleted: return String(localized: "This account was deleted. Sync is off, and everything stays on this \(ThisDevice.name).")
            case .unsupportedVersion: return String(localized: "Update Browsa to keep syncing.")
            case .forbidden: return String(localized: "Can't sync: the server refused this app.")
            case .stateUnreadable: return String(localized: "Can't sync: Browsa couldn't read this \(ThisDevice.name)'s tabs when it opened. Nothing was changed.")
            case .saveFailed: return String(localized: "Can't sync: Browsa couldn't save this \(ThisDevice.name)'s tabs, so it stopped before changing anything. Quit and reopen Browsa to try again.")
            }
        }
    }

    static func changes(_ n: Int) -> String { n == 1 ? String(localized: "1 change") : String(localized: "\(n) changes") }

    /// The client is connected and caught up.
    static func isCaughtUp(_ status: SyncClient.Status) -> Bool {
        switch status {
        case .upToDate, .storageFull: true
        default: false
        }
    }

    /// Changes waiting to be sent, where the status says.
    static func pending(_ status: SyncClient.Status) -> Int {
        switch status {
        case .upToDate(let n), .offline(let n), .storageFull(let n): n
        default: 0
        }
    }
}
