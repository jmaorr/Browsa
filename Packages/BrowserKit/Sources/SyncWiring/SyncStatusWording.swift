import Foundation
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
            return "Your account's storage is full. New changes stay on this device\(waiting)."
        case .cannotSync(.tooManyDeletes(let n)):
            return "Can't sync: this would delete \(n) items everywhere at once, so nothing was sent. Fetching your account again to put it right."
        case .cannotSync(.seedTooLarge):
            return "Can't sync: there's too much on this device to start your account with."
        case .stopped(let reason):
            switch reason {
            case .stopped: return "Paused"
            case .signedOut: return "Signed out. Everything stays on this device."
            case .sessionLost: return "Your sign-in has ended. Sign in again to carry on syncing."
            case .accountDeleted: return "This account was deleted. Sync is off; everything stays on this device."
            case .unsupportedVersion: return "Can't sync: update Browsa to carry on syncing."
            case .forbidden: return "Can't sync: the server refused this app."
            case .stateUnreadable: return "Can't sync: this device's tabs couldn't be read when Browsa opened. Nothing was changed."
            case .saveFailed: return "Can't sync: Browsa couldn't save this device's tabs, so it stopped before changing anything. Quit and reopen Browsa to try again."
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
