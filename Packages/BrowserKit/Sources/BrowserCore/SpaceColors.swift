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
        Preset(name: "Red", hue: 0), Preset(name: "Orange", hue: 24), Preset(name: "Yellow", hue: 46),
        Preset(name: "Green", hue: 135), Preset(name: "Blue", hue: 208), Preset(name: "Indigo", hue: 236),
        Preset(name: "Violet", hue: 276), Preset(name: "Magenta", hue: 318),
    ]

    /// A palette index wrapped into range, negative ones included.
    public static func paletteIndex(_ i: Int) -> Int {
        ((i % paletteCount) + paletteCount) % paletteCount
    }

    /// The Space's hue: the one picked on the Mac, else its palette colour's.
    @MainActor public static func hue(of space: Space) -> Double {
        space.themeHue ?? paletteHues[paletteIndex(space.colorIndex)]
    }

    /// Whether the Mac's theme editor has touched this Space.
    @MainActor public static func isThemed(_ space: Space) -> Bool {
        space.themeHue != nil || space.themeShade != nil
    }

    /// The Space's colour at full strength, for small accents and swatches.
    @MainActor public static func accent(for space: Space) -> SpaceAccent {
        if space.isPrivate { return .gray }
        guard isThemed(space) else { return .palette(paletteIndex(space.colorIndex)) }
        return .rgb(hsl(hue(of: space), saturation, accentLightness))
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
