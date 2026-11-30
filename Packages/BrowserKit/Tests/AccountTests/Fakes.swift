import Foundation
@testable import Account

/// A stand-in for Clerk. Records every call, and answers from what the test set up.
@MainActor
final class FakeBackend: AccountBackend {
    /// Every call, in order ("start", "refresh", "createSignIn:a@b.c", …).
    var calls: [String] = []

    /// The user Clerk would have after `start()` (its copy on the device).
    var userAtStart: AccountUser?
    /// The user after the next `refresh()`; nil leaves `currentUser` as it is.
    var userAfterRefresh: AccountUser??
    var refreshError: AccountBackendError?
    var currentUser: AccountUser?

    /// Addresses with an account. Anything else gets `form_identifier_not_found`.
    var knownEmails: Set<String> = []
    var createSignInError: AccountBackendError?
    var sendCodeError: AccountBackendError?
    var createSignUpError: AccountBackendError?
    var correctCode = "123456"
    /// The user a finished sign-in or sign-up makes.
    var userForEmail: (String) -> AccountUser = { AccountUser(id: "user_\($0)", emails: [.init(id: "email_1", address: $0)], primaryEmailID: "email_1") }

    var tokens: [Result<String?, AccountBackendError>] = []
    var signOutError: AccountBackendError?
    var reverificationError: AccountBackendError?

    private var pendingEmail: String?

    func start() {
        calls.append("start")
        currentUser = userAtStart
    }

    func refresh() async throws {
        calls.append("refresh")
        if let refreshError { throw refreshError }
        if let userAfterRefresh { currentUser = userAfterRefresh }
    }

    func createSignIn(email: String) async throws {
        calls.append("createSignIn:\(email)")
        if let createSignInError { throw createSignInError }
        guard knownEmails.contains(email) else { throw AccountBackendError.api(code: "form_identifier_not_found", message: "Couldn't find your account.") }
        pendingEmail = email
    }

    func sendSignInCode() async throws {
        calls.append("sendSignInCode")
        if let sendCodeError { throw sendCodeError }
    }

    func verifySignInCode(_ code: String) async throws -> Bool {
        calls.append("verifySignInCode:\(code)")
        guard code == correctCode else { throw AccountBackendError.api(code: "form_code_incorrect", message: "Incorrect code") }
        currentUser = pendingEmail.map(userForEmail)
        return true
    }

    func createSignUp(email: String) async throws {
        calls.append("createSignUp:\(email)")
        if let createSignUpError { throw createSignUpError }
        pendingEmail = email
    }

    func sendSignUpCode() async throws {
        calls.append("sendSignUpCode")
        if let sendCodeError { throw sendCodeError }
    }

    func verifySignUpCode(_ code: String) async throws -> Bool {
        calls.append("verifySignUpCode:\(code)")
        guard code == correctCode else { throw AccountBackendError.api(code: "form_code_incorrect", message: "Incorrect code") }
        currentUser = pendingEmail.map(userForEmail)
        return true
    }

    func sessionToken(minimumLifetime: TimeInterval, bypassCache: Bool) async throws -> String? {
        calls.append("sessionToken:\(Int(minimumLifetime)):\(bypassCache)")
        guard !tokens.isEmpty else { return currentUser == nil ? nil : "token-\(calls.count)" }
        return try tokens.removeFirst().get()
    }

    func signOut() async throws {
        calls.append("signOut")
        if let signOutError { throw signOutError }
        currentUser = nil
    }

    func startReverification(emailAddressID: String) async throws {
        calls.append("startReverification:\(emailAddressID)")
        if let reverificationError { throw reverificationError }
    }

    func completeReverification(code: String) async throws -> Bool {
        calls.append("completeReverification:\(code)")
        guard code == correctCode else { throw AccountBackendError.api(code: "form_code_incorrect", message: nil) }
        return true
    }
}

/// A stand-in for the sync server's HTTP.
final class FakeHTTP: AccountHTTP, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var status = 200
    var error: (any Error)?

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        if let error { throw error }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(), response)
    }
}

/// A manager over the fakes, with its own UserDefaults domain.
@MainActor
struct Harness {
    let backend = FakeBackend()
    let http = FakeHTTP()
    let defaults: UserDefaults
    let store: SignInPresenceStore
    /// How many times the manager made a backend.
    let made = Counter()
    let configuration = AccountConfiguration(publishableKey: "pk_test_abcdefgh",
                                             syncServerURL: "https://sync.example.com")

    final class Counter { var value = 0 }

    init(presence: SignInPresence = .none) {
        let suite = "AccountTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        store = SignInPresenceStore(defaults: defaults)
        store.save(presence)
    }

    func manager(configured: Bool = true) -> AccountManager {
        let backend = backend
        let made = made
        return AccountManager(configuration: configured ? configuration : nil, store: store, http: http) { _ in
            made.value += 1
            return backend
        }
    }

    static let alice = AccountUser(id: "user_alice", emails: [.init(id: "email_a", address: "alice@example.com")], primaryEmailID: "email_a")
    static let bob = AccountUser(id: "user_bob", emails: [.init(id: "email_b", address: "bob@example.com")], primaryEmailID: "email_b")
    static let aliceSignedIn = SignInPresence.signedIn(userID: "user_alice", email: "alice@example.com")
}
