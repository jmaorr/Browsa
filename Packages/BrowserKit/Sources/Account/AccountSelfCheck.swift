import Foundation

/// The readable claims of a session token (a JWT), for diagnostics. Keeps no part of the token itself, its
/// signature or the user id: only the issuer, the authorised party, times, and the length of `sub`.
public struct TokenClaims: Equatable, Sendable {
    public var issuer: String?
    /// `azp`: the authorised party. Nil when the token has none.
    public var authorizedParty: String?
    public var expiresAt: Date?
    public var issuedAt: Date?
    /// The length of `sub` (the Clerk user id), not the id.
    public var subjectLength: Int?
    /// `fva`, Clerk's factor verification age in minutes ([first factor, second factor]), when present.
    public var factorVerificationAge: [Int]?

    /// Nil when the text isn't a JWT with a JSON payload. The signature isn't checked: this is for reading
    /// claims, not for trusting them.
    public init?(token: String) {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let payload = Self.base64URLDecode(String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return nil }
        issuer = json["iss"] as? String
        authorizedParty = json["azp"] as? String
        expiresAt = (json["exp"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        issuedAt = (json["iat"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        subjectLength = (json["sub"] as? String)?.count
        factorVerificationAge = (json["fva"] as? [NSNumber])?.map(\.intValue)
    }

    /// One line per claim, safe to print.
    public var lines: [String] {
        let iso = ISO8601DateFormatter()
        return [
            "issuer: \(issuer ?? "(none)")",
            "azp: " + (authorizedParty.map { "present, \($0)" } ?? "absent"),
            "expires: \(expiresAt.map(iso.string(from:)) ?? "(none)")"
                + (both(expiresAt, issuedAt).map { ", lifetime \(Int($0.timeIntervalSince($1))) s" } ?? ""),
            "sub length: \(subjectLength.map(String.init) ?? "(none)")",
            "fva: \(factorVerificationAge.map { $0.map(String.init).joined(separator: ", ") } ?? "(none)")",
        ]
    }

    static func base64URLDecode(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

private func both(_ a: Date?, _ b: Date?) -> (Date, Date)? {
    guard let a, let b else { return nil }
    return (a, b)
}

/// A debug-only check that answers two open questions (docs/account.md, "Self-check"):
/// does a Clerk session survive a relaunch of this build, and do clerk-ios tokens carry `azp`?
///
/// It reports what the device remembers, whether Clerk had the session from its copy on the device before
/// any network request, what Clerk's server says, and the claims of one session token. It never prints the
/// token, the user id or the email address. The apps run it only in Debug builds, when asked.
@MainActor
public enum AccountSelfCheck {
    public static func run(_ manager: AccountManager) async -> String {
        var lines = ["Browsa account self-check", "bundle: \(Bundle.main.bundleIdentifier ?? "?")"]
        guard let configuration = manager.configuration else {
            lines.append("configuration: none (Sync is not available in this build)")
            return lines.joined(separator: "\n")
        }
        lines.append("Clerk instance: \(configuration.isDevelopmentInstance ? "development" : "production")")
        lines.append("sync server: \(configuration.syncServerURL.host ?? "?")")
        let presence: String = switch manager.presence {
        case .none: "none"
        case .choseSignOut: "chose to sign out"
        case .accountDeleted: "signed out, account deleted from another device"
        case .signedIn: "signed in"
        case .deletionPending: "account deletion finishing"
        }
        lines.append("remembered on this device: \(presence)")
        // Keep the promise that a device without an account never starts Clerk, even here.
        guard manager.presence.hasAccount || manager.presence.isDeletionPending else {
            lines.append("no account on this device, so Clerk was not started")
            return lines.joined(separator: "\n")
        }

        guard let backend = manager.startedBackend() else { return lines.joined(separator: "\n") }
        if let had = manager.hadSessionAtStart {
            lines.append("Clerk session from the device copy at start, before any request: \(had ? "yes" : "no")")
        }
        // The verdict comes from Clerk's server after this relaunch, not from the device copy: if the copy
        // loaded late, the line above could say "no" for a session that survived.
        do {
            try await backend.refresh()
            let present = backend.currentUser != nil
            let matches = backend.currentUser?.id == manager.presence.userID
            lines.append("Clerk's server: reached; session \(present ? "present" : "absent")")
            if manager.presence.hasAccount {
                lines.append(matches
                    ? "verdict: the session survived the relaunch"
                    : "verdict: the session did NOT survive (the device says signed in, Clerk has no session for it)")
            }
        } catch {
            let failure = AccountBackendError.from(error)
            lines.append("Clerk's server: " + (failure == .unreachable
                ? "unreachable, so survival can't tell offline"
                : "refresh failed (\(failure.code ?? "no code"))"))
        }
        do {
            guard let token = try await backend.sessionToken(minimumLifetime: 10, bypassCache: true) else {
                lines.append("token: none (no session)")
                return lines.joined(separator: "\n")
            }
            if let claims = TokenClaims(token: token) {
                lines.append(contentsOf: claims.lines.map { "token \($0)" })
            } else {
                lines.append("token: not a readable JWT")
            }
        } catch {
            lines.append("token: request failed (\(AccountBackendError.from(error).code ?? "no code"))")
        }
        return lines.joined(separator: "\n")
    }
}
