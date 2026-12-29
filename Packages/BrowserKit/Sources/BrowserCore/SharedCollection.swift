import Foundation

/// A Space, a folder or a set of tabs as a link. Everything is in the link itself, after the #, which browsers never
/// send to a server: there's nothing to upload and nothing to look up. browsa.app/c/ shows it in any browser, and
/// Browsa offers to put it in the sidebar.
public struct SharedCollection: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        /// A page's title, or a folder's name.
        public var t: String
        /// A page's address; nil for a folder.
        public var u: String?
        /// What's in a folder.
        public var c: [Item]?

        public init(title: String, url: URL) { t = title; u = url.absoluteString }
        public init(folder: String, children: [Item]) { t = folder; c = children }

        public var url: URL? { u.flatMap(URL.init(string:)) }
        public var isFolder: Bool { u == nil }
        public var count: Int { isFolder ? (c ?? []).reduce(0) { $0 + $1.count } : 1 }
    }

    public var n: String
    public var i: [Item]

    public init(name: String, items: [Item]) { n = name; i = items }

    public var count: Int { i.reduce(0) { $0 + $1.count } }

    static let maxPages = 300, maxDepth = 5, maxLink = 60_000
    public static let page = URL(string: "https://browsa.app/c/")!

    /// Web pages only, without a sign-in in the address, and no more than a link can carry.
    public func cleaned() -> SharedCollection {
        var left = Self.maxPages
        func clean(_ items: [Item], _ depth: Int) -> [Item] {
            guard depth < Self.maxDepth else { return [] }
            return items.compactMap { item in
                guard left > 0 else { return nil }
                if item.isFolder {
                    let inside = clean(item.c ?? [], depth + 1)
                    return inside.isEmpty ? nil : Item(folder: Self.short(item.t), children: inside)
                }
                guard let u = item.u, u.count < 4_000, var parts = URLComponents(string: u), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
                      parts.host?.isEmpty == false else { return nil }
                parts.user = nil; parts.password = nil
                guard let url = parts.url else { return nil }
                left -= 1
                return Item(title: Self.short(item.t.isEmpty ? url.host() ?? "" : item.t), url: url)
            }
        }
        return SharedCollection(name: Self.short(n), items: clean(i, 0))
    }

    private static func short(_ s: String) -> String {
        String(s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).prefix(160))
    }

    /// Nil when nothing in it can be shared, or it's too much for a link.
    public func link() -> URL? {
        let clean = cleaned()
        guard clean.count > 0, let json = try? JSONEncoder().encode(clean),
              let packed = try? (json as NSData).compressed(using: .zlib) as Data else { return nil }
        let text = packed.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard text.count <= Self.maxLink else { return nil }
        return URL(string: Self.page.absoluteString + "#" + text)
    }

    /// Reads a link made by `link()`. It may come from anyone, so it's cleaned again.
    public init?(link: URL) {
        guard link.scheme == "https", link.host() == Self.page.host(), ["/c", "/c/"].contains(link.path),
              var text = link.fragment(), text.count <= Self.maxLink else { return nil }
        text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let packed = Data(base64Encoded: text), let json = try? (packed as NSData).decompressed(using: .zlib) as Data, json.count < 2_000_000,
              let read = try? JSONDecoder().decode(SharedCollection.self, from: json) else { return nil }
        self = read.cleaned()
        if count == 0 { return nil }
    }
}
