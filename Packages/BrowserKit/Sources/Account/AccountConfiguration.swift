import Foundation

/// Where the account lives: the Clerk publishable key and Browsa's sync server.
///
/// Both come from the app's Info.plist, which `project.yml` fills from build settings per configuration
/// (`BROWSA_CLERK_PUBLISHABLE_KEY`, `BROWSA_SYNC_SERVER_URL`). Never write them as Swift literals. A build
/// without usable values (Release, until Clerk's production instance exists) has no configuration, and the
/// Settings pane says Sync is not available in this build.
public struct AccountConfiguration: Sendable, Equatable {
    /// Info.plist keys.
    public static let publishableKeyInfoKey = "BrowsaClerkPublishableKey"
    public static let syncServerInfoKey = "BrowsaSyncServerURL"

    /// Clerk's publishable key (`pk_test_…` or `pk_live_…`). Public by design; not a secret.
    public let publishableKey: String
    /// The sync server's base address, for example `https://sync.browsa.app`. The only host that ever
    /// receives a session token.
    public let syncServerURL: URL

    /// Nil when either value is missing, empty or malformed.
    public init?(publishableKey: String?, syncServerURL: String?) {
        guard let key = publishableKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("pk_test_") || key.hasPrefix("pk_live_"), key.count > 8,
              let text = syncServerURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), url.host?.isEmpty == false,
              url.scheme == "https" || (url.scheme == "http" && Self.isLocal(url.host))
        else { return nil }
        self.publishableKey = key
        self.syncServerURL = url
    }

    /// Reads the two Info.plist keys. Pass `Bundle.main.infoDictionary`.
    public init?(infoDictionary: [String: Any]?) {
        self.init(publishableKey: infoDictionary?[Self.publishableKeyInfoKey] as? String,
                  syncServerURL: infoDictionary?[Self.syncServerInfoKey] as? String)
    }

    /// True for Clerk's development instance. Nothing built against it may ship.
    public var isDevelopmentInstance: Bool { publishableKey.hasPrefix("pk_test_") }

    /// `DELETE` here deletes the account (sync/PROTOCOL.md section 10).
    public var deleteAccountURL: URL { syncServerURL.appending(path: "v1/account") }

    /// The sync socket (`wss://…/v1/sync`), for `SyncClient.Configuration` in the next stage.
    public var syncSocketURL: URL {
        var parts = URLComponents(url: syncServerURL.appending(path: "v1/sync"), resolvingAgainstBaseURL: false)!
        parts.scheme = syncServerURL.scheme == "https" ? "wss" : "ws"
        return parts.url!
    }

    static func isLocal(_ host: String?) -> Bool {
        ["localhost", "127.0.0.1", "::1"].contains(host ?? "")
    }
}
