import Foundation
import Observation

/// The optional Browsa account on this device. One per app, made at launch and passed to every window and
/// sheet that shows account views.
///
/// Rules (docs/superpowers/specs/2026-11-30-account-design.md):
/// - Whether the device has an account comes from `presence` (stored on the device), never from Clerk's state
///   at that moment.
/// - Clerk is started only when the device has an account or the sign-in form opens. A signed-out Browsa makes
///   no Clerk request and pays nothing at launch.
/// - Three different things are kept apart: the person chose to sign out (`presence == .choseSignOut`), the
///   session was lost (`sessionLost`), and Clerk couldn't be reached (`isOffline`). Being offline never signs
///   anyone out and never clears anything.
/// - Tokens are asked for on every use and never kept or logged here.
@MainActor
@Observable
public final class AccountManager {
    /// What the Settings pane shows.
    public enum Status: Equatable, Sendable {
        /// This build can't sign in (no configuration).
        case unavailable
        /// No account on this device.
        case signedOut
        /// The person signed out. Everything on the device stayed.
        case signedOutByChoice
        /// Signed out here because the account was deleted from another device. Everything on the device stayed.
        case signedOutAccountDeleted
        /// Signed in with this email address.
        case signedIn(email: String)
        /// Was signed in with this address, but the sign-in ended on its own. Sign in again.
        case sessionLost(email: String)
        /// The data is deleted and the server is still deleting the account itself. Sync is off for good for
        /// this account; the pane offers only Try Again and Sign Out.
        case deletionFinishing(email: String)
    }

    /// The result of deleting the account (`DELETE /v1/account`).
    public enum DeletionOutcome: Equatable, Sendable {
        /// Everything is gone: the data on the server and the account. This device is signed out.
        case deleted
        /// The data on the server is gone, but the account itself isn't deleted yet (HTTP 502). The server
        /// keeps trying by itself. Not a success. From here the device behaves as deleted for sync
        /// (`SignInPresence.deletionPending`), so nothing can fill the account again or lead into a new one.
        case dataDeletedAccountPending
    }

    public static let notConnectedStatus = String(localized: "Signed in. Sync is not connected in this build yet.")

    /// Nil when this build can't sign in.
    public let configuration: AccountConfiguration?
    /// Whether this device has an account, as remembered on the device.
    public private(set) var presence: SignInPresence {
        didSet { if presence != oldValue { store.save(presence) } }
    }
    /// The sign-in ended on its own (expired or revoked). Cleared by signing in again or signing out.
    public private(set) var sessionLost = false
    /// The last attempt to reach Clerk or the sync server failed for want of a network.
    public private(set) var isOffline = false
    /// The line under the email address in Settings. The next stage feeds it from `SyncClient`.
    public var syncStatus = AccountManager.notConnectedStatus

    @ObservationIgnored private let store: SignInPresenceStore
    @ObservationIgnored private let http: any AccountHTTP
    @ObservationIgnored private let makeBackend: @MainActor (AccountConfiguration) -> any AccountBackend
    @ObservationIgnored private var backendInstance: (any AccountBackend)?
    @ObservationIgnored private var launched = false
    /// The device-copy check of the self-check: whether Clerk had a user before any network request.
    @ObservationIgnored public private(set) var hadSessionAtStart: Bool?

    public init(configuration: AccountConfiguration?, store: SignInPresenceStore, http: any AccountHTTP,
                makeBackend: @escaping @MainActor (AccountConfiguration) -> any AccountBackend) {
        self.configuration = configuration
        self.store = store
        self.http = http
        self.makeBackend = makeBackend
        self.presence = store.load()
    }

    /// The app's manager: configuration from the Info.plist, Clerk, and URLSession through the request guard.
    /// `allowsDevelopment` is the app's own `#if DEBUG`: only a Debug build may use Clerk's development
    /// instance or the staging server (`AccountConfiguration`).
    public convenience init(allowsDevelopment: Bool, bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        let configuration = AccountConfiguration(infoDictionary: bundle.infoDictionary, allowsDevelopment: allowsDevelopment)
        let http: any AccountHTTP = configuration.map { GuardedHTTP(guard: RequestGuard(syncServerURL: $0.syncServerURL)) }
            ?? GuardedHTTP(guard: RequestGuard(syncServerURL: URL(string: "https://invalid.invalid")!))
        self.init(configuration: configuration, store: SignInPresenceStore(defaults: defaults), http: http,
                  makeBackend: { ClerkBackend(publishableKey: $0.publishableKey) })
    }

