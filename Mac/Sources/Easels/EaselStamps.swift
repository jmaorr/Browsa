import SwiftUI

/// A reaction stuck on the canvas. Kept as its name: one of Browsa's, or an emoji.
struct EaselStamp: View {
    let name: String
    static let size: Double = 56
    static let ours = ["up", "one", "star", "ask", "down", "dot", "orb", "heart"]
    static let emoji = ["😂", "🙏", "🔥", "👀", "👌", "🎉", "👏", "💯"]
    static func isKnown(_ s: String) -> Bool { ours.contains(s) || s == "next" || s.count == 1 }
    static func title(_ s: String) -> String {
        switch s {
        case "up": String(localized: "Thumbs Up"); case "one": "+1"; case "star": String(localized: "Star"); case "ask": String(localized: "Question")
        case "down": String(localized: "Thumbs Down"); case "dot": String(localized: "Sticker"); case "orb", "next": "Browsa"; case "heart": String(localized: "Heart")
        default: s
        }
    }

    var body: some View {
        GeometryReader { g in
            let s = min(g.size.width, g.size.height), e = max(0.7, s * 0.035)
            face(s).frame(width: g.size.width, height: g.size.height)
                // The white edge of a sticker.
                .shadow(color: .white, radius: 0, x: e).shadow(color: .white, radius: 0, x: -e).shadow(color: .white, radius: 0, y: e).shadow(color: .white, radius: 0, y: -e)
                .shadow(color: .black.opacity(0.28), radius: s * 0.04, y: s * 0.025)
        }
        .accessibilityElement().accessibilityLabel(Text(verbatim: Self.title(name)))
    }

    @ViewBuilder private func face(_ s: CGFloat) -> some View {
        switch name {
        case "up": symbol("hand.thumbsup.fill", Color(red: 0.24, green: 0.66, blue: 0.38), s)
        case "down": symbol("hand.thumbsdown.fill", Color(red: 0.38, green: 0.55, blue: 0.95), s)
        case "star": symbol("star.fill", Color(red: 0.98, green: 0.76, blue: 0.2), s)
        case "heart": symbol("heart.fill", Color(red: 0.96, green: 0.42, blue: 0.4), s)
        case "one": Text(verbatim: "+1").font(.system(size: s * 0.6, weight: .black, design: .rounded)).foregroundStyle(Color(red: 0.55, green: 0.35, blue: 0.96))
        case "ask": Text(verbatim: "?").font(.system(size: s * 0.76, weight: .black, design: .rounded)).foregroundStyle(Color(red: 0.92, green: 0.38, blue: 0.18))
        // It took the place of another one, which was called "next".
        case "orb", "next": Image(nsImage: Self.orb).resizable().interpolation(.high).frame(width: s * 0.74, height: s * 0.74)
        case "dot":
            Circle().fill(Color(red: 0.96, green: 0.66, blue: 0.88))
                .overlay { Circle().fill(Color(red: 0.6, green: 0.35, blue: 0.55)).offset(x: s * 0.42, y: -s * 0.42).blendMode(.multiply) }.clipShape(.circle).frame(width: s * 0.72, height: s * 0.72)
        default: Text(verbatim: name).font(.system(size: s * 0.7))
        }
    }
    private func symbol(_ n: String, _ c: Color, _ s: CGFloat) -> some View { Image(systemName: n).font(.system(size: s * 0.62)).foregroundStyle(c) }

    private static let orb = Bundle.main.image(forResource: "chat-orb") ?? NSImage()
    private static var pointers: [String: NSImage] = [:]
    @MainActor static func pointer(_ name: String, width: CGFloat) -> PointerStyle {
        let w = min(max(width, 20), 110).rounded(), key = "\(name) \(w)"
        let image = pointers[key] ?? {
            let r = ImageRenderer(content: EaselStamp(name: name).frame(width: w, height: w).padding(4).opacity(0.85))
            r.scale = 2
            return r.nsImage ?? NSImage(size: NSSize(width: 1, height: 1))
        }()
        pointers[key] = image
        return .image(Image(nsImage: image), hotSpot: .center)
    }
}

/// A wheel of reactions, the emoji a click on its middle away.
struct EaselStampWheel: View {
    let pick: (String) -> Void
    @State private var showsEmoji = false
    @State private var over: Int?
    static let size: CGFloat = 236

    var body: some View {
        let all = showsEmoji ? EaselStamp.emoji : EaselStamp.ours, r = Self.size / 2
        ZStack {
            ForEach(all.indices, id: \.self) { i in
                let a = Double(i) * .pi / 4 - .pi / 2, wedge = Wedge(middle: a)
                Button { pick(all[i]) } label: {
                    wedge.fill(.primary.opacity(over == i ? 0.2 : 0.07))
                        .overlay { EaselStamp(name: all[i]).frame(width: 44, height: 44).scaleEffect(over == i && !Motion.reduced ? 1.2 : 1).offset(x: cos(a) * r * 0.7, y: sin(a) * r * 0.7) }
                        .contentShape(wedge)
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: EaselStamp.title(all[i]))).accessibilityLabel(Text(verbatim: EaselStamp.title(all[i])))
            }
            Button { withAnimation(Motion.bouncy) { showsEmoji.toggle(); over = nil } } label: {
                ZStack {
                    Circle().fill(.primary.opacity(over == -1 ? 0.2 : 0.07))
                    ForEach(0..<4, id: \.self) { i in
                        EaselStamp(name: (showsEmoji ? EaselStamp.ours : EaselStamp.emoji)[[0, 2, 3, 7][i]]).frame(width: 27, height: 27)
                            .offset(x: [-12, 12, -12, 12][i], y: [-12, -12, 12, 12][i])
                    }
                }
                .frame(width: 78, height: 78).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(showsEmoji ? "Stickers" : "Emoji").accessibilityLabel(showsEmoji ? Text("Stickers") : Text("Emoji"))
        }
        .frame(width: Self.size, height: Self.size)
        // By where the pointer is. Hovering goes by a view's box, whatever its shape, and each slice's box is the whole wheel.
        .onContinuousHover { phase in
            var now: Int?
            if case .active(let p) = phase {
                let x = p.x - r, y = p.y - r, far = hypot(x, y)
                if far <= 39 { now = -1 } else if far >= 45, far <= r { now = (Int(((atan2(y, x) + .pi / 2) / (.pi / 4)).rounded()) + 8) % 8 }
            }
            if now != over { withAnimation(Motion.quick) { over = now } }
        }
        .padding(8).glassEffect(.regular, in: .circle)
        .environment(\.layoutDirection, .leftToRight)
    }

    private struct Wedge: Shape {
        let middle: Double
        func path(in rect: CGRect) -> Path {
            let c = CGPoint(x: rect.midX, y: rect.midY), out = rect.width / 2, inside = 45.0, half = Double.pi / 8
            // The same gap all the way along, not one that widens.
            let a = 2.5 / out, b = 2.5 / inside
            var p = Path()
            p.addArc(center: c, radius: out, startAngle: .radians(middle - half + a), endAngle: .radians(middle + half - a), clockwise: false)
            p.addArc(center: c, radius: inside, startAngle: .radians(middle + half - b), endAngle: .radians(middle - half + b), clockwise: true)
            p.closeSubpath()
            return p
        }
    }
}
