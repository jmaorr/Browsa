import Foundation
import Testing
@testable import Account
import Sync

/// The fixes from the account co-review (co-review 7).
@MainActor
@Suite struct DeletionPendingTests {
    /// A device that just got 502 from DELETE /v1/account: data gone, Clerk user still being deleted.
    private func afterA502() async throws -> (Harness, AccountManager) {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.status = 502
        let manager = h.manager()
        #expect(try await manager.deleteAccount(code: "123456") == .dataDeletedAccountPending)
        return (h, manager)
    }

    @Test func a502BehavesAsDeletedForSync() async throws {
        let (h, manager) = try await afterA502()
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
        #expect(!manager.presence.hasAccount)
        #expect(h.store.load() == .deletionPending(userID: "user_alice", email: "alice@example.com"))
        // Sync stays off: no token for this account, and SyncClient is told the session is gone.
        await #expect(throws: AccountError.notSignedIn) { try await manager.token() }
        let provider = manager.tokenProvider { SyncClient.SessionLost() }
        await #expect(throws: SyncClient.SessionLost.self) { try await provider() }
        // No sign-in form (nothing that leads to a new account under the same sign-in) and no second delete.
        #expect(manager.makeSignInFlow() == nil)
        #expect(manager.makeDeletion() == nil)
    }

    @Test func whenClerkFinishesItNeverLooksLikeALostSession() async throws {
        let (h, manager) = try await afterA502()
        h.backend.currentUser = nil // The server's alarm deleted the Clerk user.
        h.backend.userAfterRefresh = .some(nil)
        await manager.connect()
        #expect(manager.status == .signedOut)
        #expect(h.store.load() == SignInPresence.none)
        #expect(!manager.sessionLost)
    }

    @Test func aRelaunchWhileDeletionFinishesStaysFinishing() async {
        let h = Harness(presence: .deletionPending(userID: "user_alice", email: "alice@example.com"))
        h.backend.userAtStart = Harness.alice
        h.backend.userAfterRefresh = .some(Harness.alice)
        let manager = h.manager()
        manager.launch()
        for _ in 0..<20 { await Task.yield() }
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
        #expect(h.backend.calls == ["start", "refresh"])
    }

    @Test func aRelaunchAfterClerkFinishedSignsOutHere() async {
        let h = Harness(presence: .deletionPending(userID: "user_alice", email: "alice@example.com"))
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .signedOut)
    }

    @Test func offlineWhileFinishingChangesNothing() async {
        let h = Harness(presence: .deletionPending(userID: "user_alice", email: "alice@example.com"))
        h.backend.refreshError = .unreachable
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
    }

    @Test func tryAgainCallsTheServerAgainAndFinishesOn200() async throws {
        let (h, manager) = try await afterA502()
        h.http.status = 200
        #expect(try await manager.retryDeletion() == .deleted)
        #expect(h.http.requests.count == 2)
        #expect(h.http.requests.last?.httpMethod == "DELETE")
        #expect(manager.status == .signedOut)
        #expect(h.backend.calls.last == "signOut")
    }

    @Test func tryAgainWith502StaysFinishing() async throws {
        let (h, manager) = try await afterA502()
        #expect(try await manager.retryDeletion() == .dataDeletedAccountPending)
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
        #expect(h.http.requests.count == 2)
    }

    @Test func tryAgainWhenClerkAlreadyDeletedTheUserFinishes() async throws {
        let (h, manager) = try await afterA502()
        h.backend.tokens = [.success(nil)]
        h.backend.userAfterRefresh = .some(nil)
        #expect(try await manager.retryDeletion() == .deleted)
        #expect(h.http.requests.count == 1)
        #expect(manager.status == .signedOut)
    }

    @Test func signOutWhileFinishingForgetsTheAccount() async throws {
        let (h, manager) = try await afterA502()
        await manager.signOut()
        #expect(manager.status == .signedOut)
        #expect(h.store.load() == SignInPresence.none)
        #expect(h.backend.calls.last == "signOut")
    }

    @Test func theSheetSaysTheAccountIsBeingRemoved() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.status = 502
        let deletion = try #require(h.manager().makeDeletion())
        await deletion.sendCode()
        deletion.code = "123456"
        await deletion.delete()
        #expect(deletion.phase == .finished(.dataDeletedAccountPending))
        #expect(deletion.resultMessage == "Your synced data is deleted. We're still closing the account itself, which finishes on its own.")
    }
}

