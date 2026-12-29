import AppKit
import SwiftUI

/// An easel's colours, kept as a number: 0 to 5 are Browsa's, then black, grey and white, and one of your own is its
/// red, green and blue above `custom`.
enum EaselColor {
    static let all: [Color] = [.yellow, .pink, .blue, .green, .orange, .purple]
    private static let plain: [Color] = [Color(white: 0.07), Color(white: 0.56), Color(white: 1)]
    private static let custom = 0x100_0000
    /// What the bar offers.
    static let choices = 0..<(all.count + plain.count)

    static func of(_ i: Int) -> Color {
        if isCustom(i) { return Color(nsColor: rgb(i)) }
        if choices.contains(i), i >= all.count { return plain[i - all.count] }
        return all[((i % all.count) + all.count) % all.count]
    }

    static func name(_ i: Int) -> String {
        switch i {
        case 0: String(localized: "Yellow"); case 1: String(localized: "Pink"); case 2: String(localized: "Blue")
        case 3: String(localized: "Green"); case 4: String(localized: "Orange"); case 5: String(localized: "Purple")
        case 6: String(localized: "Black"); case 7: String(localized: "Grey"); case 8: String(localized: "White")
        default: String(localized: "Custom Colour")
        }
    }

    // MARK: Your own

    static func isCustom(_ i: Int) -> Bool { (custom...custom + 0xFF_FFFF).contains(i) }
    static func custom(_ c: NSColor) -> Int {
        let c = c.usingColorSpace(.sRGB) ?? .black
        func part(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return custom + part(c.redComponent) << 16 + part(c.greenComponent) << 8 + part(c.blueComponent)
    }
    /// "#3A7BD5", "3a7bd5" or "38d".
    static func custom(hex: String) -> Int? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6, h.allSatisfy(\.isHexDigit), let v = Int(h, radix: 16) else { return nil }
        return custom + v
    }
    static func rgb(_ i: Int) -> NSColor {
        guard isCustom(i) else { return NSColor(of(i)).usingColorSpace(.sRGB) ?? .black }
        let v = i - custom
        return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    static func hex(_ i: Int) -> String { String(format: "%06X", custom(rgb(i)) - custom) }

    // MARK: As paper

    /// Behind words: Browsa's own are softened, one you chose exactly is used exactly.
    static func paper(_ i: Int, softer: Double) -> Color { all.indices.contains(i) ? of(i).mix(with: .white, by: softer) : of(i) }
    /// What reads on that paper.
    static func ink(on i: Int) -> Color { isDark(i) ? .white.opacity(0.94) : .black.opacity(0.85) }
    static func isDark(_ i: Int) -> Bool {
        guard isCustom(i) || (choices.contains(i) && i >= all.count) else { return false }
        let c = rgb(i)
        return c.redComponent * 0.299 + c.greenComponent * 0.587 + c.blueComponent * 0.114 < 0.52
    }

    /// A round swatch, for a menu.
    @MainActor static func swatch(_ i: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            let circle = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            NSColor(of(i)).setFill(); circle.fill()
            // Black and white show on a menu of either.
            if i >= all.count { NSColor.gray.withAlphaComponent(0.7).setStroke(); circle.lineWidth = 1; circle.stroke() }
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Every colour, and one of your own at the end. `pick` is told when you're done, so dragging is one step for Undo.
struct EaselColorRow: View {
    let shown: Int?
    let pick: (_ color: Int, _ isDone: Bool) -> Void
    @State private var picksCustom = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(EaselColor.choices, id: \.self) { i in BarSwatch(index: i, isPicked: i == shown) { pick(i, true) } }
            Button { picksCustom.toggle() } label: {
                let own = shown.flatMap { EaselColor.isCustom($0) ? $0 : nil }
                Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)).frame(width: 14, height: 14)
                    .overlay { if let own { Circle().fill(EaselColor.of(own)).padding(2.5) } }
                    .overlay { if own != nil { Circle().strokeBorder(Color.primary.opacity(0.7), lineWidth: 2).padding(-3) } }
                    .scaleEffect(hovering && own == nil && !Motion.reduced ? 1.4 : 1)
                    .frame(width: 24, height: 30).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            .help("Custom Colour").accessibilityLabel(Text("Custom Colour"))
            .popover(isPresented: $picksCustom, arrowEdge: .top) { EaselColorPicker(start: shown ?? 2, pick: pick) }
        }
    }
}

