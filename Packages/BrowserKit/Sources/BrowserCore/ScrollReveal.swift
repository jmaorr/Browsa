/// When a bar over a page comes and goes with scrolling: away soon after you start down the page, back once
/// you've scrolled up a little way, wherever on the page that is.
public struct ScrollReveal: Sendable {
    public enum Change: Sendable { case show, hide }

    /// Further than hiding takes, so a small correction upwards while reading doesn't bring the bar over the text.
    public static let upToShow = 100.0
    public static let downToHide = 30.0

    private var up = 0.0, down = 0.0

    public init() {}

    /// The page moved by `delta`, positive down. Going the other way takes back what was counted.
    public mutating func scrolled(by delta: Double) -> Change? {
        guard delta.isFinite else { return nil }
        up = max(0, up - delta)
        down = max(0, down + delta)
        if up >= Self.upToShow { reset(); return .show }
        if down >= Self.downToHide { reset(); return .hide }
        return nil
    }

    public mutating func reset() { up = 0; down = 0 }
}
