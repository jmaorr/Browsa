import Foundation
import SwiftUI

/// A color in sRGB space with conversions to every format the Developer panel shows.
/// All conversions follow the CSS Color Module Level 4 spec.
struct DevColor: Equatable, Hashable {
    let red: Double    // 0...1
    let green: Double  // 0...1
    let blue: Double   // 0...1
    let alpha: Double  // 0...1

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
        self.alpha = min(max(alpha, 0), 1)
    }

    // MARK: - Parsing

    /// Parses any CSS color string: hex, rgb(a), hsl(a), oklch, or a named color.
    static func parse(_ string: String) -> DevColor? {
        let s = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("#") { return parseHex(s) }
        if s.hasPrefix("rgb") { return parseRGB(s) }
        if s.hasPrefix("hsl") { return parseHSL(s) }
        if s.hasPrefix("oklch") { return parseOKLCH(s) }
        return namedColors[s].map { parseHex($0)! }
    }

    static func parseHex(_ s: String) -> DevColor? {
        var h = s.replacingOccurrences(of: "#", with: "")
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        if h.count == 4 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let value = UInt64(h, radix: 16) else { return nil }
        if h.count == 8 {
            return DevColor(
                red: Double((value >> 24) & 0xFF) / 255,
                green: Double((value >> 16) & 0xFF) / 255,
                blue: Double((value >> 8) & 0xFF) / 255,
                alpha: Double(value & 0xFF) / 255
            )
        }
        return DevColor(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    static func parseRGB(_ s: String) -> DevColor? {
        let inner = s.replacingOccurrences(of: "rgba(", with: "")
            .replacingOccurrences(of: "rgb(", with: "")
            .replacingOccurrences(of: ")", with: "")
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3 else { return nil }
        let r = parseChannel(parts[0]) / 255
        let g = parseChannel(parts[1]) / 255
        let b = parseChannel(parts[2]) / 255
        let a = parts.count > 3 ? parseAlpha(parts[3]) : 1
        return DevColor(red: r, green: g, blue: b, alpha: a)
    }

    static func parseHSL(_ s: String) -> DevColor? {
        let inner = s.replacingOccurrences(of: "hsla(", with: "")
            .replacingOccurrences(of: "hsl(", with: "")
            .replacingOccurrences(of: ")", with: "")
        let parts = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3 else { return nil }
        let h = (Double(parts[0].replacingOccurrences(of: "deg", with: "")) ?? 0).truncatingRemainder(dividingBy: 360)
        let sat = parsePercent(parts[1])
        let light = parsePercent(parts[2])
        let a = parts.count > 3 ? parseAlpha(parts[3]) : 1
        return fromHSL(h: h < 0 ? h + 360 : h, s: sat, l: light, alpha: a)
    }

    static func parseOKLCH(_ s: String) -> DevColor? {
        let inner = s.replacingOccurrences(of: "oklch(", with: "")
            .replacingOccurrences(of: ")", with: "")
        let parts = inner.split(separator: " ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 3 else { return nil }
        let l = parsePercent(parts[0])
        let c = Double(parts[1]) ?? 0
        let h = (Double(parts[2].replacingOccurrences(of: "deg", with: "")) ?? 0).truncatingRemainder(dividingBy: 360)
        let a = parts.count > 3 && parts[3].hasPrefix("/") ? parseAlpha(String(parts[3].dropFirst())) : 1
        return fromOKLCH(l: l, c: c, h: h < 0 ? h + 360 : h, alpha: a)
    }

    private static func parseChannel(_ s: String) -> Double {
        if s.hasSuffix("%") { return (Double(s.dropLast()) ?? 0) / 100 * 255 }
        return Double(s) ?? 0
    }

    private static func parsePercent(_ s: String) -> Double {
        if s.hasSuffix("%") { return (Double(s.dropLast()) ?? 0) / 100 }
        return Double(s) ?? 0
    }

    private static func parseAlpha(_ s: String) -> Double {
        if s.hasSuffix("%") { return (Double(s.dropLast()) ?? 0) / 100 }
        return Double(s) ?? 1
    }

    // MARK: - Format outputs

    var hex: String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        if alpha < 1 {
            let a = Int((alpha * 255).rounded())
            return String(format: "#%02X%02X%02X%02X", r, g, b, a)
        }
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    var rgb: String {
        let r = Int((red * 255).rounded())
        let g = Int((green * 255).rounded())
        let b = Int((blue * 255).rounded())
        if alpha < 1 {
            return String(format: "rgba(%d, %d, %d, %.2f)", r, g, b, alpha)
        }
        return "rgb(\(r), \(g), \(b))"
    }

    var hsl: String {
        let (h, s, l) = toHSL()
        if alpha < 1 {
            return String(format: "hsla(%.0f, %.0f%%, %.0f%%, %.2f)", h, s * 100, l * 100, alpha)
        }
        return String(format: "hsl(%.0f, %.0f%%, %.0f%%)", h, s * 100, l * 100)
    }

    var oklch: String {
        let (l, c, h) = toOKLCH()
        if alpha < 1 {
            return String(format: "oklch(%.3f %.3f %.1f / %.2f)", l, c, h, alpha)
        }
        return String(format: "oklch(%.3f %.3f %.1f)", l, c, h)
    }

    /// All formats at once, for the copy menu.
    var allFormats: [(name: String, value: String)] {
        [("HEX", hex), ("RGB", rgb), ("HSL", hsl), ("OKLCH", oklch)]
    }

    // MARK: - HSL conversions

    func toHSL() -> (h: Double, s: Double, l: Double) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let l = (maxC + minC) / 2
        guard maxC != minC else { return (0, 0, l) }
        let d = maxC - minC
        let s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
        var h: Double
        switch maxC {
        case red:  h = (green - blue) / d + (green < blue ? 6 : 0)
        case green: h = (blue - red) / d + 2
        default:   h = (red - green) / d + 4
        }
        return (h * 60, s, l)
    }

    static func fromHSL(h: Double, s: Double, l: Double, alpha: Double = 1) -> DevColor {
        guard s > 0 else { return DevColor(red: l, green: l, blue: l, alpha: alpha) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let p = 2 * l - q
        let hNorm = h / 360
        func hue(_ t: Double) -> Double {
            var t = t
            if t < 0 { t += 1 }
            if t > 1 { t -= 1 }
            if t < 1/6 { return p + (q - p) * 6 * t }
            if t < 1/2 { return q }
            if t < 2/3 { return p + (q - p) * (2/3 - t) * 6 }
            return p
        }
        return DevColor(
            red: hue(hNorm + 1/3),
            green: hue(hNorm),
            blue: hue(hNorm - 1/3),
            alpha: alpha
        )
    }

    // MARK: - OKLCH conversions (via OKLab)

    func toOKLCH() -> (l: Double, c: Double, h: Double) {
        // sRGB → linear → LMS → OKLab → OKLCH
        func linear(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let lr = linear(red), lg = linear(green), lb = linear(blue)
        let l_ = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m_ = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s_ = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb
        let lRoot = cbrt(l_), mRoot = cbrt(m_), sRoot = cbrt(s_)
        let L = 0.2104542553 * lRoot + 0.7936177850 * mRoot - 0.0040720468 * sRoot
        let a = 1.9779984951 * lRoot - 2.4285922050 * mRoot + 0.4505937099 * sRoot
        let b = 0.0259040371 * lRoot + 0.7827717662 * mRoot - 0.8086757660 * sRoot
        let c = sqrt(a * a + b * b)
        var h = atan2(b, a) * 180 / .pi
        if h < 0 { h += 360 }
        return (L, c, h)
    }

    static func fromOKLCH(l: Double, c: Double, h: Double, alpha: Double = 1) -> DevColor {
        let hRad = h * .pi / 180
        let a = c * cos(hRad)
        let b = c * sin(hRad)
        let lRoot = l + 0.3963377774 * a + 0.2158037573 * b
        let mRoot = l - 0.1055613458 * a - 0.0638541728 * b
        let sRoot = l - 0.0894841775 * a - 1.2914855480 * b
        let l_ = lRoot * lRoot * lRoot
        let m_ = mRoot * mRoot * mRoot
        let s_ = sRoot * sRoot * sRoot
        let lr =  4.0767416621 * l_ - 3.3077115913 * m_ + 0.2309699292 * s_
        let lg = -1.2684380046 * l_ + 2.6097574011 * m_ - 0.3413193965 * s_
        let lb = -0.0041960863 * l_ - 0.7034186147 * m_ + 1.7076147010 * s_
        func gamma(_ c: Double) -> Double {
            c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1/2.4) - 0.055
        }
        return DevColor(red: gamma(lr), green: gamma(lg), blue: gamma(lb), alpha: alpha)
    }

    // MARK: - WCAG contrast

    /// Relative luminance per WCAG 2.x.
    var luminance: Double {
        func channel(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    func contrastRatio(against other: DevColor) -> Double {
        let l1 = luminance
        let l2 = other.luminance
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    // MARK: - SwiftUI

    var color: Color {
        Color(red: red, green: green, blue: blue, opacity: alpha)
    }

    var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    // MARK: - Named colors (subset of CSS named colors)

    private static let namedColors: [String: String] = [
        "black": "#000000", "white": "#FFFFFF", "red": "#FF0000",
        "green": "#008000", "blue": "#0000FF", "yellow": "#FFFF00",
        "cyan": "#00FFFF", "aqua": "#00FFFF", "magenta": "#FF00FF",
        "fuchsia": "#FF00FF", "gray": "#808080", "grey": "#808080",
        "orange": "#FFA500", "purple": "#800080", "pink": "#FFC0CB",
        "brown": "#A52A2A", "transparent": "#00000000",
        "rebeccapurple": "#663399", "tomato": "#FF6347",
        "coral": "#FF7F50", "salmon": "#FA8072", "gold": "#FFD700",
        "indigo": "#4B0082", "violet": "#EE82EE", "teal": "#008080",
        "navy": "#000080", "maroon": "#800000", "olive": "#808000",
        "lime": "#00FF00", "silver": "#C0C0C0", "turquoise": "#40E0D0",
    ]
}