/// Any colour: how strong and how light on the square, which one on the strip, by its code, or from the screen.
struct EaselColorPicker: View {
    let start: Int
    let pick: (_ color: Int, _ isDone: Bool) -> Void
    @State private var hue = 0.0
    @State private var strength = 1.0
    @State private var light = 1.0
    @State private var code = ""
    @FocusState private var typing: Bool

    private var color: NSColor { NSColor(colorSpace: .sRGB, hue: hue, saturation: strength, brightness: light, alpha: 1) }

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { g in
                let s = g.size
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [.white, Color(nsColor: NSColor(colorSpace: .sRGB, hue: hue, saturation: 1, brightness: 1, alpha: 1))], startPoint: .leading, endPoint: .trailing))
                    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)) }
                    .overlay { knob(16).position(x: strength * s.width, y: (1 - light) * s.height) }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in strength = part(v.location.x, s.width); light = 1 - part(v.location.y, s.height); changed(false) }
                        .onEnded { _ in changed(true) })
                    .accessibilityElement().accessibilityLabel(Text("Strength and brightness"))
            }
            .frame(height: 130)
            GeometryReader { g in
                Capsule()
                    .fill(LinearGradient(colors: stride(from: 0.0, through: 1, by: 1.0 / 12).map { Color(nsColor: NSColor(colorSpace: .sRGB, hue: $0, saturation: 1, brightness: 1, alpha: 1)) },
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 12).frame(maxHeight: .infinity)
                    .overlay { knob(18, hueOnly: true).position(x: 9 + hue * (g.size.width - 18), y: 9) }
                    .contentShape(.rect)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in hue = part(v.location.x - 9, g.size.width - 18); changed(false) }
                        .onEnded { _ in changed(true) })
                    .accessibilityElement().accessibilityLabel(Text("Colour")).accessibilityValue(Text("Hue \(Int(hue * 360)) degrees"))
                    .accessibilityAdjustableAction { d in hue = min(max(hue + (d == .increment ? 0.03 : -0.03), 0), 1); changed(true) }
            }
            .frame(height: 18)
            HStack(spacing: 8) {
                Circle().fill(Color(nsColor: color)).overlay(Circle().strokeBorder(Color.primary.opacity(0.2))).frame(width: 24, height: 24)
                TextField("Code", text: $code).textFieldStyle(.plain).font(.system(size: 12, design: .monospaced))
                    .padding(.horizontal, 9).frame(height: 28).background(Color.primary.opacity(0.08), in: .rect(cornerRadius: 8, style: .continuous))
                    .focused($typing).onSubmit(typed).onChange(of: typing) { if !typing { typed() } }
                Button {
                    NSColorSampler().show { c in
                        guard let c = c?.usingColorSpace(.sRGB) else { return }
                        MainActor.assumeIsolated { take(c); changed(true) }
                    }
                } label: { Image(systemName: "eyedropper").font(.system(size: 13)).frame(width: 32, height: 28).modifier(BarHover()) }
                .buttonStyle(.plain).help("Pick from the Screen").accessibilityLabel(Text("Pick from the Screen"))
            }
        }
        .padding(12).frame(width: 236)
        // The square and the strip read the same way in every language.
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { take(EaselColor.rgb(start)); code = "#" + EaselColor.hex(start) }
    }

    private func knob(_ size: CGFloat, hueOnly: Bool = false) -> some View {
        Circle().fill(Color(nsColor: hueOnly ? NSColor(colorSpace: .sRGB, hue: hue, saturation: 1, brightness: 1, alpha: 1) : color))
            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5)).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            .frame(width: size, height: size).allowsHitTesting(false)
    }

    private func part(_ v: CGFloat, _ of: CGFloat) -> Double { Double(min(max(v / max(of, 1), 0), 1)) }

    private func take(_ c: NSColor) {
        // A grey has no hue of its own: the strip stays where it was.
        if c.saturationComponent > 0.01, c.brightnessComponent > 0.01 { hue = c.hueComponent }
        strength = c.saturationComponent; light = c.brightnessComponent
    }

    private func changed(_ done: Bool) {
        let i = EaselColor.custom(color)
        code = "#" + EaselColor.hex(i)
        pick(i, done)
    }

    private func typed() {
        let now = EaselColor.custom(color)
        guard let i = EaselColor.custom(hex: code) else { code = "#" + EaselColor.hex(now); return }
        guard i != now else { return }
        take(EaselColor.rgb(i)); code = "#" + EaselColor.hex(i); pick(i, true)
    }
}
