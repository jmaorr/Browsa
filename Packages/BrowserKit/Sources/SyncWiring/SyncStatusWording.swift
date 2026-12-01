import Foundation
import Account
import Sync

/// The status line in Settings › Sync, in plain words, for each state of the client.
public enum SyncStatusWording {
    public static func text(for status: SyncClient.Status) -> String {
        switch status {
        case .idle, .connecting:
            return "Connecting…"
        case .catchingUp:
            return "Syncing…"
        case .upToDate(let pending):
            return pending == 0 ? "Up to date" : "Syncing…"
        case .offline(let pending):
            return pending == 0 ? "Offline" : "Offline, \(changes(pending)) waiting"
        case .storageFull(let pending):
            let waiting = pending == 0 ? "" : " (\(changes(pending)) waiting)"
            return "Your account is full, so new changes will stay on this \(ThisDevice.name) for now\(waiting)."
        case .cannotSync(.tooManyDeletes(let n)):
            return "Sync paused: this would have deleted \(n) items everywhere at once, so nothing was sent. Browsa is fetching your account again to sort it out."
        case .cannotSync(.seedTooLarge):
            return "Can't sync: there's too much on this \(ThisDevice.name) to start your account with."
        case .stopped(let reason):
            switch reason {
            case .stopped: return "Paused"
            case .signedOut: return "Signed out. Everything stays on this \(ThisDevice.name)."
            case .sessionLost: return "You've been signed out. Sign in again to keep syncing."
            case .accountDeleted: return "This account was deleted. Sync is off, and everything stays on this \(ThisDevice.name)."
            case .unsupportedVersion: return "Update Browsa to keep syncing."
            case .forbidden: return "Can't sync: the server refused this app."
            case .stateUnreadable: return "Can't sync: Browsa couldn't read this \(ThisDevice.name)'s tabs when it opened. Nothing was changed."
            case .saveFailed: return "Can't sync: Browsa couldn't save this \(ThisDevice.name)'s tabs, so it stopped before changing anything. Quit and reopen Browsa to try again."
            }
        }
    }

    static func changes(_ n: Int) -> String { n == 1 ? "1 change" : "\(n) changes" }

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
