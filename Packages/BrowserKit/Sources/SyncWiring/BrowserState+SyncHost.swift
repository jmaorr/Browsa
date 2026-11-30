#if os(iOS)
import Foundation
import BrowserCore
import Suggest
import Sync

/// The iPhone's state owner as a sync host. The work is in `BrowserCore` (`BrowserState+Sync.swift`); this only
/// joins it to the sync types.
extension BrowserState: SyncWiringHost {
    public func syncSnapshot() -> BrowserSnapshot? {
        // The fresh fallback after a failed load is never shown to sync as the real state.
        stateLoadFailed ? nil : currentSnapshot()
    }

    /// The Private Space is never in a snapshot; the default device-only addresses are left out by the client.
    public var syncExclusions: SyncExclusions { SyncExclusions() }

    public func syncApplyNow(_ update: SnapshotUpdate) -> SnapshotMerge.Result {
        // The iPhone keeps no Space ids outside the snapshot (outside links' Space is a synced setting).
        applyRemote(remap: update.remap.spaces) { spaces, archive, favorites, saved, settings in
            update.apply(to: &spaces, archive: &archive, favorites: &favorites, saved: &saved, settings: &settings)
        }
    }

    public func syncShowRemotePages(_ tabIDs: Set<UUID>) { showRemotePages(tabIDs) }

    public func syncSaveNow() async { saveImmediately() }

    public func syncAttach(_ coordinator: SyncCoordinator?) {
        pageObserver = coordinator
        if let coordinator {
            onSaved = { [weak coordinator] in coordinator?.localStateSaved() }
            onIntendedBulkRemoval = { [weak coordinator] in coordinator?.userRemovesManyAtOnce() }
        } else {
            onSaved = nil
            onIntendedBulkRemoval = nil
        }
    }
}
#endif
