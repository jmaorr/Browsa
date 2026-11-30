import Foundation
import Testing
@testable import Account
import Sync

@MainActor
@Suite struct AccountManagerTests {
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: Launch

    @Test func signedOutLaunchNeverTouchesClerk() async {
        let h = Harness(presence: .none)
        let manager = h.manager()
        manager.launch()
        await settle()
        #expect(h.made.value == 0)
        #expect(h.backend.calls.isEmpty)
        #expect(manager.status == .signedOut)
    }

    @Test func choseSignOutLaunchNeverTouchesClerk() async {
        let h = Harness(presence: .choseSignOut)
        let manager = h.manager()
        manager.launch()
        await settle()
        #expect(h.made.value == 0)
        #expect(manager.status == .signedOutByChoice)
    }

    @Test func unconfiguredBuildIsUnavailableAndNeverTouchesClerk() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        let manager = h.manager(configured: false)
        manager.launch()
        await settle()
        #expect(manager.status == .unavailable)
        #expect(manager.makeSignInFlow() == nil)
        #expect(h.made.value == 0)
        await #expect(throws: AccountError.unavailable) { try await manager.token() }
    }

    @Test func signedInLaunchStartsClerkAndConfirmsTheSession() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.userAfterRefresh = .some(Harness.alice)
        let manager = h.manager()
        manager.launch()
        await settle()
        #expect(h.made.value == 1)
        #expect(h.backend.calls == ["start", "refresh"])
        #expect(manager.hadSessionAtStart == true)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func offlineLaunchKeepsTheAccountAndClearsNothing() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.refreshError = .unreachable
        let manager = h.manager()
        await manager.connect()
        #expect(manager.isOffline)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
        #expect(h.store.load() == Harness.aliceSignedIn)
        #expect(!h.backend.calls.contains("signOut"))
    }

    @Test func offlineLaunchWithNoCopyOfTheSessionStillKeepsTheAccount() async {
        // Clerk couldn't read its copy and couldn't reach its server: that's not a lost session.
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.refreshError = .unreachable
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .signedIn(email: "alice@example.com"))
        #expect(!manager.sessionLost)
    }

    @Test func aSessionClerkNoLongerHasIsLostNotSignedOut() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .sessionLost(email: "alice@example.com"))
        // Still remembered as signed in: the person didn't choose this.
        #expect(h.store.load() == Harness.aliceSignedIn)
    }

    @Test func connectUpdatesAChangedEmailAddress() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        var renamed = Harness.alice
        renamed.emails = [.init(id: "email_a", address: "alice@new.example")]
        h.backend.userAfterRefresh = .some(renamed)
        let manager = h.manager()
        await manager.connect()
        #expect(manager.status == .signedIn(email: "alice@new.example"))
    }

    // MARK: Tokens

    @Test func tokenAsksClerkEveryTime() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.success("one"), .success("two")]
        let manager = h.manager()
        #expect(try await manager.token() == "one")
        #expect(try await manager.token() == "two")
        #expect(h.backend.calls.filter { $0.hasPrefix("sessionToken") }.count == 2)
    }

    @Test func tokenWithoutAnAccountIsNotSignedIn() async {
        let h = Harness(presence: .choseSignOut)
        let manager = h.manager()
        await #expect(throws: AccountError.notSignedIn) { try await manager.token() }
        #expect(h.made.value == 0)
    }

    @Test func tokenOfflineIsUnreachableAndKeepsTheAccount() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.failure(.unreachable)]
        let manager = h.manager()
        await #expect(throws: AccountError.unreachable) { try await manager.token() }
        #expect(manager.isOffline)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func noTokenAndNoSessionAfterRefreshIsSessionLost() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.tokens = [.success(nil)]
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await #expect(throws: AccountError.sessionLost) { try await manager.token() }
        #expect(manager.status == .sessionLost(email: "alice@example.com"))
        // Later calls say the same without asking Clerk again.
        let asked = h.backend.calls.count
        await #expect(throws: AccountError.sessionLost) { try await manager.token() }
        #expect(h.backend.calls.count == asked)
    }

    @Test func aClerkErrorWithTheSessionStillThereIsAPassingFailure() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.failure(.api(code: "internal_clerk_error", message: nil))]
        h.backend.userAfterRefresh = .some(Harness.alice)
        let manager = h.manager()
        await #expect(throws: AccountError.failed) { try await manager.token() }
        #expect(!manager.sessionLost)
    }

    @Test func aRevokedSessionIsSessionLost() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.failure(.api(code: "authentication_invalid", message: nil))]
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await #expect(throws: AccountError.sessionLost) { try await manager.token() }
    }

    @Test func aClerkErrorThenOfflineIsUnreachableNotLost() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.failure(.api(code: "authentication_invalid", message: nil))]
        h.backend.refreshError = .unreachable
        let manager = h.manager()
        await #expect(throws: AccountError.unreachable) { try await manager.token() }
        #expect(!manager.sessionLost)
    }

    @Test func aSessionForSomeoneElseIsNotThisAccountsSession() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.tokens = [.success(nil)]
        h.backend.userAfterRefresh = .some(Harness.bob)
        let manager = h.manager()
        await #expect(throws: AccountError.sessionLost) { try await manager.token() }
    }

    @Test func tokenProviderMapsALostSessionToSyncClientSessionLost() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.success("fine"), .success(nil), .failure(.unreachable)]
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        let provider = manager.tokenProvider { SyncClient.SessionLost() }
        #expect(try await provider() == "fine")
        await #expect(throws: SyncClient.SessionLost.self) { try await provider() }
    }

    @Test func tokenProviderPassesOtherFailuresOnForRetry() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.failure(.unreachable)]
        let manager = h.manager()
        let provider = manager.tokenProvider { SyncClient.SessionLost() }
        await #expect(throws: AccountError.unreachable) { try await provider() }
    }

    // MARK: Signing out

    @Test func signOutKeepsNothingButTheChoice() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        let manager = h.manager()
        await manager.signOut()
        #expect(manager.status == .signedOutByChoice)
        #expect(h.store.load() == .choseSignOut)
        #expect(h.backend.calls.contains("signOut"))
    }

    @Test func signOutOfflineStillSignsOutHereAndFinishesBeforeTheNextSignIn() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.signOutError = .unreachable
        let manager = h.manager()
        await manager.signOut()
        #expect(manager.status == .signedOutByChoice)
        #expect(manager.isOffline)
        #expect(h.backend.currentUser == Harness.alice) // Clerk couldn't be told.

        // Back online: opening the sign-in form ends the leftover session first.
        h.backend.signOutError = nil
        h.backend.calls = []
        _ = await manager.prepareForSignIn()
        #expect(h.backend.calls == ["refresh", "signOut"])
        #expect(h.backend.currentUser == nil)
    }

    @Test func aChosenSignOutIsRememberedAcrossLaunches() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        await h.manager().signOut()
        let relaunched = h.manager()
        #expect(relaunched.status == .signedOutByChoice)
    }

    // MARK: Deleting the account

    @Test func deleteSendsAFreshCodeThenCallsTheServerWithAFreshToken() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.backend.tokens = [.success("fresh-token")]
        let manager = h.manager()
        try await manager.sendDeletionCode()
        #expect(h.backend.calls.contains("startReverification:email_a"))
        let outcome = try await manager.deleteAccount(code: " 123456 ")
        #expect(outcome == .deleted)
        #expect(h.backend.calls.contains("completeReverification:123456"))
        #expect(h.backend.calls.contains("sessionToken:60:true"))
        let request = try #require(h.http.requests.first)
        #expect(request.httpMethod == "DELETE")
        #expect(request.url?.absoluteString == "https://sync.example.com/v1/account")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh-token")
        #expect(manager.status == .signedOut)
        #expect(h.store.load() == SignInPresence.none)
        #expect(h.backend.calls.last == "signOut")
    }

    @Test func deleteWithAWrongCodeNeverReachesTheServer() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        let manager = h.manager()
        await #expect(throws: AccountError.provider(code: "form_code_incorrect", message: nil)) {
            try await manager.deleteAccount(code: "000000")
        }
        #expect(h.http.requests.isEmpty)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func deleteReportsSuccessOnlyOn200() async throws {
        for status in [201, 204, 401, 403, 500, 503] {
            let h = Harness(presence: Harness.aliceSignedIn)
            h.backend.userAtStart = Harness.alice
            h.http.status = status
            let manager = h.manager()
            await #expect(throws: AccountError.server(status: status)) { try await manager.deleteAccount(code: "123456") }
            #expect(manager.status == .signedIn(email: "alice@example.com"))
        }
    }

    @Test func delete502MeansDataGoneAccountPendingAndStaysSignedIn() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.status = 502
        let manager = h.manager()
        #expect(try await manager.deleteAccount(code: "123456") == .dataDeletedAccountPending)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func delete410MeansAlreadyDeletedAndSignsOutHere() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.status = 410
        let manager = h.manager()
        #expect(try await manager.deleteAccount(code: "123456") == .alreadyDeleted)
        #expect(manager.status == .signedOut)
    }

    @Test func deleteOfflineChangesNothing() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.error = URLError(.notConnectedToInternet)
        let manager = h.manager()
        await #expect(throws: AccountError.unreachable) { try await manager.deleteAccount(code: "123456") }
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func deleteWithALostSessionAsksToSignInAgain() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAfterRefresh = .some(nil)
        let manager = h.manager()
        await #expect(throws: AccountError.sessionLost) { try await manager.sendDeletionCode() }
    }
}

