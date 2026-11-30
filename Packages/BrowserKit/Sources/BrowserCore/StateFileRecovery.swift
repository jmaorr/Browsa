import Foundation

/// What happens when `state.json` is there but can't be read.
///
/// Both apps then start from a fresh Personal and Work state, as they always have, and their next save writes over
/// the unreadable file. Before that can happen this keeps a dated copy of it beside it (`state-unreadable-<date>.json`),
/// so it can still be looked at or put back by hand, and leaves a small marker (`state-load-failed.json`).
///
/// The marker is for Browsa Sync: while it is there, a signed-in device doesn't trust its state as a record of what
/// it had synced. It joins the account afresh (a first join, which keeps everything on both sides and deletes
/// nothing) instead of comparing the fallback with what it last synced, and only a completed join removes the marker.
/// Without an account the marker is never read.
public enum StateFileRecovery {
    /// The marker beside `stateFile`.
    public static func markerURL(for stateFile: URL) -> URL {
        stateFile.deletingLastPathComponent().appending(path: "state-load-failed.json")
    }

    /// `stateFile` exists but couldn't be read: keep a dated copy and leave the marker. Does nothing if the file
    /// isn't there (a new install is not a failed load).
    public static func recordFailedLoad(of stateFile: URL, at date: Date = .now) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stateFile.path) else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = f.string(from: date)
        let copy = stateFile.deletingLastPathComponent().appending(path: "state-unreadable-\(stamp).json")
        if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: stateFile, to: copy) }
        let note = #"{"failedAt":"\#(ISO8601DateFormatter().string(from: date))","copy":"\#(copy.lastPathComponent)"}"#
        try? Data(note.utf8).write(to: markerURL(for: stateFile), options: .atomic)
    }

    /// Whether a failed load hasn't been followed by a completed sync join yet.
    public static func hasFailedLoadMarker(for stateFile: URL) -> Bool {
        FileManager.default.fileExists(atPath: markerURL(for: stateFile).path)
    }

    /// A join has completed against this state: it's trusted again.
    public static func clearFailedLoadMarker(for stateFile: URL) {
        let marker = markerURL(for: stateFile)
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        try? FileManager.default.removeItem(at: marker)
    }
}
