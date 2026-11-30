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
        case .signedIn: "signed in"
        }
        lines.append("remembered on this device: \(presence)")

        guard let backend = manager.startedBackend() else { return lines.joined(separator: "\n") }
        if let had = manager.hadSessionAtStart {
            lines.append("Clerk session from the device copy at start, before any request: \(had ? "yes" : "no")")
        }
        do {
            try await backend.refresh()
            lines.append("Clerk's server: reached; session \(backend.currentUser != nil ? "present" : "absent")")
        } catch {
            let failure = AccountBackendError.from(error)
            lines.append("Clerk's server: " + (failure == .unreachable ? "unreachable (offline?)" : "refresh failed (\(failure.code ?? "no code"))"))
        }
        if manager.presence.hasAccount, manager.hadSessionAtStart == false, backend.currentUser == nil {
            lines.append("verdict: the session did NOT survive (the device says signed in, Clerk has no session)")
        } else if manager.presence.hasAccount, manager.hadSessionAtStart == true {
            lines.append("verdict: the session survived the relaunch")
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
