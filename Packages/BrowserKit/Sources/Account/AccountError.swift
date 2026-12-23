import Foundation

/// What went wrong with an account action, in terms the app can act on and show.
public enum AccountError: Error, Equatable, Sendable {
    /// This build has no account configuration (Release, until Clerk's production instance exists).
    case unavailable
    /// This device has no account.
    case notSignedIn
    /// The sign-in ended on its own (expired or revoked). The person has to sign in again. Never thrown when
    /// the provider simply couldn't be reached.
    case sessionLost
    /// The sign-in provider or the sync server could not be reached. Nothing was changed.
    case unreachable
    /// The provider refused, with its error code.
    case provider(code: String, message: String?)
    /// The sync server answered with this HTTP status.
    case server(status: Int)
    /// Something else failed; nothing was changed.
    case failed

    /// A sentence for the person, in plain words.
    public var message: String {
        switch self {
        case .unavailable: String(localized: "Sync isn't available in this version of Browsa.")
        case .notSignedIn: String(localized: "You're not signed in.")
        case .sessionLost: String(localized: "You've been signed out. Sign in again to pick it back up.")
        case .unreachable: String(localized: "Browsa couldn't reach the server. Check your connection and try again.")
        case .provider(let code, let message): AccountError.wording(code: code, message: message)
        case .server(let status): String(localized: "The sync server couldn't do that (error \(String(status))). Nothing was changed. Try again later.")
        case .failed: String(localized: "Something went wrong. Try again.")
        }
    }

    static func from(_ error: AccountBackendError) -> AccountError {
        switch error {
        case .api(let code, let message): .provider(code: code, message: message)
        case .unreachable: .unreachable
        case .other: .failed
        }
    }

    /// Plain wording for Clerk's error codes. Unknown codes use Clerk's own sentence, which is written for
    /// people, or a general one.
    static func wording(code: String, message: String?) -> String {
        switch code {
        case "form_code_incorrect":
            String(localized: "That code isn't right. Check it and try again.")
        case "verification_expired":
            String(localized: "That code has expired. Send a new one.")
        case "verification_failed", "too_many_attempts":
            String(localized: "Too many wrong codes. Send a new one.")
        case "form_identifier_not_found":
            String(localized: "No account uses this email address.")
        case "form_identifier_exists":
            String(localized: "An account already uses this email address. Try signing in.")
        case "form_param_format_invalid", "form_param_nil", "form_identifier_invalid", "form_email_address_invalid":
            String(localized: "That doesn't look like an email address.")
        case "too_many_requests", "rate_limit_exceeded":
            String(localized: "Too many tries. Wait a minute and try again.")
        case "session_exists":
            String(localized: "Browsa is already signed in on this \(ThisDevice.name).")
        case "strategy_for_user_invalid", "not_allowed_access":
            String(localized: "This email address can't be used to sign in to Browsa.")
        default:
            if let message, !message.isEmpty { message } else { String(localized: "Something went wrong. Try again.") }
        }
    }
}
