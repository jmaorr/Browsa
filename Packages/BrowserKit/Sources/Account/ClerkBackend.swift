import Foundation
import ClerkKit

/// `AccountBackend` on clerk-ios (ClerkKit). The only file in Browsa that imports Clerk.
///
/// Clerk is configured in `start()`, not before: in clerk-ios 1.x reading `Clerk.shared` before
/// `Clerk.configure` stops a debug build, and configuring starts network work. So a signed-out Browsa never
/// makes this object, and once made it keeps the instance `configure` returned instead of `Clerk.shared`.
///
/// Telemetry is off, the update-required screen is off (it belongs to ClerkKitUI, which Browsa doesn't use),
/// and Clerk logs errors only. Nothing here logs a token.
@MainActor
public final class ClerkBackend: AccountBackend {
    private let publishableKey: String
    private var clerk: Clerk?
    private var signIn: SignIn?
    private var signUp: SignUp?

    public init(publishableKey: String) {
        self.publishableKey = publishableKey
    }

    /// The configured Clerk instance, for anything that needs Clerk itself (nil until `start()`).
    public var instance: Clerk? { clerk }

    public func start() {
        guard clerk == nil else { return }
        clerk = Clerk.configure(publishableKey: publishableKey, options: .init(
            logLevel: .error,
            telemetryEnabled: false,
            updateRequiredViewEnabled: false
        ))
    }

    private func started() throws -> Clerk {
        guard let clerk else { throw AccountBackendError.other("Clerk is not started") }
        return clerk
    }

    public func refresh() async throws {
        try await run { _ = try await self.started().refreshClient() }
    }

    public var currentUser: AccountUser? {
        guard let user = clerk?.user else { return nil }
        return AccountUser(
            id: user.id,
            emails: user.emailAddresses.map { .init(id: $0.id, address: $0.emailAddress) },
            primaryEmailID: user.primaryEmailAddressId
        )
    }

    // MARK: Sign-in

    public func createSignIn(email: String) async throws {
        signIn = nil
        signIn = try await run { try await self.started().auth.signIn(email) }
    }

    public func sendSignInCode() async throws {
        guard let current = signIn else { throw AccountBackendError.other("No sign-in in progress") }
        signIn = try await run { try await current.sendEmailCode() }
    }

    public func verifySignInCode(_ code: String) async throws -> Bool {
        guard let current = signIn else { throw AccountBackendError.other("No sign-in in progress") }
        let result = try await run { try await current.verifyCode(code) }
        signIn = result
        return result.status == .complete
    }

    // MARK: Sign-up

    public func createSignUp(email: String) async throws {
        signUp = nil
        signUp = try await run { try await self.started().auth.signUp(emailAddress: email) }
    }

    public func sendSignUpCode() async throws {
        guard let current = signUp else { throw AccountBackendError.other("No sign-up in progress") }
        signUp = try await run { try await current.sendEmailCode() }
    }

    public func verifySignUpCode(_ code: String) async throws -> Bool {
        guard let current = signUp else { throw AccountBackendError.other("No sign-up in progress") }
        let result = try await run { try await current.verifyEmailCode(code) }
        signUp = result
        // Names aren't required, so a verified email completes the sign-up. A created session counts too.
        return result.status == .complete || result.createdSessionId != nil
    }

    // MARK: Session

    public func sessionToken(minimumLifetime: TimeInterval, bypassCache: Bool) async throws -> String? {
        guard let session = try started().session else { return nil }
        return try await run {
            try await session.getToken(.init(expirationBuffer: minimumLifetime, skipCache: bypassCache))
        }
    }

    public func signOut() async throws {
        try await run { try await self.started().auth.signOut() }
        signIn = nil
        signUp = nil
    }

    public func startReverification(emailAddressID: String) async throws {
        guard let session = try started().session else { throw AccountBackendError.api(code: "session_missing", message: nil) }
        try await run {
            _ = try await session.startVerification(level: .firstFactor)
            _ = try await session.sendEmailCode(emailAddressId: emailAddressID)
        }
    }

    public func completeReverification(code: String) async throws -> Bool {
        guard let session = try started().session else { throw AccountBackendError.api(code: "session_missing", message: nil) }
        let result = try await run { try await session.verifyWithEmailCode(code: code) }
        return result.status == .complete
    }

    /// Runs a Clerk call and turns its errors into `AccountBackendError`.
    private func run<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as ClerkAPIError {
            throw AccountBackendError.api(code: error.code, message: error.longMessage ?? error.message)
        } catch {
            throw AccountBackendError.from(error, unwrap: { ($0 as? any ClerkError)?.underlyingError })
        }
    }
}
