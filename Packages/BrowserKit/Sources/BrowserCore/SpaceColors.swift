import Foundation

/// A colour as plain sRGB numbers, 0...1, so code without AppKit or UIKit can work one out.
public struct SpaceRGB: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

/// A Space's colour as both apps should show it. Each app turns this into its own colour type.
public enum SpaceAccent: Equatable, Sendable {
    /// The Private Space: a neutral grey.
    case gray
    /// A Space whose theme was never touched: one of the six palette colours, by index (already
    /// wrapped into 0..<`SpaceColors.paletteCount`). Each app has its own six system colours.
    case palette(Int)
    /// A Space themed on the Mac (a hue, a shade or both): this exact colour.
    case rgb(SpaceRGB)
}

/// One colour of a Space's theme, as a place on the colour wheel.
public struct ThemePoint: Codable, Equatable, Sendable {
    /// Degrees round the wheel.
    public var hue: Double
    /// How far from the middle, 0 (grey) to 1.
    public var strength: Double

    public init(hue: Double, strength: Double = SpaceColors.usualStrength) {
        self.hue = hue
        self.strength = strength
    }

    public var saturation: Double { min(1, max(0, strength)) * SpaceColors.fullSaturation }

    /// How a mix is synced: "268,0.9;24.5,0.75".
    public static func text(_ points: [ThemePoint]) -> String {
        points.map { "\($0.hue),\($0.strength)" }.joined(separator: ";")
    }

    public static func points(_ text: String) -> [ThemePoint]? {
        let points = text.split(separator: ";").compactMap { part -> ThemePoint? in
            let n = part.split(separator: ",").compactMap { Double($0) }
            return n.count == 2 && n.allSatisfy(\.isFinite) ? ThemePoint(hue: n[0], strength: n[1]) : nil
        }
        return points.isEmpty ? nil : Array(points.prefix(SpaceColors.mostColours))
    }
}

/// Working out a Space's colour. `themeHue` and `themeShade` are set by the Mac's theme editor;
/// a Space with neither keeps its palette colour (`colorIndex`), so Spaces made on iOS look the
/// same as before, and a hue picked on the Mac shows on iOS too.
public enum SpaceColors {
    /// How many palette colours there are (indigo, orange, teal, pink, green, purple on both apps).
    public static let paletteCount = 6
    /// The hue a Space has before one is picked, for each palette colour, in palette order.
    public static let paletteHues: [Double] = [236, 24, 180, 340, 135, 276]
    /// How saturated a themed colour is: kept soft, so no hue turns loud.
    public static let saturation = 0.55
    /// How saturated a colour at the wheel's edge is.
    public static let fullSaturation = 0.8
    /// Where on the wheel `saturation` lies.
    public static let usualStrength = saturation / fullSaturation
    /// The most colours one Space can blend.
    public static let mostColours = 3
    /// The shade a Space has before one is picked (0 lighter, 1 darker).
    public static let defaultShade = 0.3
    /// The lightness of a Space's accent colour (small marks, swatches).
    public static let accentLightness = 0.55

    /// A suggested hue for the theme editors.
    public struct Preset: Equatable, Sendable {
        public let name: String
        public let hue: Double
    }

    /// The eight suggested hues, one per colour of the rainbow with magenta to close the strip.
    public static let presets: [Preset] = [
        Preset(name: String(localized: "Red"), hue: 0), Preset(name: String(localized: "Orange"), hue: 24), Preset(name: String(localized: "Yellow"), hue: 46),
        Preset(name: String(localized: "Green"), hue: 135), Preset(name: String(localized: "Blue"), hue: 208), Preset(name: String(localized: "Indigo"), hue: 236),
        Preset(name: String(localized: "Violet"), hue: 276), Preset(name: String(localized: "Magenta"), hue: 318),
    ]

    /// A palette index wrapped into range, negative ones included.
    public static func paletteIndex(_ i: Int) -> Int {
        ((i % paletteCount) + paletteCount) % paletteCount
    }

    /// The Space's hue: the one picked on the Mac, else its palette colour's.
    @MainActor public static func hue(of space: Space) -> Double {
        space.themeHue ?? paletteHues[paletteIndex(space.colorIndex)]
    }

    /// The Space's colours, one to three. A mix whose first colour isn't the Space's hue is out of date: the hue
    /// was changed since, by a version or device that doesn't know mixes.
    @MainActor public static func mix(of space: Space) -> [ThemePoint] {
        let hue = hue(of: space)
        if let mix = space.themeMix, let first = mix.first, abs(first.hue - hue) < 0.5 { return Array(mix.prefix(mostColours)) }
        return [ThemePoint(hue: hue)]
    }

    /// Whether the Mac's theme editor has touched this Space.
    @MainActor public static func isThemed(_ space: Space) -> Bool {
        space.themeHue != nil || space.themeShade != nil
    }

    /// The Space's colour at full strength, for small accents and swatches.
    @MainActor public static func accent(for space: Space) -> SpaceAccent {
        if space.isPrivate { return .gray }
        guard isThemed(space) else { return .palette(paletteIndex(space.colorIndex)) }
        return .rgb(hsl(hue(of: space), mix(of: space)[0].saturation, accentLightness))
    }

    /// Hue (degrees), saturation and lightness (0...1) to sRGB.
    public static func hsl(_ hue: Double, _ saturation: Double, _ lightness: Double) -> SpaceRGB {
        let s = max(0, min(1, saturation)), l = max(0, min(1, lightness))
        let a = s * min(l, 1 - l)
        func f(_ n: Double) -> Double {
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            return l - a * max(-1, min(k - 3, 9 - k, 1))
        }
        return SpaceRGB(red: f(0), green: f(8), blue: f(4))
    }
}
