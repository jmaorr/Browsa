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

    /// True when this package was compiled for debugging. The apps pass their own build's answer to
    /// `AccountManager`; this is the default for tests and for callers that don't say.
    public static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Nil when either value is missing, empty or malformed.
    ///
    /// `allowsDevelopment` is false in anything but a Debug build. Then Clerk's development instance (a
    /// `pk_test_` key, or any key whose instance is on `accounts.dev`), a staging sync server and a plain
    /// `http` server are all refused, so a Release build can never ship against them (user ids made there
    /// would have to be migrated later). The Release build settings name the production instance.
    public init?(publishableKey: String?, syncServerURL: String?, allowsDevelopment: Bool = AccountConfiguration.isDebugBuild) {
        guard let key = publishableKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("pk_test_") || key.hasPrefix("pk_live_"), key.count > 8,
              let text = syncServerURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let url = URL(string: text), url.host?.isEmpty == false,
              url.scheme == "https" || (url.scheme == "http" && Self.isLocal(url.host))
        else { return nil }
        if !allowsDevelopment {
            guard key.hasPrefix("pk_live_"), let instance = Self.instanceHost(of: key),
                  !instance.hasSuffix(".accounts.dev"),
                  url.scheme == "https", !(url.host ?? "").lowercased().contains("staging")
            else { return nil }
        }
        self.publishableKey = key
        self.syncServerURL = url
    }

    /// Reads the two Info.plist keys. Pass `Bundle.main.infoDictionary`.
    public init?(infoDictionary: [String: Any]?, allowsDevelopment: Bool = AccountConfiguration.isDebugBuild) {
        self.init(publishableKey: infoDictionary?[Self.publishableKeyInfoKey] as? String,
                  syncServerURL: infoDictionary?[Self.syncServerInfoKey] as? String,
                  allowsDevelopment: allowsDevelopment)
    }

    /// The Clerk instance a publishable key points at: the part after `pk_test_` or `pk_live_` is the
    /// instance's host in base64, ending in `$`.
    static func instanceHost(of key: String) -> String? {
        guard let underscore = key.dropFirst(3).firstIndex(of: "_") else { return nil }
        var base64 = String(key[key.index(after: underscore)...])
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64), let text = String(data: data, encoding: .utf8),
              text.hasSuffix("$") else { return nil }
        return String(text.dropLast()).lowercased()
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