    public var status: Status {
        guard configuration != nil else { return .unavailable }
        switch presence {
        case .none: return .signedOut
        case .choseSignOut: return .signedOutByChoice
        case .accountDeleted: return .signedOutAccountDeleted
        case .signedIn(_, let email): return sessionLost ? .sessionLost(email: email) : .signedIn(email: email)
        case .deletionPending(_, let email): return .deletionFinishing(email: email)
        }
    }

    /// False in a build that can't sign in. The apps then show no Sync pane or row at all.
    public var isAvailable: Bool { configuration != nil }

    /// The backend, if it has been started.
    public var backend: (any AccountBackend)? { backendInstance }

    // MARK: Launch

    /// Call once at launch. Starts Clerk only if this device has an account, and then checks the session in
    /// the background. Does nothing at all otherwise.
    public func launch() {
        guard !launched else { return }
        launched = true
        guard configuration != nil, presence.hasAccount || presence.isDeletionPending else { return }
        Task { await connect() }
    }

    /// Starts the backend if it isn't yet. Nil when the build has no configuration.
    @discardableResult
    func startedBackend() -> (any AccountBackend)? {
        if let backendInstance { return backendInstance }
        guard let configuration else { return nil }
        let backend = makeBackend(configuration)
        backend.start()
        hadSessionAtStart = backend.currentUser != nil
        backendInstance = backend
        return backend
    }

    /// Checks the session against Clerk. Offline leaves everything as it is. While an account deletion is
    /// finishing, this notices when Clerk no longer has the user and forgets the account.
    public func connect() async {
        guard presence.hasAccount || presence.isDeletionPending, let backend = startedBackend() else { return }
        guard await refresh(backend) else { return }
        // Only after a successful refresh from Clerk's server: the copy Clerk reads at start may load late,
        // and must never end a pending deletion early.
        if case .deletionPending(let id, _) = presence {
            if backend.currentUser?.id != id { await finishDeletion(backend) }
            return
        }
        confirmSession(backend)
    }

    /// The account is gone: end any session Clerk still has here and forget the account.
    private func finishDeletion(_ backend: any AccountBackend) async {
        if backend.currentUser != nil { try? await backend.signOut() }
        presence = .none
        sessionLost = false
    }

    /// Refreshes, noting whether Clerk could be reached. True when the refresh worked.
    private func refresh(_ backend: any AccountBackend) async -> Bool {
        do {
            try await backend.refresh()
            isOffline = false
            return true
        } catch {
            if AccountBackendError.from(error) == .unreachable { isOffline = true }
            return false
        }
    }

    /// After a successful refresh: is the account's user still signed in? Returns true if so.
    @discardableResult
    private func confirmSession(_ backend: any AccountBackend) -> Bool {
        guard case .signedIn(let id, _) = presence else { return false }
        if let user = backend.currentUser, user.id == id {
            presence = .signedIn(userID: id, email: user.primaryEmail?.address ?? presence.email ?? "")
            sessionLost = false
            return true
        }
        sessionLost = true
        return false
    }

    // MARK: Signing in

    /// A new sign-in form. Nil when this build can't sign in.
    /// None while an account deletion is finishing: signing in then could make a new account under the same
    /// address while the server is still deleting the old one.
    public func makeSignInFlow() -> SignInFlow? {
        guard configuration != nil, !presence.isDeletionPending else { return nil }
        return SignInFlow(manager: self)
    }

    /// Gets the backend ready for the sign-in form: started and refreshed. A session Clerk still holds when the
    /// device has no account (a sign-out that couldn't reach Clerk, say) is signed out first, so any email can
    /// sign in.
    func prepareForSignIn() async -> (any AccountBackend)? {
        guard let backend = startedBackend() else { return nil }
        _ = await refresh(backend)
        if !presence.hasAccount, backend.currentUser != nil {
            try? await backend.signOut()
        }
        return backend
    }

