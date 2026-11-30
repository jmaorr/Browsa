import Foundation

/// What Browsa needs from its sign-in provider (Clerk), in Browsa's words. `ClerkBackend` is the real one;
/// tests use a fake. Keeping Clerk behind this keeps every rule in `AccountManager` and `SignInFlow` testable,
/// and means only one file imports Clerk.
///
/// Every method may throw `AccountBackendError`; anything else is treated as `.other`.
@MainActor
public protocol AccountBackend: AnyObject {
    /// Configures the provider and takes up any session it kept on the device (Clerk's keychain). No network
    /// wait: this returns at once. Called at most once per process, and only when the device has an account
    /// or the sign-in form opens.
    func start()

    /// Fetches the provider's current state from the network. Throws `.unreachable` when offline.
    func refresh() async throws

    /// The signed-in user right now, or nil. After `start()` this can come from the copy kept on the device.
    var currentUser: AccountUser? { get }

    // Sign-in: create the attempt for an email address, then send it a code, then verify the code.
    // Creating fails with `api(code: "form_identifier_not_found")` when no account uses that address.
    func createSignIn(email: String) async throws
    func sendSignInCode() async throws
    /// True when the sign-in finished and there is a session.
    func verifySignInCode(_ code: String) async throws -> Bool

    // Sign-up, for an address with no account yet.
    func createSignUp(email: String) async throws
    func sendSignUpCode() async throws
    /// True when the sign-up finished and there is a session.
    func verifySignUpCode(_ code: String) async throws -> Bool

    /// A session token for the current session, or nil when there is no session. `minimumLifetime` asks for
    /// one that is valid for at least that many seconds; `bypassCache` asks the provider's server for a new
    /// one. The caller never keeps it.
    func sessionToken(minimumLifetime: TimeInterval, bypassCache: Bool) async throws -> String?

    /// Ends the session on the provider and on the device.
    func signOut() async throws

    /// Re-verification of the signed-in person before something drastic: sends a fresh code to the email
    /// address with this id (one of `currentUser.emails`).
    func startReverification(emailAddressID: String) async throws
    /// True when the code was right and the session is freshly verified.
    func completeReverification(code: String) async throws -> Bool
}

/// The signed-in user, as far as Browsa cares.
public struct AccountUser: Equatable, Sendable {
    public struct Email: Equatable, Sendable {
        public var id: String
        public var address: String
        public init(id: String, address: String) { self.id = id; self.address = address }
    }

    public var id: String
    public var emails: [Email]
    public var primaryEmailID: String?

    public init(id: String, emails: [Email], primaryEmailID: String?) {
        self.id = id
        self.emails = emails
        self.primaryEmailID = primaryEmailID
    }

    public var primaryEmail: Email? { emails.first { $0.id == primaryEmailID } ?? emails.first }

    /// Whether this user owns the address, ignoring case and surrounding spaces.
    public func owns(_ address: String) -> Bool {
        let typed = AccountUser.normalise(address)
        return emails.contains { AccountUser.normalise($0.address) == typed }
    }

    static func normalise(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Errors from an `AccountBackend`.
public enum AccountBackendError: Error, Equatable, Sendable {
    /// The provider answered with an error code (Clerk's `code`, such as `form_identifier_not_found`), and a
    /// message meant for people, if it gave one.
    case api(code: String, message: String?)
    /// The provider could not be reached: offline, timed out, or its host not found.
    case unreachable
    /// Anything else.
    case other(String)

    public var code: String? {
        if case .api(let code, _) = self { return code }
        return nil
    }

    /// Any error, as one of these. `unwrap` gives the error a wrapper carries (Clerk wraps some network
    /// failures in its own types), so a network failure inside one still reads as `.unreachable`.
    public static func from(_ error: any Error, unwrap: (any Error) -> (any Error)? = { _ in nil }) -> AccountBackendError {
        from(error, unwrap: unwrap, depth: 0)
    }

    private static func from(_ error: any Error, unwrap: (any Error) -> (any Error)?, depth: Int) -> AccountBackendError {
        if let error = error as? AccountBackendError { return error }
        if let error = error as? URLError { return isNetwork(error.code) ? .unreachable : .other("URLError") }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return isNetwork(URLError.Code(rawValue: ns.code)) ? .unreachable : .other("URLError")
        }
        if depth < 5, let inner = unwrap(error) ?? (ns.userInfo[NSUnderlyingErrorKey] as? any Error) {
            return from(inner, unwrap: unwrap, depth: depth + 1)
        }
        return .other(String(describing: type(of: error)))
    }

    static func isNetwork(_ code: URLError.Code) -> Bool {
        [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost, .cannotConnectToHost,
         .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed, .callIsActive, .secureConnectionFailed]
            .contains(code)
    }
}
