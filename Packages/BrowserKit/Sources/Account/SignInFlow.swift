import Foundation
import Observation

/// The sign-in form's logic, shared by the Mac and iOS views: enter an email address, get a code, enter the
/// code, done. A new address becomes a new account in the same flow.
///
/// Ported from Writa's `AuthFlowManager`, with its rules:
/// - Sign-in first. Fall back to sign-up only when Clerk says no account uses the address
///   (`form_identifier_not_found`). Any other error is shown, in plain words.
/// - If Clerk says a session already exists (`session_exists`), carry on only when the typed address belongs
///   to that session's user; otherwise say who is already signed in on this device.
@MainActor
@Observable
public final class SignInFlow {
    public enum Step: Equatable, Sendable {
        case email
        case code
        case done
    }

    /// How long before "Send a new code" works again.
    public static let resendDelay: TimeInterval = 30

    public var email = ""
    public var code = ""
    public private(set) var step: Step = .email
    /// A request is running; disable the buttons.
    public private(set) var isWorking = false
    /// What went wrong, in plain words. Cleared by the next action.
    public private(set) var errorMessage: String?
    /// A note that isn't an error ("A new code is on its way.").
    public private(set) var notice: String?
    /// The code went to an address with no account yet; verifying it makes the account.
    public private(set) var isNewAccount = false
    /// When a new code can be sent.
    public private(set) var resendAvailableAt: Date?

    @ObservationIgnored private let manager: AccountManager
    @ObservationIgnored private let now: @MainActor () -> Date
    /// The address the code went to, as sent.
    @ObservationIgnored private var sentTo = ""

    init(manager: AccountManager, now: @escaping @MainActor () -> Date = { Date() }) {
        self.manager = manager
        self.now = now
    }

    /// True when the typed text could be an email address.
    public var emailLooksValid: Bool {
        let address = AccountUser.normalise(email)
        guard let at = address.firstIndex(of: "@"), address.filter({ $0 == "@" }).count == 1 else { return false }
        let domain = address[address.index(after: at)...]
        return at != address.startIndex && domain.contains(".") && !domain.hasSuffix(".") && !address.contains(" ")
    }

    public func canResend(at date: Date) -> Bool {
        guard step == .code, !isWorking else { return false }
        return resendAvailableAt.map { date >= $0 } ?? true
    }

    // MARK: Steps

    /// Sends a code to `email`: sign-in for an existing account, sign-up for a new address.
    public func sendCode() async {
        guard !isWorking else { return }
        errorMessage = nil
        notice = nil
        guard emailLooksValid else {
            errorMessage = String(localized: "Enter your email address.")
            return
        }
        let address = AccountUser.normalise(email)
        isWorking = true
        defer { isWorking = false }

        guard let backend = await manager.prepareForSignIn() else {
            errorMessage = AccountError.unavailable.message
            return
        }
        do {
            try await backend.createSignIn(email: address)
        } catch {
            let failure = AccountBackendError.from(error)
            switch failure.code {
            case "session_exists":
                await continueExistingSession(backend, address: address)
                return
            case "form_identifier_not_found":
                await startSignUp(backend, address: address)
                return
            default:
                errorMessage = AccountError.from(failure).message
                return
            }
        }
        do {
            try await backend.sendSignInCode()
            codeSent(to: address, newAccount: false)
        } catch {
            errorMessage = AccountError.from(.from(error)).message
        }
    }

    private func startSignUp(_ backend: any AccountBackend, address: String) async {
        do {
            try await backend.createSignUp(email: address)
            try await backend.sendSignUpCode()
            codeSent(to: address, newAccount: true)
        } catch {
            errorMessage = AccountError.from(.from(error)).message
        }
    }

    private func continueExistingSession(_ backend: any AccountBackend, address: String) async {
        if let user = backend.currentUser, user.owns(address) {
            if await manager.didSignIn() {
                step = .done
            } else {
                errorMessage = AccountError.failed.message
            }
        } else if let other = backend.currentUser?.primaryEmail?.address {
            errorMessage = String(localized: "Browsa is already signed in as \(other) on this \(ThisDevice.name).")
        } else {
            errorMessage = AccountError.wording(code: "session_exists", message: nil)
        }
    }

    private func codeSent(to address: String, newAccount: Bool) {
        sentTo = address
        isNewAccount = newAccount
        code = ""
        step = .code
        resendAvailableAt = now().addingTimeInterval(Self.resendDelay)
    }

    /// Checks the code. On success the device has the account and `step` is `.done`.
    public func verify() async {
        guard !isWorking, step == .code else { return }
        errorMessage = nil
        notice = nil
        let typed = code.filter { !$0.isWhitespace }
        guard !typed.isEmpty else {
            errorMessage = String(localized: "Enter the code from the email.")
            return
        }
        guard let backend = manager.backend else {
            errorMessage = AccountError.failed.message
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let finished = isNewAccount ? try await backend.verifySignUpCode(typed) : try await backend.verifySignInCode(typed)
            guard finished else {
                errorMessage = String(localized: "Signing in couldn't be finished. Start again with your email address.")
                return
            }
            if await manager.didSignIn() {
                step = .done
            } else {
                errorMessage = AccountError.failed.message
            }
        } catch {
            errorMessage = AccountError.from(.from(error)).message
        }
    }

    /// Sends a new code to the same address, for the same sign-in or sign-up.
    public func resendCode() async {
        guard canResend(at: now()), let backend = manager.backend else { return }
        errorMessage = nil
        notice = nil
        isWorking = true
        defer { isWorking = false }
        do {
            if isNewAccount { try await backend.sendSignUpCode() } else { try await backend.sendSignInCode() }
            code = ""
            resendAvailableAt = now().addingTimeInterval(Self.resendDelay)
            notice = String(localized: "A new code is on its way to \(sentTo).")
        } catch {
            errorMessage = AccountError.from(.from(error)).message
        }
    }

    /// Back to the email step, keeping what was typed.
    public func useDifferentEmail() {
        guard !isWorking else { return }
        step = .email
        code = ""
        errorMessage = nil
        notice = nil
        isNewAccount = false
        resendAvailableAt = nil
    }
}