    /// Called by `SignInFlow` when Clerk has a session. True when the device now has the account.
    func didSignIn() async -> Bool {
        guard let backend = backendInstance else { return false }
        if backend.currentUser == nil { _ = await refresh(backend) }
        guard let user = backend.currentUser else { return false }
        presence = .signedIn(userID: user.id, email: user.primaryEmail?.address ?? "")
        sessionLost = false
        return true
    }

    // MARK: Tokens

    /// A session token for the sync server, asked of Clerk on every call and never kept.
    ///
    /// Throws `AccountError.sessionLost` only when the session is really gone (Clerk was reached and has no
    /// session for this account), `.unreachable` when offline, `.notSignedIn` when the device has no account,
    /// and `.failed` for anything passing.
    public func token() async throws(AccountError) -> String {
        try await token(minimumLifetime: 30, bypassCache: false)
    }

    private func token(minimumLifetime: TimeInterval, bypassCache: Bool) async throws(AccountError) -> String {
        guard configuration != nil else { throw .unavailable }
        guard presence.hasAccount, let backend = startedBackend() else { throw .notSignedIn }
        if sessionLost { throw .sessionLost }
        do {
            if let token = try await backend.sessionToken(minimumLifetime: minimumLifetime, bypassCache: bypassCache) {
                isOffline = false
                return token
            }
        } catch {
            switch AccountBackendError.from(error) {
            case .unreachable:
                isOffline = true
                throw .unreachable
            case .api: break // Check below whether the session is still there.
            case .other: throw .failed
            }
        }
        // No token, or Clerk refused: find out whether the session is gone or this was a passing failure.
        do {
            try await backend.refresh()
            isOffline = false
        } catch {
            if AccountBackendError.from(error) == .unreachable { isOffline = true; throw .unreachable }
            throw .failed
        }
        if confirmSession(backend) { throw .failed }
        throw .sessionLost
    }

    /// A token provider for `SyncClient`. `sessionLost` makes the error to throw when the session is gone;
    /// the app passes `{ SyncClient.SessionLost() }`, so this module needn't import Sync. Other failures are
    /// thrown as `AccountError`, which SyncClient retries with backoff.
    public nonisolated func tokenProvider(sessionLost: @escaping @Sendable () -> any Error)
        -> @Sendable () async throws -> String {
        { [weak self] in
            guard let self else { throw sessionLost() }
            do {
                return try await self.token()
            } catch AccountError.sessionLost, AccountError.notSignedIn {
                throw sessionLost()
            }
        }
    }

    // MARK: Signing out

    /// Signs out. Everything on the device stays. Works offline: the device is signed out at once, and Clerk's
    /// session is ended now if it can be reached, or before the next sign-in otherwise.
    public func signOut() async {
        await signOut(leaving: .choseSignOut)
    }

    /// The account was deleted from another device: sign out here and remember why, so Settings doesn't say
    /// the person signed out. Everything on the device stays.
    public func signOutBecauseAccountWasDeleted() async {
        await signOut(leaving: .accountDeleted)
    }

    private func signOut(leaving left: SignInPresence) async {
        // Signing out while a deletion finishes just forgets the account: there is nothing to come back to.
        presence = presence.isDeletionPending ? .none : left
        sessionLost = false
        guard let backend = startedBackend() else { return }
        do {
            try await backend.signOut()
        } catch {
            if AccountBackendError.from(error) == .unreachable { isOffline = true }
        }
    }

    // MARK: Deleting the account

    /// The delete-account sheet's logic. Nil when this device has no account.
    public func makeDeletion() -> AccountDeletion? {
        presence.hasAccount ? AccountDeletion(manager: self) : nil
    }

    /// The email address the deletion code goes to.
    public var deletionEmail: String? { backendInstance?.currentUser?.primaryEmail?.address ?? presence.email }

