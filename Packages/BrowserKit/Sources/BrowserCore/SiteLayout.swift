import Foundation

/// Which layout a site uses on an iPhone Duo, where it isn't the usual one from Settings. For a site that
/// looks wrong with the page across the whole screen, or one worth giving the whole screen to.
public enum SiteLayout {
    /// The site's own choice, or nil when it goes with the usual layout. True is full width.
    public static func fullWidth(for host: String?, in choices: [String: Bool]) -> Bool? {
        guard let host, !host.isEmpty else { return nil }
        return choices[host]
    }

    /// The usual layout is the default, so going back to it is forgotten rather than saved.
    public static func remember(_ fullWidth: Bool, for host: String, usually: Bool, in choices: inout [String: Bool]) {
        choices[host] = fullWidth == usually ? nil : fullWidth
    }
}
