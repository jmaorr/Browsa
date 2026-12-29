import Foundation

/// Who turns a site's name into an address when Browsa does it over an encrypted connection.
public enum LookupService: String, CaseIterable, Identifiable, Sendable {
    case cloudflare, quad9, adguard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cloudflare: "Cloudflare"
        case .quad9: "Quad9"
        case .adguard: "AdGuard"
        }
    }

    public var address: URL {
        switch self {
        case .cloudflare: URL(string: "https://cloudflare-dns.com/dns-query")!
        case .quad9: URL(string: "https://dns.quad9.net/dns-query")!
        // The one that blocks nothing: Browsa has its own blocker, which you can turn off for a site.
        case .adguard: URL(string: "https://unfiltered.adguard-dns.com/dns-query")!
        }
    }

    /// The service's own addresses, so finding it doesn't take an unencrypted lookup.
    public var servers: [String] {
        switch self {
        case .cloudflare: ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111"]
        case .quad9: ["9.9.9.9", "149.112.112.112", "2620:fe::fe"]
        case .adguard: ["94.140.14.140", "94.140.14.141"]
        }
    }
}

/// An engine that can have pages' names looked up by a `LookupService`. Nil leaves it to the Mac.
@MainActor
public protocol LookupConfigurable: AnyObject {
    var lookupService: LookupService? { get set }
}
