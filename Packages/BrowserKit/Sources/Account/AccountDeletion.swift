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
    /// The code was used and then deleting failed (the network dropped, say). Clerk won't take a used code,
    /// so Delete waits for a new one.
    public private(set) var needsNewCode = false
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
            needsNewCode = false
            phase = .enterCode
        } catch {
            errorMessage = error.message
            phase = .enterCode
        }
    }

    /// Checks the code and deletes the account.
    public func delete() async {
        guard phase == .enterCode else { return }
        guard !needsNewCode else {
            errorMessage = String(localized: "Send a new code to try again.")
            return
        }
        let typed = code.filter { !$0.isWhitespace }
        guard !typed.isEmpty else {
            errorMessage = String(localized: "Enter the code from the email.")
            return
        }
        errorMessage = nil
        phase = .deleting
        do {
            phase = .finished(try await manager.deleteAccount(code: typed))
        } catch {
            if case .provider = error {
                // Clerk refused the code (wrong, expired): it can be typed again or a new one sent.
                errorMessage = error.message
            } else {
                // The code may have been used before this failed, and Clerk won't take it twice.
                needsNewCode = true
                code = ""
                errorMessage = String(localized: "\(error.message) Send a new code to try again.")
            }
            phase = .enterCode
        }
    }

    /// What to tell the person when it's finished.
    public var resultMessage: String? {
        guard case .finished(let outcome) = phase else { return nil }
        return switch outcome {
        case .deleted:
            String(localized: "Your account has been deleted. Your current tabs remain on this \(ThisDevice.name).")
        case .dataDeletedAccountPending:
            String(localized: "Your synced data is deleted. We're still closing the account itself, which finishes on its own.")
        }
    }
}
