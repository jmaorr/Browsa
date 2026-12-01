import Foundation
import Testing
@testable import Account

@MainActor
@Suite struct SignInFlowTests {
    final class Clock { var now = Date(timeIntervalSince1970: 1_000_000) }

    private func flow(_ h: Harness, clock: Clock = Clock()) -> (SignInFlow, AccountManager) {
        let manager = h.manager()
        return (SignInFlow(manager: manager, now: { clock.now }), manager)
    }

    @Test func openingTheFormStartsClerk() async {
        let h = Harness()
        let (flow, _) = flow(h)
        #expect(h.made.value == 0) // Making the form object alone does nothing.
        flow.email = "alice@example.com"
        h.backend.knownEmails = ["alice@example.com"]
        await flow.sendCode()
        #expect(h.made.value == 1)
        #expect(h.backend.calls.first == "start")
    }

    @Test func existingAccountSignsIn() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        let (flow, manager) = flow(h)
        flow.email = "  Alice@Example.com "
        await flow.sendCode()
        #expect(flow.step == .code)
        #expect(!flow.isNewAccount)
        #expect(h.backend.calls == ["start", "refresh", "createSignIn:alice@example.com", "sendSignInCode"])
        flow.code = "123 456"
        await flow.verify()
        #expect(flow.step == .done)
        #expect(flow.errorMessage == nil)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
        #expect(h.store.load() == .signedIn(userID: "user_alice@example.com", email: "alice@example.com"))
    }

    @Test func newAddressFallsBackToSignUpOnlyOnIdentifierNotFound() async {
        let h = Harness()
        let (flow, manager) = flow(h)
        flow.email = "new@example.com"
        await flow.sendCode()
        #expect(flow.step == .code)
        #expect(flow.isNewAccount)
        #expect(h.backend.calls.suffix(3) == ["createSignIn:new@example.com", "createSignUp:new@example.com", "sendSignUpCode"])
        flow.code = "123456"
        await flow.verify()
        #expect(h.backend.calls.last == "verifySignUpCode:123456")
        #expect(flow.step == .done)
        #expect(manager.status == .signedIn(email: "new@example.com"))
    }

    @Test(arguments: [
        AccountBackendError.api(code: "too_many_requests", message: nil),
        .api(code: "form_param_format_invalid", message: nil),
        .api(code: "something_new", message: "Clerk's own words."),
        .unreachable,
        .other("x"),
    ])
    func otherSignInErrorsAreShownNotTurnedIntoSignUp(_ error: AccountBackendError) async {
        let h = Harness()
        h.backend.createSignInError = error
        let (flow, _) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        #expect(flow.step == .email)
        #expect(!h.backend.calls.contains { $0.hasPrefix("createSignUp") })
        #expect(flow.errorMessage == AccountError.from(error).message)
        #expect(flow.errorMessage?.isEmpty == false)
    }

    @Test func errorWordingIsPlain() {
        #expect(AccountError.from(.api(code: "too_many_requests", message: nil)).message == "Too many tries. Wait a minute and try again.")
        #expect(AccountError.from(.api(code: "something_new", message: "Clerk's own words.")).message == "Clerk's own words.")
        #expect(AccountError.from(.unreachable).message.contains("couldn't reach"))
    }

    @Test func sendingTheCodeCanFailToo() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        h.backend.sendCodeError = .api(code: "too_many_requests", message: nil)
        let (flow, _) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        #expect(flow.step == .email)
        #expect(flow.errorMessage == "Too many tries. Wait a minute and try again.")
        #expect(!h.backend.calls.contains { $0.hasPrefix("createSignUp") })
    }

    @Test func signUpErrorsAreShown() async {
        let h = Harness()
        h.backend.createSignUpError = .api(code: "form_identifier_exists", message: nil)
        let (flow, _) = flow(h)
        flow.email = "new@example.com"
        await flow.sendCode()
        #expect(flow.step == .email)
        #expect(flow.errorMessage == "An account already uses this email address. Try signing in.")
    }

    @Test func notAnEmailAddressNeverReachesClerk() async {
        let h = Harness()
        let (flow, _) = flow(h)
        for text in ["", "alice", "alice@", "@example.com", "alice@example", "a b@example.com", "a@@example.com"] {
            flow.email = text
            await flow.sendCode()
            #expect(flow.errorMessage == "Enter your email address.", "\(text)")
        }
        #expect(h.made.value == 0)
    }

    @Test func sessionExistsForTheSameEmailContinues() async {
        let h = Harness()
        // Clerk holds Alice's session, but signing it out couldn't happen (the leftover sign-out failed).
        h.backend.userAtStart = Harness.alice
        h.backend.signOutError = .other("x")
        h.backend.createSignInError = .api(code: "session_exists", message: nil)
        let (flow, manager) = flow(h)
        flow.email = "ALICE@example.com"
        await flow.sendCode()
        #expect(flow.step == .done)
        #expect(flow.errorMessage == nil)
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }

    @Test func sessionExistsForAnotherEmailSaysWhoIsSignedIn() async {
        let h = Harness()
        h.backend.userAtStart = Harness.bob
        h.backend.signOutError = .other("x")
        h.backend.createSignInError = .api(code: "session_exists", message: nil)
        let (flow, manager) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        #expect(flow.step == .email)
        #expect(flow.errorMessage == "Browsa is already signed in as bob@example.com on this device.")
        #expect(manager.status == .signedOut)
        #expect(!h.backend.calls.contains { $0.hasPrefix("createSignUp") })
    }

    @Test func aLeftoverSessionIsSignedOutBeforeSigningIn() async {
        let h = Harness(presence: .choseSignOut)
        h.backend.userAtStart = Harness.bob
        h.backend.knownEmails = ["alice@example.com"]
        let (flow, _) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        #expect(h.backend.calls.prefix(3) == ["start", "refresh", "signOut"])
        #expect(flow.step == .code)
    }

    @Test func aWrongCodeIsShownAndCanBeTriedAgain() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        let (flow, manager) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        flow.code = "999999"
        await flow.verify()
        #expect(flow.step == .code)
        #expect(flow.errorMessage == "That code isn't right. Check it and try again.")
        #expect(manager.status == .signedOut)
        flow.code = "123456"
        await flow.verify()
        #expect(flow.step == .done)
    }

    @Test func anEmptyCodeIsNotSent() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        let (flow, _) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        flow.code = "  "
        await flow.verify()
        #expect(flow.errorMessage == "Enter the code from the email.")
        #expect(!h.backend.calls.contains { $0.hasPrefix("verify") })
    }

    @Test func resendWaitsThenSendsAgainForTheSameAttempt() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        let clock = Clock()
        let (flow, _) = flow(h, clock: clock)
        flow.email = "alice@example.com"
        await flow.sendCode()
        #expect(!flow.canResend(at: clock.now))
        await flow.resendCode()
        #expect(h.backend.calls.filter { $0 == "sendSignInCode" }.count == 1)

        clock.now += SignInFlow.resendDelay
        #expect(flow.canResend(at: clock.now))
        flow.code = "12"
        await flow.resendCode()
        #expect(h.backend.calls.filter { $0 == "sendSignInCode" }.count == 2)
        #expect(!h.backend.calls.contains { $0.hasPrefix("createSignIn") && $0 != "createSignIn:alice@example.com" })
        #expect(flow.code.isEmpty)
        #expect(flow.notice == "A new code is on its way to alice@example.com.")
        #expect(!flow.canResend(at: clock.now))
    }

    @Test func resendForANewAccountResendsTheSignUpCode() async {
        let h = Harness()
        let clock = Clock()
        let (flow, _) = flow(h, clock: clock)
        flow.email = "new@example.com"
        await flow.sendCode()
        clock.now += 60
        await flow.resendCode()
        #expect(h.backend.calls.filter { $0 == "sendSignUpCode" }.count == 2)
    }

    @Test func useDifferentEmailGoesBack() async {
        let h = Harness()
        h.backend.knownEmails = ["alice@example.com"]
        let (flow, _) = flow(h)
        flow.email = "alice@example.com"
        await flow.sendCode()
        flow.useDifferentEmail()
        #expect(flow.step == .email)
        #expect(flow.email == "alice@example.com")
        #expect(!flow.isNewAccount)
    }

    @Test func signingInAgainAfterALostSessionClearsIt() async {
        let h = Harness(presence: Harness.aliceSignedIn)
        h.backend.userAfterRefresh = .some(nil)
        h.backend.knownEmails = ["alice@example.com"]
        h.backend.userForEmail = { _ in Harness.alice }
        let (flow, manager) = flow(h)
        await manager.connect()
        #expect(manager.status == .sessionLost(email: "alice@example.com"))
        h.backend.userAfterRefresh = nil
        flow.email = "alice@example.com"
        await flow.sendCode()
        flow.code = "123456"
        await flow.verify()
        #expect(manager.status == .signedIn(email: "alice@example.com"))
    }
}
