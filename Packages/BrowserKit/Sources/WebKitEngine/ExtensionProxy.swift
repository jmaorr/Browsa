#if os(macOS)
import Foundation
import Network
import WebKit

/// `chrome.proxy`, bridged to WebKit's real proxy support. An extension's `proxy.settings.set`
/// becomes `proxyConfigurations` on Browsa's website data stores, so a VPN extension (Proton VPN)
/// genuinely routes traffic. WebKit never fires `webRequest.onAuthRequired`, so the compat script
/// replays the extension's own auth listener with a synthetic proxy challenge and sends the
/// credentials here; they're attached with `nw_proxy_config_set_username_and_password`. Without
/// that, the proxy's 407s could not be answered and no load would get through.
///
/// A proxy sees every page you load, so the bridge is held to Chrome's rules:
/// - Only an extension whose own manifest asks for the `proxy` permission may use it
///   (`WebKitExtensions` checks that before a message reaches here). Browsa's compat layer gives
///   every extension native messaging for its own bridges, so that alone proves nothing.
/// - One extension controls the proxy at a time: the one that set it. Another extension's `set` or
///   `clear` is refused, and the proxy goes when its owner is turned off or removed (`release`).
/// - Private windows use the proxy only when the owner is allowed in private windows, as Chrome does
///   for incognito. Browsa's own internal pages never use it.
///
/// Only `fixed_servers` (http/https CONNECT, socks5) and `direct` are bridged; PAC scripts have no
/// Network.framework equivalent and are refused. Credentials are kept in memory only.
@available(macOS 14.0, *)
@MainActor
enum ExtensionProxy {
    static let bridgeName = "browsa.proxy"

    /// The live proxy configuration, so `auth` can add credentials and `get` can report it.
    private static var current: nw_proxy_config_t?
    private static var summary: [String: Any] = ["mode": "direct"]
    /// The catalog id of the extension that set the live proxy. Nil while traffic goes direct.
    private(set) static var owner: String?
    /// Whether the owner may also route private windows.
    private static var ownerAllowedInPrivate = false
    /// Applies the configuration to Browsa's website data stores (set by the engine): every
    /// profile's, and the private one only when `includePrivate`.
    static var apply: ((_ config: nw_proxy_config_t?, _ includePrivate: Bool) -> Void)?

    /// A message from extension `extensionID` (already checked to ask for the `proxy` permission).
    static func handle(_ message: [String: Any], from extensionID: String, allowedInPrivate: Bool,
                       reply: @escaping (Any?, (any Error)?) -> Void) {
        guard let action = message["action"] as? String else {
            reply(nil, NSError(domain: "Browsa.Proxy", code: 1, userInfo: [NSLocalizedDescriptionKey: "no action"]))
            return
        }
        let ownedByOther = owner != nil && owner != extensionID
        switch action {
        case "set":
            guard !ownedByOther else { reply(nil, controlledByAnother()); return }
            let value = (message["value"] as? [String: Any]) ?? [:]
            do {
                let (config, info) = try makeConfig(from: value)
                current = config
                summary = info
                owner = config == nil ? nil : extensionID
                ownerAllowedInPrivate = allowedInPrivate
                apply?(config, allowedInPrivate)
                reply(["ok": true, "mode": info["mode"] ?? "direct"], nil)
            } catch {
                reply(nil, error)
            }
        case "auth":
            guard owner == extensionID, let config = current,
                  let username = message["username"] as? String else {
                reply(["ok": false], nil)
                return
            }
            nw_proxy_config_set_username_and_password(config, username, (message["password"] as? String) ?? "")
            apply?(config, ownerAllowedInPrivate)  // re-apply: the stores copy the array when it's assigned
            reply(["ok": true], nil)
        case "get":
            // Chrome's levelOfControl values, so an extension can tell whether it's the one in charge.
            let level = owner == nil ? "controllable_by_this_extension"
                : owner == extensionID ? "controlled_by_this_extension" : "controlled_by_other_extensions"
            reply(["value": ownedByOther ? ["mode": "fixed_servers"] : summary, "levelOfControl": level], nil)
        case "clear":
            guard !ownedByOther else { reply(nil, controlledByAnother()); return }
            reset()
            reply(["ok": true], nil)
        default:
            reply(nil, NSError(domain: "Browsa.Proxy", code: 2, userInfo: [NSLocalizedDescriptionKey: "unknown action \(action)"]))
        }
    }

    /// The extension was turned off, removed or unloaded: if it set the proxy, traffic goes direct
    /// again. With no id, whatever set it is released (every extension is being unloaded).
    static func release(_ extensionID: String? = nil) {
        guard owner != nil, extensionID == nil || owner == extensionID else { return }
        reset()
    }

    /// The owner's private-window switch changed: private windows join or leave the proxy.
    static func privateAccessChanged(_ extensionID: String, allowed: Bool) {
        guard owner == extensionID, ownerAllowedInPrivate != allowed else { return }
        ownerAllowedInPrivate = allowed
        apply?(current, allowed)
    }

    private static func reset() {
        current = nil
        summary = ["mode": "direct"]
        owner = nil
        ownerAllowedInPrivate = false
        apply?(nil, false)
    }

    private static func controlledByAnother() -> NSError {
        NSError(domain: "Browsa.Proxy", code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Another extension controls the proxy in Browsa"])
    }

    /// Chrome's proxy config value → a Network.framework proxy configuration.
    private static func makeConfig(from value: [String: Any]) throws -> (nw_proxy_config_t?, [String: Any]) {
        let mode = value["mode"] as? String ?? "direct"
        guard mode == "direct" || mode == "fixed_servers" else {
            throw NSError(domain: "Browsa.Proxy", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "proxy mode '\(mode)' isn't supported in Browsa (no PAC)"])
        }
        if mode == "direct" { return (nil, ["mode": "direct"]) }
        let rules = (value["rules"] as? [String: Any]) ?? [:]
        let single = (rules["singleProxy"] as? [String: Any]) ?? [:]
        guard let host = single["host"] as? String, let port = single["port"] as? Int, !host.isEmpty, port > 0 else {
            throw NSError(domain: "Browsa.Proxy", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "fixed_servers needs a singleProxy host and port"])
        }
        let scheme = (single["scheme"] as? String ?? "http").lowercased()
        let endpoint = nw_endpoint_create_host(host, String(port))
        let config: nw_proxy_config_t
        switch scheme {
        case "http":
            config = nw_proxy_config_create_http_connect(endpoint, nil)
        case "https":
            config = nw_proxy_config_create_http_connect(endpoint, nw_tls_create_options())
        case "socks", "socks4", "socks5":
            config = nw_proxy_config_create_socksv5(endpoint)
        default:
            throw NSError(domain: "Browsa.Proxy", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "proxy scheme '\(scheme)' isn't supported in Browsa"])
        }
        return (config, ["mode": "fixed_servers", "scheme": scheme, "host": host, "port": port])
    }

    /// The configurations to put on a store, as WebKit's Swift-refined wrapper wants them
    /// (an empty array clears the proxy; the property is non-optional).
    static func configurations(for config: nw_proxy_config_t?) -> [ProxyConfiguration] {
        config.map { [ProxyConfiguration(_nw: $0)] } ?? []
    }
}
#endif
