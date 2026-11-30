import Foundation
import Sync
import BrowserCore

/// Where sync keeps its files: everything in the app's `Browser` folder, beside `state.json`.
///
/// Nothing here is read or written until this device has an account.
public struct SyncFiles: Sendable {
    /// `…/Browser`, the folder holding `state.json`.
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// The app's state, written by the app only.
    public var stateFile: URL { folder.appending(path: "state.json") }
    /// History, written by `HistoryStore` only.
    public var historyFile: URL { folder.appending(path: "history.json") }
    /// Sync's own state: the shadow, the outbox, the last `seq` (`SyncState`).
    public var syncFile: URL { folder.appending(path: "sync.json") }
    /// Copies kept before sync changes anything big: the first join, a large delete.
    public var backupFolder: URL { folder.appending(path: "before-sync", directoryHint: .isDirectory) }

    /// A stamp for file names: `2026-12-01-143005`.
    static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: date)
    }

    /// Before a first join: copies of `state.json` and `history.json` as they were, so the merge can be undone by
    /// hand. Returns the folder.
    @discardableResult
    func saveBeforeFirstJoin(at date: Date = .now) -> URL {
        let stamp = Self.stamp(date)
        copy(stateFile, to: "state-before-first-join-\(stamp).json")
        copy(historyFile, to: "history-before-first-join-\(stamp).json")
        return backupFolder
    }

    /// Before applying a large batch of deletes from another device: a copy of `state.json`.
    func saveBeforeLargeDelete(at date: Date = .now) {
        copy(stateFile, to: "state-before-large-delete-\(Self.stamp(date)).json")
    }

    /// `state.json` failed to load in an earlier run and no join has completed since (`StateFileRecovery`).
    var stateNeedsJoin: Bool { StateFileRecovery.hasFailedLoadMarker(for: stateFile) }

    /// A join has completed: the state is trusted again.
    func stateJoined() { StateFileRecovery.clearFailedLoadMarker(for: stateFile) }

    /// Whether a first-join copy is there (for the footnote in Settings › Sync).
    var hasFirstJoinBackup: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backupFolder.path)) ?? []
        return names.contains { $0.hasPrefix("state-before-first-join-") }
    }

    private func copy(_ file: URL, to name: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        try? fm.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let target = backupFolder.appending(path: name)
        if fm.fileExists(atPath: target.path) { return }
        try? fm.copyItem(at: file, to: target)
    }

    /// Reads the sync state for `accountID`. Another account's state is replaced by a fresh one for this account
    /// (`SyncState.switchAccount`: first join against it). An unreadable file is never taken as empty without
    /// keeping it: a dated copy is saved beside it first, and then this device first-joins, which matches by id
    /// before name and keeps the account's deletes.
    func loadState(for accountID: String, now: Date = .now) -> SyncState {
        switch SyncState.read(from: syncFile) {
        case .loaded(var state):
            if state.accountID != accountID { state.switchAccount(to: accountID) }
            return state
        case .missing:
            return SyncState(accountID: accountID)
        case .unreadable(let data):
            let kept = folder.appending(path: "sync-unreadable-\(Self.stamp(now)).json")
            if !data.isEmpty { try? data.write(to: kept, options: .atomic) }
            else { try? FileManager.default.copyItem(at: syncFile, to: kept) }
            return SyncState(accountID: accountID)
        }
    }

    /// Removes the sync state of `accountID` (the account was deleted, or its deletion is finishing), or the empty
    /// state `SyncClient.forgetAccount()` leaves. Another account's file is left alone.
    func forgetState(of accountID: String) {
        guard case .loaded(let state) = SyncState.read(from: syncFile),
              state.accountID == accountID || state.accountID == nil else { return }
        try? SyncState.forget(at: syncFile)
    }
}

/// Lets a client's saves be switched off once its account is gone, so a save still waiting can't bring the file
/// back after it was forgotten.
final class PersistGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    func close() { lock.withLock { open = false } }
    var isOpen: Bool { lock.withLock { open } }
}
