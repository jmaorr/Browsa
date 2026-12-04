import Foundation
import CoreGraphics

/// The little window: a small window with one page and no sidebar, for a link from another app or a
/// quick look-up, like Arc's Little Arc. It's off until turned on in Settings › Tabs & Windows, because
/// plenty of people would rather every link became a tab.
public enum LittleWindowRules {
    /// The switch in Settings › Tabs & Windows (a preference of this Mac, not synced).
    public static let enabledKey = "externalLinksLittleWindow"

    /// Whether a link from another app opens in a little window rather than as a tab. A Space Routing
    /// rule for the link wins: someone who wrote "github.com goes to Work" meant it.
    public static func opensLittleWindow(enabled: Bool, hasRoutingRule: Bool, url: URL) -> Bool {
        guard enabled, !hasRoutingRule else { return false }
        // Only pages. A file or anything else goes the way it always did.
        return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    public static let size = CGSize(width: 860, height: 620)
    public static let minimumSize = CGSize(width: 380, height: 300)

    /// Where a new little window goes on a screen: centred a little above the middle, each one after
    /// the first stepped down and right so they don't hide each other, and always fully on screen.
    public static func frame(in visible: CGRect, alreadyOpen: Int) -> CGRect {
        let width = max(minimumSize.width, min(size.width, visible.width - 40))
        let height = max(minimumSize.height, min(size.height, visible.height - 40))
        let step = CGFloat(alreadyOpen % 8) * 26
        var x = visible.midX - width / 2 + step
        // AppKit's y grows upward, so "down" is minus.
        var y = visible.midY - height / 2 + 30 - step
        x = min(max(x, visible.minX), max(visible.minX, visible.maxX - width))
        y = min(max(y, visible.minY), max(visible.minY, visible.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    public enum Destination: Equatable, Sendable {
        case url(URL)
        case search(String)
    }

    /// What typing in the little window's address field means: an address when it looks like one,
    /// otherwise a search. Nil for nothing typed.
    public static func destination(for typed: String) -> Destination? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard !text.contains(where: \.isWhitespace) else { return .search(text) }
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file"].contains(scheme), url.host() != nil || scheme == "file" {
            return .url(url)
        }
        // "example.com/path", "localhost:3000", "192.168.1.1".
        let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let name = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
        let looksLikeHost = name.lowercased() == "localhost"
            || (name.contains(".") && !name.hasPrefix(".") && !name.hasSuffix(".")
                && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" })
        guard looksLikeHost else { return .search(text) }
        let isLocal = name.lowercased() == "localhost" || name.allSatisfy { $0.isNumber || $0 == "." }
        guard let url = URL(string: (isLocal ? "http://" : "https://") + text) else { return .search(text) }
        return .url(url)
    }
}