@MainActor
@Suite struct ReleaseGuardTests {
    static let devKey = "pk_test_YWNjZXB0ZWQtbG9uZ2hvcm4tMzc2Mi5jbGVyay5hY2NvdW50cy5kZXYk"
    // "clerk.browsa.app$" in base64, as a production key would carry it.
    static let liveKey = "pk_live_Y2xlcmsuYnJvd3NhLmFwcCQ"
    // A live-looking key whose instance is still on accounts.dev.
    static let liveKeyOnDevHost = "pk_live_YWNjZXB0ZWQtbG9uZ2hvcm4tMzc2Mi5jbGVyay5hY2NvdW50cy5kZXYk"

    /// The two values in project.yml's Release settings: accepted without the Debug allowance, and not marked
    /// as a test build.
    @Test func releaseSettingsAreTheProductionInstanceAndServer() throws {
        let configuration = try #require(AccountConfiguration(publishableKey: "pk_live_Y2xlcmsuYnJvd3NhLmFwcCQ",
                                                             syncServerURL: "https://sync.browsa.app",
                                                             allowsDevelopment: false))
        #expect(!configuration.isDevelopmentInstance)
        #expect(configuration.syncSocketURL.absoluteString == "wss://sync.browsa.app/v1/sync")
        #expect(configuration.deleteAccountURL.absoluteString == "https://sync.browsa.app/v1/account")
    }

    @Test func releaseRefusesADevelopmentKey() {
        #expect(AccountConfiguration(publishableKey: Self.devKey, syncServerURL: "https://sync.browsa.app", allowsDevelopment: false) == nil)
    }

    @Test func releaseRefusesAnAccountsDevInstance() {
        #expect(AccountConfiguration(publishableKey: Self.liveKeyOnDevHost, syncServerURL: "https://sync.browsa.app", allowsDevelopment: false) == nil)
    }

    @Test func releaseRefusesTheStagingSyncServer() {
        #expect(AccountConfiguration(publishableKey: Self.liveKey, syncServerURL: "https://browsa-sync-staging.joshua-orr.workers.dev", allowsDevelopment: false) == nil)
        #expect(AccountConfiguration(publishableKey: Self.liveKey, syncServerURL: "http://localhost:8787", allowsDevelopment: false) == nil)
    }

    @Test func releaseAcceptsProduction() {
        let configuration = AccountConfiguration(publishableKey: Self.liveKey, syncServerURL: "https://sync.browsa.app", allowsDevelopment: false)
        #expect(configuration?.isDevelopmentInstance == false)
    }

    @Test func debugAcceptsTheDevelopmentInstance() {
        #expect(AccountConfiguration(publishableKey: Self.devKey, syncServerURL: "https://browsa-sync-staging.joshua-orr.workers.dev", allowsDevelopment: true) != nil)
    }

    @Test func theInstanceHostIsReadFromTheKey() {
        #expect(AccountConfiguration.instanceHost(of: Self.devKey) == "accepted-longhorn-3762.clerk.accounts.dev")
        #expect(AccountConfiguration.instanceHost(of: Self.liveKey) == "clerk.browsa.app")
    }
}

@MainActor
@Suite struct AvailabilityTests {
    @Test func unconfiguredBuildHasNoSyncSettings() {
        #expect(!Harness().manager(configured: false).isAvailable)
        #expect(Harness().manager().isAvailable)
    }

