import Foundation

/// The colours of Browsa's orb, grown from one colour: eleven, in order, from the dark of its hollows to the
/// light on its crests. The orb is a single surface coloured by height, so this order is the whole look.
public enum OrbColors {
    /// Where each colour sits on the climb, 0 to 1. `emptyOrb` in EmptyOrb.metal has the same numbers.
    public static let places = [0, 0.10, 0.22, 0.34, 0.46, 0.60, 0.70, 0.78, 0.86, 0.93, 1]

    /// `base` lands untouched on the body of the orb. Shadows sink from it, and highlights climb from it while
    /// turning a little round the wheel (`turn`, -1 to 1; 0 keeps them the same colour, only paler).
    /// With a `blend`, the highlights climb through those colours instead.
    public static func ramp(from base: SpaceRGB, blend: [SpaceRGB] = [], turn: Double = 0.4) -> [SpaceRGB] {
        let body = Lab(base)
        // A grey has no hue to keep: what's left of one is rounding.
        let far = body.chroma < 0.02 ? 0 : abs(turn)
        let shift = far == 0 ? 0 : turn

        let down: [(light: Double, chroma: Double, hue: Double)] = [(0.18, 0.45, 10), (0.36, 0.80, 7), (0.56, 1, 4), (0.80, 1.05, 1)]
        let shadows = down.map { fitted(body.light * $0.light, body.chroma * $0.chroma, body.hue - shift * $0.hue * .pi / 180) }

        let up: [(climb: Double, hue: Double, keep: Double)] = [(0.42, 26, 0.95), (0.68, 58, 0.80), (0.86, 86, 0.62),
                                                                (1, 116, 0.42), (0.92, 150, 0.45), (0.86, 185, 0.50)]
        let top = 0.97 - 0.06 * far
        let highlights = up.enumerated().map { i, step in
            let light = body.light + (max(top, body.light) - body.light) * step.climb
            if !blend.isEmpty {
                // The next colour is reached on the first crests, the last one near the top, and all grow paler.
                let path = [body] + blend.map(Lab.init)
                let along = min(Double(i + 1) / 4, 1) * Double(path.count - 1)
                let from = min(Int(along), path.count - 2)
                let mixed = path[from].mixed(with: path[from + 1], along - Double(from))
                return fitted(light, mixed.chroma * max(step.keep, 0.6), mixed.hue)
            }
            return fitted(body.light + (light - body.light) * (1 - 0.35 * far * min(1, body.chroma * 6)),
                          body.chroma * step.keep + far * min(0.13, body.chroma) * (0.35 + 0.65 * (1 - step.keep)),
                          body.hue + shift * step.hue * .pi / 180)
        }
        return shadows + [base] + highlights
    }

    /// A grey with a little of `color` in it, as light as it was. A colour that's nearly grey itself gives less.
    public static func tinted(grey: Double, toward color: SpaceRGB, by chroma: Double) -> SpaceRGB {
        let color = Lab(color)
        return fitted(Lab(SpaceRGB(red: grey, green: grey, blue: grey)).light, min(chroma, color.chroma * 0.15), color.hue)
    }

    /// The colour at that lightness and hue, with as much of `chroma` as a screen can show.
    private static func fitted(_ light: Double, _ chroma: Double, _ hue: Double) -> SpaceRGB {
        func linear(_ c: Double) -> [Double] { Lab(light: light, a: c * cos(hue), b: c * sin(hue)).linear }
        func fits(_ c: Double) -> Bool { linear(c).allSatisfy { $0 > -0.0005 && $0 < 1.0005 } }
        var chroma = chroma
        if !fits(chroma) {
            var low = 0.0, high = chroma
            for _ in 0..<14 {
                let middle = (low + high) / 2
                if fits(middle) { low = middle } else { high = middle }
            }
            chroma = low
        }
        let c = linear(chroma).map { v in
            let v = min(1, max(0, v))
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        return SpaceRGB(red: c[0], green: c[1], blue: c[2])
    }

    /// OKLab, where equal steps look equal, so a climb in lightness is even whatever the colour.
    private struct Lab {
        var light: Double, a: Double, b: Double
        var chroma: Double { hypot(a, b) }
        /// In radians.
        var hue: Double { atan2(b, a) }

        init(light: Double, a: Double, b: Double) {
            self.light = light
            self.a = a
            self.b = b
        }

        init(_ c: SpaceRGB) {
            let v = [c.red, c.green, c.blue].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            let l = cbrt(0.4122214708 * v[0] + 0.5363325363 * v[1] + 0.0514459929 * v[2])
            let m = cbrt(0.2119034982 * v[0] + 0.6806995451 * v[1] + 0.1073969566 * v[2])
            let s = cbrt(0.0883024619 * v[0] + 0.2817188376 * v[1] + 0.6299787005 * v[2])
            light = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
            a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        }

        func mixed(with other: Lab, _ t: Double) -> Lab {
            Lab(light: light + (other.light - light) * t, a: a + (other.a - a) * t, b: b + (other.b - b) * t)
        }

        /// Linear red, green and blue; outside 0 to 1 when no screen can show it.
        var linear: [Double] {
            let l = pow(light + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(light - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(light - 0.0894841775 * a - 1.2914855480 * b, 3)
            return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s]
        }
    }
}