    /// Step one of deleting the account: sends a fresh code to the account's email address, to check it's
    /// really them.
    public func sendDeletionCode() async throws(AccountError) {
        guard configuration != nil else { throw .unavailable }
        guard presence.hasAccount, let backend = startedBackend() else { throw .notSignedIn }
        if backend.currentUser == nil {
            guard await refresh(backend) else { throw isOffline ? .unreachable : .failed }
            guard confirmSession(backend) else { throw .sessionLost }
        }
        guard let email = backend.currentUser?.primaryEmail else { throw .sessionLost }
        do {
            try await backend.startReverification(emailAddressID: email.id)
        } catch {
            throw mapped(error)
        }
    }

    /// Step two: checks the code, then asks the sync server to delete the data and the account
    /// (`DELETE /v1/account`, with a token fresh from Clerk's server). Success only on `200`.
    public func deleteAccount(code: String) async throws(AccountError) -> DeletionOutcome {
        guard let configuration else { throw .unavailable }
        guard presence.hasAccount, let backend = startedBackend() else { throw .notSignedIn }
        let verified: Bool
        do {
            verified = try await backend.completeReverification(code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            throw mapped(error)
        }
        guard verified else { throw .provider(code: "verification_incomplete", message: String(localized: "That code didn't finish the check. Send a new one.")) }

        // The server allows no clock tolerance here, so skip Clerk's cache for a token with a full minute.
        let token = try await self.token(minimumLifetime: 60, bypassCache: true)
        return try await sendDelete(token: token, configuration: configuration, backend: backend)
    }

    /// Try Again while a deletion finishes (after a 502): asks the server again, which is safe and makes it
    /// retry deleting the Clerk user at once. No new code: the person proved it was them a moment ago, and
    /// their data is already gone. If Clerk no longer has the user, the deletion has finished.
    public func retryDeletion() async throws(AccountError) -> DeletionOutcome {
        guard let configuration else { throw .unavailable }
        guard case .deletionPending(let id, _) = presence, let backend = startedBackend() else { throw .notSignedIn }
        var token: String?
        do {
            token = try await backend.sessionToken(minimumLifetime: 60, bypassCache: true)
        } catch {
            let failure = AccountBackendError.from(error)
            if failure == .unreachable { isOffline = true; throw .unreachable }
            if case .other = failure { throw .failed }
        }
        guard let token else {
            // No token: has Clerk finished deleting the user?
            guard await refresh(backend) else { throw isOffline ? .unreachable : .failed }
            guard backend.currentUser?.id != id else { throw .failed }
            await finishDeletion(backend)
            return .deleted
        }
        return try await sendDelete(token: token, configuration: configuration, backend: backend)
    }

    /// `DELETE /v1/account` with the token, and what its answer means for this device.
    private func sendDelete(token: String, configuration: AccountConfiguration,
                            backend: any AccountBackend) async throws(AccountError) -> DeletionOutcome {
        var request = URLRequest(url: configuration.deleteAccountURL)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 30
        let authorized: URLRequest
        do {
            authorized = try RequestGuard(syncServerURL: configuration.syncServerURL).authorize(request, token: token)
        } catch {
            throw .failed
        }
        let response: HTTPURLResponse
        do {
            (_, response) = try await http.send(authorized)
            isOffline = false
        } catch {
            if AccountBackendError.from(error) == .unreachable { isOffline = true; throw .unreachable }
            throw .failed
        }
        switch response.statusCode {
        case 200:
            // The Clerk user is gone, so its session is too. End it here and forget the account.
            await finishDeletion(backend)
            return .deleted
        case 502:
            // The data is gone; the server is still deleting the Clerk user. Keep Clerk's session (for Try
            // Again) but behave as deleted for sync from now on.
            switch presence {
            case .signedIn(let id, let email), .deletionPending(let id, let email):
                presence = .deletionPending(userID: id, email: email)
            case .none, .choseSignOut, .accountDeleted:
                break
            }
            sessionLost = false
            return .dataDeletedAccountPending
        default:
            throw .server(status: response.statusCode)
        }
    }

    private func mapped(_ error: any Error) -> AccountError {
        let backendError = AccountBackendError.from(error)
        if backendError == .unreachable { isOffline = true }
        return AccountError.from(backendError)
    }
}
