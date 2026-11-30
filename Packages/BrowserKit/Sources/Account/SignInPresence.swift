import Foundation

/// Whether this device has a Browsa account, as remembered on the device.
///
/// The app decides "signed in" from this, never from Clerk's state at that moment: Clerk may not have loaded
/// yet, may be unreachable (an offline launch), or may have lost the session. None of those sign anyone out.
/// Holds no secret, so UserDefaults is enough.
public enum SignInPresence: Codable, Equatable, Sendable {
    /// Never signed in here, or the account was deleted.
    case none
    /// Signed in as this Clerk user. Stays set when the session ends on its own (expired or revoked), so the
    /// app can say the sign-in ended rather than that the person signed out.
    case signedIn(userID: String, email: String)
    /// The person pressed Sign Out. Everything on the device stays.
    case choseSignOut

    /// True when this device has an account (signed in, whatever Clerk says right now).
    public var hasAccount: Bool {
        if case .signedIn = self { return true }
        return false
    }

    public var email: String? {
        if case .signedIn(_, let email) = self { return email }
        return nil
    }

    public var userID: String? {
        if case .signedIn(let id, _) = self { return id }
        return nil
    }
}

/// Reads and writes `SignInPresence` in a UserDefaults domain.
/// UserDefaults is documented as thread-safe, hence `@unchecked`.
public struct SignInPresenceStore: @unchecked Sendable {
    public static let defaultsKey = "account.signInPresence"

    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = SignInPresenceStore.defaultsKey) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> SignInPresence {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(SignInPresence.self, from: data) else { return .none }
        return value
    }

    public func save(_ presence: SignInPresence) {
        if let data = try? JSONEncoder().encode(presence) { defaults.set(data, forKey: key) }
    }
}
