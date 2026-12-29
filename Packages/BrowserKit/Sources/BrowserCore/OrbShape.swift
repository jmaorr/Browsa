import Foundation

/// One of the orbs Browsa can draw: which of the endless ones it is (`seed`), how its liquid lies (`style`), and the
/// moment in its movement it looks best at. Found in the orb lab. `orb` in EmptyOrb.metal draws them.
public struct OrbShape: Identifiable, Equatable, Sendable {
    /// Kept with a saved icon, so it can't change.
    public let id: String
    public let name: String
    public let style: Style
    /// The height the edge comes back to all the way round, for the styles that vary it.
    public let rim: Double
    public let seed: [Double]
    /// In seconds. A full turn is `period`.
    public let moment: Double

    public static let period = 48.0

    public enum Style: Sendable {
        /// Two sheets of liquid folded over each other.
        case folded, busy, ribbon
        /// One sheet, with a single fold.
        case calm
        /// The icon's own family: one sheet sliding over another.
        case simple, first
    }

    init(id: String, name: String, style: Style, rim: Double = 0.46, seed: [Double], moment: Double) {
        self.id = id
        self.name = name
        self.style = style
        self.rim = style == .ribbon ? 0.337 : rim
        self.seed = seed
        self.moment = moment
    }

    /// For the shader: folds, swirl, lift, rim, the lowest and highest places on the ramp it uses, how much of the
    /// second sheet there is, and whether it moves in a loop (1) or is one of the simple ones (0).
    public var form: [Double] {
        switch style {
        case .folded: [1.6, 0.38, 0.4, rim, 0.06, 0.72, 1, 1]
        case .busy: [2.2, 0.60, 0.4, rim, 0.06, 0.72, 1, 1]
        case .ribbon: [1.1, 0.38, 0.4, rim, 0.03, 0.66, 1, 1]
        case .calm: [1.1, 0.38, 0.4, rim, 0.06, 0.72, 0, 1]
        case .simple: [1.5, 0.62, 0.6, rim, 0.06, 0.68, 0, 0]
        case .first: [1.5, 0.62, 0.6, rim, 0.02, 0.66, 0, 0]
        }
    }

    /// One of `all`, or a found one: "n" and its number.
    public static func named(_ id: String) -> OrbShape? {
        if let shape = all.first(where: { $0.id == id }) { return shape }
        guard id.first == "n", let number = UInt32(id.dropFirst()), number <= mostNumber else { return nil }
        return found(number)
    }

    public static let mostNumber: UInt32 = 9_999_999

    /// The endless ones behind the named: the same number is always the same orb.
    public static func found(_ number: UInt32) -> OrbShape {
        var x = (min(number, mostNumber) + 1) &* 0x9E37_79B1
        func next() -> Double {
            x ^= x << 13
            x ^= x >> 17
            x ^= x << 5
            return Double(x) / 4_294_967_296
        }
        // The first few of these numbers are too alike from one start to the next.
        for _ in 0..<5 { _ = next() }
        return OrbShape(id: "n\(number)", name: "", style: .folded, seed: (0..<4).map { _ in next() * 6 - 3 }, moment: 0)
    }

    /// The one in the corner of an empty Space.
    public static let emptySpace = named("breaker") ?? all[0]
    /// The one behind an error, or anything else said in place of a page. The icon's own family, with a hollow for the words.
    public static let pageMessage = named("harbour") ?? all[0]

    public static let all: [OrbShape] = [
        OrbShape(id: "breaker", name: "Breaker", style: .folded, seed: [-2.866982, 0.195388, 2.137608, 1.209655], moment: 28),
        OrbShape(id: "ribbon", name: "Ribbon", style: .ribbon, seed: [-0.852572, -1.043123, 1.212228, 2.134833], moment: 27.5),
        OrbShape(id: "canopy", name: "Canopy", style: .folded, seed: [-0.417210, -2.082524, -1.183483, -2.977177], moment: 2.8),
        OrbShape(id: "hammock", name: "Hammock", style: .folded, seed: [-2.133956, 1.861819, -2.997204, 2.968387], moment: 26.9),
        OrbShape(id: "archway", name: "Archway", style: .folded, seed: [1.251803, -2.094953, -1.053500, -1.153459], moment: 23.7),
        OrbShape(id: "feather", name: "Feather", style: .folded, seed: [-2.641121, 1.260270, 1.351168, -1.896651], moment: 2.7),
        OrbShape(id: "switchback", name: "Switchback", style: .busy, seed: [-0.676428, -2.556345, -0.704691, -2.488848], moment: 2.5),
        OrbShape(id: "ridge", name: "Ridge", style: .calm, seed: [-1.329404, -1.791964, 2.979509, 2.190604], moment: 26),
        OrbShape(id: "dune", name: "Dune", style: .calm, seed: [-2.811483, -2.401435, 1.361220, 2.194636], moment: 6),
        OrbShape(id: "sail", name: "Sail", style: .calm, seed: [-0.490409, 2.165042, -1.223971, -2.660083], moment: 26),
        OrbShape(id: "shoreline", name: "Shoreline", style: .calm, seed: [-0.248201, -1.946427, 0.033817, 2.858474], moment: 6.6),
        OrbShape(id: "headland", name: "Headland", style: .calm, seed: [-1.884100, -2.029656, -1.950555, 0.492509], moment: 0.6),
        OrbShape(id: "harbour", name: "Harbour", style: .simple, rim: 0.3773, seed: [2.763295, 1.076563, -2.652037, -2.907080], moment: -2.8),
        OrbShape(id: "eclipse", name: "Eclipse", style: .simple, rim: 0.3240, seed: [-2.133956, 1.861819, -2.997204, 2.968387], moment: 17.4),
        OrbShape(id: "hourglass", name: "Hourglass", style: .simple, rim: 0.4889, seed: [-2.749472, 2.622487, 1.276229, -1.153913], moment: 33.5),
        OrbShape(id: "sunrise", name: "Sunrise", style: .first, rim: 0.3391, seed: [-2.359003, 1.847815, 1.496567, -2.472589], moment: 0),
        OrbShape(id: "cove", name: "Cove", style: .first, rim: 0.4013, seed: [-1.426888, 1.493169, -0.260059, 1.891885], moment: 0),
        OrbShape(id: "crescent", name: "Crescent", style: .first, rim: 0.4613, seed: [2.773593, 2.829173, -0.828315, 1.313067], moment: -1.4),
    ]
}
