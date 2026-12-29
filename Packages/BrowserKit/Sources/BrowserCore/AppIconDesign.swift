import Foundation

/// An app icon in place of the standard one: an orb, in a run of colours, stopped at a moment in its movement.
public struct AppIconDesign: Codable, Hashable, Sendable {
    /// An `OrbShape`'s ID.
    public var shape: String
    public var color: Color
    /// How far the highlights turn round the colour wheel on their way up, -1 to 1. 0 keeps them the one colour.
    /// Only for a colour of your own: the named runs have theirs.
    public var highlights: Double
    /// Seconds before or after the shape's own best moment, up to half a turn each way.
    public var moment: Double
    /// How many folds, how stirred and how light it is all over, where that's been changed from the shape's own. See `OrbShape.form`.
    public var folds: Double?
    public var swirl: Double?
    public var light: Double?

    public static let foldsRange = 0.6...4.0, swirlRange = 0.0...0.85, lightRange = 0.4...1.0
    public static let mostMoment = OrbShape.period / 2
    /// How many of its seconds pass in one of ours when it's played: once round in 16.
    public static let playingSpeed = 3.0

    public enum Color: Hashable, Sendable {
        /// The standard icon's: red through orange and yellow, to green and blue.
        case flame
        /// Metal: one hue, from brown shadow to a near-white shine.
        case gold
        /// Any colour, as 0xRRGGBB.
        case rgb(Int)
    }

    public init(shape: String, color: Color, highlights: Double = 0, moment: Double = 0) {
        self.shape = shape
        self.color = color
        self.highlights = highlights
        self.moment = moment
    }

    /// Nil for a shape this version doesn't have.
    public var orb: OrbShape? { OrbShape.named(shape) }

    /// The shape's form with the changes made to it.
    public var form: [Double] {
        guard var form = orb?.form else { return [] }
        func change(_ i: Int, _ value: Double?, _ range: ClosedRange<Double>) {
            if let value { form[i] = min(max(value, range.lowerBound), range.upperBound) }
        }
        change(0, folds, Self.foldsRange)
        change(1, swirl, Self.swirlRange)
        change(5, light, Self.lightRange)
        return form
    }

    /// Whether it's more than a named shape in a colour.
    public var isCustomised: Bool { pattern != AppIconDesign(shape: shape, color: .flame) || !OrbShape.all.contains { $0.id == shape } }

    /// The design without its colour, to tell whether two are the same pattern.
    public var pattern: AppIconDesign {
        var design = self
        design.color = .flame
        design.highlights = 0
        return design
    }

    /// This pattern in another's colour.
    public func colored(like other: AppIconDesign) -> AppIconDesign {
        var design = self
        design.color = other.color
        design.highlights = other.highlights
        return design
    }

    /// Where its moment gets to when it's played from here. Shapes that loop go round and round. The simple ones don't
    /// meet up again, so they go to one end and back, slowing as they turn.
    public func moment(afterPlaying seconds: Double) -> Double {
        let most = Self.mostMoment, run = seconds * Self.playingSpeed
        guard let orb, orb.form[7] < 0.5 else {
            let place = (moment + most + run).truncatingRemainder(dividingBy: 2 * most)
            return place - most
        }
        return most * sin(asin(min(max(moment / most, -1), 1)) + run / most)
    }

    /// Where the orb is in its movement, as an angle. It isn't brought into 0 to 2π: the simple shapes don't loop.
    public var turn: Double {
        let moment = min(max(self.moment, -Self.mostMoment), Self.mostMoment)
        return 2 * .pi * ((orb?.moment ?? 0) + moment) / OrbShape.period
    }

    /// The orb's eleven colours (see `OrbColors`).
    public var ramp: [SpaceRGB] {
        switch color {
        case .flame: Self.flame
        case .gold: Self.gold
        case .rgb(let hex): OrbColors.ramp(from: SpaceRGB(hex: hex), turn: min(max(highlights, -1), 1))
        }
    }

    /// The colour the orb mostly is.
    public var body: SpaceRGB { ramp[4] }

    /// The plate behind the orb, top and bottom. In light it's the standard icon's warm white. In dark it's the
    /// charcoal macOS gives icons that don't choose their own, with a breath of the orb's colour in it; macOS 27's is
    /// deeper.
    public func plate(dark: Bool, deeper: Bool) -> [SpaceRGB] {
        guard dark else { return [SpaceRGB(hex: 0xEAEADF), SpaceRGB(hex: 0xE0D5CC)] }
        let greys: [Double] = deeper ? [33, 13] : [51, 18]
        return zip(greys, [0.015, 0.010]).map { OrbColors.tinted(grey: $0 / 255, toward: body, by: $1) }
    }

    private static let flame = [0x1A0000, 0x4A0300, 0x8A0A02, 0xD62A02, 0xF06A02, 0xEEAF03, 0xE2D808, 0x8ED81C, 0x22C05A, 0x2CB4C8, 0xE8B8C4].map(SpaceRGB.init(hex:))
    private static let gold = [0x120700, 0x3A1A02, 0x6B3703, 0xA86408, 0xDC9A10, 0xF6C52C, 0xFFDF6A, 0xFFF3C0, 0xFFFDF0, 0xFFE2A0, 0xE8A850].map(SpaceRGB.init(hex:))
}

/// Kept as "flame", "gold" or "#rrggbb".
extension AppIconDesign.Color: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
        switch text {
        case "flame": self = .flame
        case "gold": self = .gold
        default:
            guard text.count == 7, text.first == "#", let hex = Int(text.dropFirst(), radix: 16), hex >= 0 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a colour: \(text)")
            }
            self = .rgb(hex)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .flame: try container.encode("flame")
        case .gold: try container.encode("gold")
        case .rgb(let hex): try container.encode("#" + String(format: "%06x", hex & 0xFFFFFF))
        }
    }
}

extension SpaceRGB {
    /// From 0xRRGGBB.
    public init(hex: Int) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    public var hex: Int {
        [red, green, blue].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }
}