@MainActor
@Suite struct AccountDeletionTests {
    @Test func sendsACodeThenDeletes() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        let manager = h.manager()
        let deletion = try #require(manager.makeDeletion())
        #expect(deletion.email == "alice@example.com")
        await deletion.sendCode()
        #expect(deletion.phase == .enterCode)
        await deletion.delete()
        #expect(deletion.errorMessage == "Enter the code from the email.")
        deletion.code = "000000"
        await deletion.delete()
        #expect(deletion.phase == .enterCode)
        #expect(deletion.errorMessage == "That code isn't right. Check it and try again.")
        deletion.code = "123456"
        await deletion.delete()
        #expect(deletion.phase == .finished(.deleted))
        #expect(manager.status == .signedOut)
    }

    @Test func a502IsNotReportedAsSuccess() async throws {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAtStart = Harness.alice
        h.http.status = 502
        let deletion = try #require(h.manager().makeDeletion())
        await deletion.sendCode()
        deletion.code = "123456"
        await deletion.delete()
        #expect(deletion.phase == .finished(.dataDeletedAccountPending))
        #expect(deletion.resultMessage?.contains("isn't yet") == true)
    }

    @Test func noDeletionWithoutAnAccount() {
        #expect(Harness(presence: .choseSignOut).manager().makeDeletion() == nil)
    }

    @Test func launchRunsOnce() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAfterRefresh = .some(Harness.alice)
        let manager = h.manager()
        manager.launch()
        manager.launch()
        for _ in 0..<20 { await Task.yield() }
        #expect(h.backend.calls.filter { $0 == "refresh" }.count == 1)
    }
}
