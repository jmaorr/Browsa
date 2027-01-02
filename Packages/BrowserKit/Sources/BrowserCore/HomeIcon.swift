import Foundation

/// The colours offered beside the patterns when choosing an app icon, on the Mac and on iPhone and iPad.
/// Most catch the light in another colour: red in lilac, blue in pink, purple in peach.
public enum AppIconColor: String, CaseIterable, Sendable {
    case flame, gold, pink, red, orange, green, teal, blue, purple, graphite

    public var color: AppIconDesign.Color {
        switch self {
        case .flame: .flame
        case .gold: .gold
        case .pink: .rgb(0xFF57A2)
        case .red: .rgb(0xE5352B)
        case .orange: .rgb(0xF07A1A)
        case .green: .rgb(0x1FA95B)
        case .teal: .rgb(0x12A5B5)
        case .blue: .rgb(0x0A84FF)
        case .purple: .rgb(0x8E4DFF)
        case .graphite: .rgb(0x7C818C)
        }
    }

    /// See `AppIconDesign.highlights`.
    public var highlights: Double {
        switch self {
        case .flame, .gold, .graphite: 0
        case .pink: 0.4
        case .red: -0.55
        case .orange: -0.6
        case .green: -0.65
        case .teal: 0.7
        case .blue: 0.55
        case .purple: 0.6
        }
    }

    /// For its button, top to bottom. The named runs show as one; the rest go from the colour to what its highlights turn to.
    public var swatch: [SpaceRGB] {
        let ramp = AppIconDesign(shape: "", color: color, highlights: highlights).ramp
        return (self == .flame || self == .gold ? [3, 4, 6] : [4, 4, 6, 8]).map { ramp[$0] }
    }
}

/// An icon for the Home Screen. iOS only shows icons that came with the app, so there's a set of them, drawn before
/// the app is built by `tools/make-ios-icons.sh`: a few of the Mac's patterns, each in every ready colour.
public struct HomeIcon: Hashable, Sendable {
    /// `OrbShape` IDs.
    public static let shapes = ["breaker", "harbour", "switchback", "ridge"]
    public static let all = shapes.flatMap { shape in AppIconColor.allCases.map { HomeIcon(shape: shape, color: $0) } }

    public var shape: String
    public var color: AppIconColor

    public init(shape: String, color: AppIconColor) {
        self.shape = shape
        self.color = color
    }

    /// Its name in the app. iOS remembers the icon picked by this, so it can't change once it's shipped.
    public var name: String { "Orb-\(shape)-\(color.rawValue)" }

    /// Nil for a name that isn't one of these.
    public init?(name: String) {
        guard let icon = Self.all.first(where: { $0.name == name }) else { return nil }
        self = icon
    }

    public var design: AppIconDesign { AppIconDesign(shape: shape, color: color.color, highlights: color.highlights) }
}
