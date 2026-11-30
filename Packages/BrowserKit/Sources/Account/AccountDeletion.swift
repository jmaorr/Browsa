import Foundation
import Observation

/// The delete-account sheet's logic, shared by the Mac and iOS views. The app shows its own confirmation
/// first (naming what goes); this then re-checks it's really the account's owner with a fresh email code, and
/// asks the sync server to delete everything (`AccountManager.deleteAccount`).
@MainActor
@Observable
public final class AccountDeletion {
    public enum Phase: Equatable, Sendable {
        /// Sending the code (or about to).
        case sendingCode
        /// Waiting for the person to type the code.
        case enterCode
        /// Checking the code and deleting.
        case deleting
        /// Finished, one way or the other. `deleted` is the only success.
        case finished(AccountManager.DeletionOutcome)
    }

    public var code = ""
    public private(set) var phase: Phase = .sendingCode
    public private(set) var errorMessage: String?
    /// Where the code goes.
    public let email: String?

    @ObservationIgnored private let manager: AccountManager

    init(manager: AccountManager) {
        self.manager = manager
        self.email = manager.deletionEmail
    }

    /// Sends a fresh code. Call when the sheet appears, and again to send a new one.
    public func sendCode() async {
        guard phase != .deleting else { return }
        phase = .sendingCode
        errorMessage = nil
        code = ""
        do {
            try await manager.sendDeletionCode()
            phase = .enterCode
        } catch {
            errorMessage = error.message
            phase = .enterCode
        }
    }

    /// Checks the code and deletes the account.
    public func delete() async {
        guard phase == .enterCode else { return }
        let typed = code.filter { !$0.isWhitespace }
        guard !typed.isEmpty else {
            errorMessage = "Enter the code from the email."
            return
        }
        errorMessage = nil
        phase = .deleting
        do {
            phase = .finished(try await manager.deleteAccount(code: typed))
        } catch {
            errorMessage = error.message
            phase = .enterCode
        }
    }

    /// What to tell the person when it's finished.
    public var resultMessage: String? {
        guard case .finished(let outcome) = phase else { return nil }
        return switch outcome {
        case .deleted:
            "Your account and everything Browsa's server stored for it are deleted. What's on this device stays."
        case .dataDeletedAccountPending:
            "Everything Browsa's server stored for your account is deleted, but the account itself isn't yet. The server keeps trying by itself. You can also try again now."
        case .alreadyDeleted:
            "This account had already been deleted. This device is now signed out; what's on it stays."
        }
    }
}
