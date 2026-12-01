import Foundation
import Observation
import BrowserCore
import Sync
import Account

// The three things `SyncCoordinator` works with, each behind a protocol so the tests can use fakes: the app's
// state owner, the account, and the sync client.

/// The app's state owner as sync sees it: `BrowserState` on iOS, the Mac's `Library`.
@MainActor
public protocol SyncWiringHost: AnyObject {
    /// The state as it is now, or nil if it couldn't be read this run (`state.json` was there but didn't load).
    /// Never the fresh fallback state.
    func syncSnapshot() -> BrowserSnapshot?

    /// What stays on this device. Read each time it's needed.
    var syncExclusions: SyncExclusions { get }

    /// Applies `update` to the live state in place, at once (`SnapshotUpdate.apply(to:)`), then deals with what
    /// changed: a tab on screen that went away shows its successor by the close rule, pages of removed tabs are
    /// let go, and ids kept outside the snapshot follow `update.remap`. No waiting in here.
    func syncApplyNow(_ update: SnapshotUpdate) -> SnapshotMerge.Result

    /// Tabs whose address just came from another device: load it now if the tab is on screen and nobody is
    /// typing, otherwise when the tab is next shown.
    func syncShowRemotePages(_ tabIDs: Set<UUID>)

    /// Saves `state.json` now (without asking pages for their back and forward lists: they haven't changed) and
    /// returns once it is on disk. False if it couldn't be written: sync then keeps nothing and stops.
    func syncSaveNow() async -> Bool

    /// `state.json` was there at launch but couldn't be read, so the live state is the fresh fallback.
    var syncStateLoadFailed: Bool { get }

    /// Connects (a coordinator) or disconnects (nil) the host's hooks: the call after each save, the page
    /// observer, the bulk-removal notice. Nil whenever sync isn't running, so those hooks cost nothing.
    func syncAttach(_ coordinator: SyncCoordinator?)
}

/// Where the account stands, as far as sync cares.
public enum SyncAccountState: Equatable, Sendable {
    /// This build has no account configuration.
    case unavailable
    /// No account on this device.
    case none
    /// The person signed out. Everything on the device stays.
    case choseSignOut
    /// Signed in, and the session holds as far as anyone knows.
    case signedIn(userID: String)
    /// Signed in, but the session ended on its own. Sync waits for a new sign-in.
    case sessionLost(userID: String)
    /// The account's data was deleted and the account itself is being removed. Sync is off for good for it.
    case deletionPending(userID: String)

    var userID: String? {
        switch self {
        case .signedIn(let id), .sessionLost(let id), .deletionPending(let id): id
        case .unavailable, .none, .choseSignOut: nil
        }
    }
}

/// The account, as `SyncCoordinator` uses it. `AccountManager` conforms.
@MainActor
public protocol SyncAccountSource: AnyObject {
    /// Observable: the coordinator watches it and starts or stops sync as it changes.
    var syncAccountState: SyncAccountState { get }
    /// The line under the email address in Settings › Sync.
    var syncStatus: String { get set }
    /// The sync socket's address (`wss://…/v1/sync`). Nil when the build has no configuration.
    var syncSocketURL: URL? { get }
    /// Called for every connection. Throws `SyncClient.SessionLost` when the session is gone.
    func syncTokenProvider() -> @Sendable () async throws -> String
    /// Signs the device out of the account (everything on the device stays).
    func signOutOfAccount() async
    /// Signs the device out because the account was deleted from another device (everything on the device
    /// stays), remembering that it was a deletion and not the person signing out.
    func signOutOfDeletedAccount() async
}

extension AccountManager: SyncAccountSource {
    public var syncAccountState: SyncAccountState {
        guard configuration != nil else { return .unavailable }
        switch presence {
        case .none: return .none
        case .choseSignOut: return .choseSignOut
        // For sync there is simply no account any more; only Settings tells the two apart.
        case .accountDeleted: return .none
        case .signedIn(let id, _): return sessionLost ? .sessionLost(userID: id) : .signedIn(userID: id)
        case .deletionPending(let id, _): return .deletionPending(userID: id)
        }
    }

    public var syncSocketURL: URL? { configuration?.syncSocketURL }

    public func syncTokenProvider() -> @Sendable () async throws -> String {
        tokenProvider { SyncClient.SessionLost() }
    }

    public func signOutOfAccount() async { await signOut() }
    public func signOutOfDeletedAccount() async { await signOutBecauseAccountWasDeleted() }
}

/// The sync client calls the coordinator makes. `SyncClient` conforms; the tests use a fake.
public protocol SyncClientDriving: Actor {
    nonisolated var statusUpdates: AsyncStream<SyncClient.Status> { get }
    var status: SyncClient.Status { get }
    func start()
    func stop()
    func signOut()
    /// The app saved its state. `intendedBulkDelete` says the user just removed a lot on purpose.
    func localChanged(intendedBulkDelete: Bool)
    /// The account was deleted (or its deletion is pending): stop, and keep nothing of it.
    func forgetAccount()
    func notePendingPage(tabID: UUID, url: URL, title: String)
    func sendPage(tabID: UUID, url: URL, title: String)
    func uploadHistory()
    func clearHistory(at time: Date)
    func removeHistory(key: String, at time: Date)
    func settled() async
}

extension SyncClient: SyncClientDriving {}
