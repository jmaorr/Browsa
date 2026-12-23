import Foundation

/// How big pages are shown, remembered for each site. The same sizes on the Mac and iOS.
public enum PageZoom {
    public static let sizes: [Double] = [0.5, 0.67, 0.75, 0.85, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    public enum Step: Sendable {
        case smaller, actualSize, bigger
    }

    /// The next size that way, or the same one at either end.
    public static func step(from zoom: Double, _ step: Step) -> Double {
        switch step {
        case .actualSize: 1
        case .bigger: sizes.first { $0 > zoom + 0.001 } ?? sizes.last!
        case .smaller: sizes.last { $0 < zoom - 0.001 } ?? sizes.first!
        }
    }

    /// False when a step would change nothing.
    public static func canStep(from zoom: Double, _ step: Step) -> Bool {
        abs(self.step(from: zoom, step) - zoom) > 0.001
    }

    public static func saved(for host: String, in sites: [String: Double]) -> Double {
        sites[host] ?? 1
    }

    /// Actual size is the default, so it's forgotten rather than saved.
    public static func remember(_ zoom: Double, for host: String, in sites: inout [String: Double]) {
        sites[host] = abs(zoom - 1) < 0.01 ? nil : zoom
    }

    /// "125%".
    public static func percent(_ zoom: Double) -> String { "\(Int((zoom * 100).rounded()))%" }
}