    @Test func selfCheckDoesNotStartClerkWithoutAnAccount() async {
        let h = Harness(presence: .choseSignOut)
        let report = await AccountSelfCheck.run(h.manager())
        #expect(h.made.value == 0)
        #expect(report.contains("no account on this device"))
    }

    @Test func selfCheckVerdictComesFromClerksServer() async {
        // Clerk had nothing at start (say its copy loads late) but its server has the session: survived.
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAfterRefresh = .some(Harness.alice)
        let report = await AccountSelfCheck.run(h.manager())
        #expect(report.contains("verdict: the session survived the relaunch"))
    }

    @Test func selfCheckOfflineGivesNoVerdict() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.refreshError = .unreachable
        let report = await AccountSelfCheck.run(h.manager())
        #expect(!report.contains("verdict"))
        #expect(report.contains("can't tell offline"))
    }
}

@Suite struct NetworkErrorTests {
    struct Wrapped: Error { var underlying: any Error }

    @Test func aWrappedNetworkErrorIsUnreachable() {
        let error = Wrapped(underlying: URLError(.notConnectedToInternet))
        #expect(AccountBackendError.from(error, unwrap: { ($0 as? Wrapped)?.underlying }) == .unreachable)
    }

    @Test func anNSErrorFromURLLoadingIsUnreachable() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        #expect(AccountBackendError.from(error) == .unreachable)
        let nested = NSError(domain: "Other", code: 1, userInfo: [NSUnderlyingErrorKey: error])
        #expect(AccountBackendError.from(nested) == .unreachable)
    }
}

@MainActor
@Suite struct DeletionRetryTests {
    @Test func aFailureAfterTheCodeWasUsedAsksForANewCode() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.error = URLError(.networkConnectionLost)
        let deletion = try #require(h.manager().makeDeletion())
        await deletion.sendCode()
        deletion.code = "123456"
        await deletion.delete()
        #expect(deletion.needsNewCode)
        #expect(deletion.errorMessage?.hasSuffix("Send a new code to try again.") == true)
        #expect(deletion.code.isEmpty)
        // Deleting again without a new code doesn't re-send the used one.
        deletion.code = "123456"
        await deletion.delete()
        #expect(h.backend.calls.filter { $0.hasPrefix("completeReverification") }.count == 1)
        await deletion.sendCode()
        #expect(!deletion.needsNewCode)
    }

    @Test func aWrongCodeDoesNotNeedANewOne() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        let deletion = try #require(h.manager().makeDeletion())
        await deletion.sendCode()
        deletion.code = "000000"
        await deletion.delete()
        #expect(!deletion.needsNewCode)
    }
}

/// A pending deletion ends only on an answer from Clerk's server, never on the copy Clerk reads at start.
@MainActor
@Suite struct DeletionPendingRefreshTests {
    private let pending = SignInPresence.deletionPending(userID: "user_alice", email: "alice@example.com")

    @Test func noUserInTheDeviceCopyButTheServerHasItStaysPending() async {
        let h = Harness(presence: pending)
        h.backend.userAtStart = nil // A slow load: Clerk's copy has no user yet.
        h.backend.userAfterRefresh = .some(Harness.alice)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
        #expect(h.store.load() == pending)
        #expect(!h.backend.calls.contains("signOut"))
    }

    @Test func theServerHasNoUserSoTheAccountIsForgotten() async {
        let h = Harness(presence: pending)
        h.backend.userAtStart = nil
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .signedOut)
        #expect(h.store.load() == SignInPresence.none)
    }

    @Test func offlineWithNoUserInTheDeviceCopyStaysPending() async {
        let h = Harness(presence: pending)
        h.backend.userAtStart = nil
        h.backend.refreshError = .unreachable
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
        #expect(h.store.load() == pending)
        #expect(manager.isOffline)
    }

    @Test func aFailedRefreshThatIsNotOfflineAlsoStaysPending() async {
        let h = Harness(presence: pending)
        h.backend.refreshError = .api(code: "internal_clerk_error", message: nil)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .deletionFinishing(email: "alice@example.com"))
    }
}
