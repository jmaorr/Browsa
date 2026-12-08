#if os(macOS)
import Foundation
import Network
import WebKit

/// `chrome.proxy`, bridged to WebKit's real proxy support. An extension's `proxy.settings.set`
/// becomes `proxyConfigurations` on every website data store Browsa uses, so a VPN extension
/// (Proton VPN) genuinely routes traffic. WebKit never fires `webRequest.onAuthRequired`, so the
/// compat script replays the extension's own auth listener with a synthetic proxy challenge and
/// sends the credentials here; they're attached with `nw_proxy_config_set_username_and_password`.
/// Without that, the proxy's 407s could not be answered and no load would get through.
///
/// Only `fixed_servers` (http/https CONNECT, socks5) and `direct` are bridged; PAC scripts have no
/// Network.framework equivalent and are refused honestly. Credentials are kept in memory only.
@available(macOS 14.0, *)
@MainActor
enum ExtensionProxy {
    static let bridgeName = "browsa.proxy"

    /// The live proxy configuration, so `auth` can add credentials and `get` can report it.
    private static var current: nw_proxy_config_t?
    private static var summary: [String: Any] = ["mode": "direct"]
    /// Applies the configuration to Browsa's website data stores (set by the engine).
    static var apply: ((nw_proxy_config_t?) -> Void)?

    static func handle(_ message: [String: Any], reply: @escaping (Any?, (any Error)?) -> Void) {
        guard let action = message["action"] as? String else {
            reply(nil, NSError(domain: "Browsa.Proxy", code: 1, userInfo: [NSLocalizedDescriptionKey: "no action"]))
            return
        }
        switch action {
        case "set":
            let value = (message["value"] as? [String: Any]) ?? [:]
            do {
                let (config, info) = try makeConfig(from: value)
                current = config
                summary = info
                apply?(config)
                reply(["ok": true, "mode": info["mode"] ?? "direct"], nil)
            } catch {
                reply(nil, error)
            }
        case "auth":
            guard let config = current,
                  let username = message["username"] as? String else {
                reply(["ok": false], nil)
                return
            }
            nw_proxy_config_set_username_and_password(config, username, (message["password"] as? String) ?? "")
            apply?(config)  // re-apply: the stores copy the array when it's assigned
            reply(["ok": true], nil)
        case "get":
            reply(["value": summary, "levelOfControl": "controlled_by_extension"], nil)
        case "clear":
            current = nil
            summary = ["mode": "direct"]
            apply?(nil)
            reply(["ok": true], nil)
        default:
            reply(nil, NSError(domain: "Browsa.Proxy", code: 2, userInfo: [NSLocalizedDescriptionKey: "unknown action \(action)"]))
        }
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
