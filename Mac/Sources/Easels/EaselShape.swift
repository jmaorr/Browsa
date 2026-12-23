import SwiftUI

/// A shape on an easel. Double-click it to type inside.
enum EaselShape: String, Codable, CaseIterable, Identifiable {
    case square, rounded, circle, triangle, diamond, hexagon, star, bubble
    var id: Self { self }

    var symbol: String {
        switch self {
        case .square: "square"; case .rounded: "app"; case .circle: "circle"; case .triangle: "triangle"
        case .diamond: "diamond"; case .hexagon: "hexagon"; case .star: "star"; case .bubble: "bubble.left"
        }
    }
    var name: LocalizedStringKey {
        switch self {
        case .square: "Rectangle"; case .rounded: "Rounded Rectangle"; case .circle: "Circle"; case .triangle: "Triangle"
        case .diamond: "Diamond"; case .hexagon: "Hexagon"; case .star: "Star"; case .bubble: "Speech Bubble"
        }
    }
    var size: CGSize {
        switch self {
        case .square, .rounded, .bubble: CGSize(width: 200, height: 130)
        case .circle, .star: CGSize(width: 170, height: 170)
        case .triangle, .diamond, .hexagon: CGSize(width: 190, height: 165)
        }
    }

    /// Where words fit inside, as parts of its size: from the left, top, right and bottom.
    var room: (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch self {
        case .square, .rounded: (0, 0, 0, 0)
        case .circle: (0.13, 0.13, 0.13, 0.13)
        case .triangle: (0.24, 0.46, 0.24, 0.02)
        case .diamond: (0.22, 0.22, 0.22, 0.22)
        case .hexagon: (0.14, 0.06, 0.14, 0.06)
        case .star: (0.28, 0.34, 0.28, 0.24)
        case .bubble: (0, 0, 0, 0.18)
        }
    }

    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        func corners(_ points: [CGPoint]) -> Path { Path { p in p.addLines(points); p.closeSubpath() } }
        let round = min(18, min(r.width, r.height) / 3)
        switch self {
        case .square: return Path(r)
        case .rounded: return Path(roundedRect: r, cornerRadius: round, style: .continuous)
        case .circle: return Path(ellipseIn: r)
        case .triangle: return corners([at(0.5, 0), at(1, 1), at(0, 1)])
        case .diamond: return corners([at(0.5, 0), at(1, 0.5), at(0.5, 1), at(0, 0.5)])
        case .hexagon: return corners([at(0.24, 0), at(0.76, 0), at(1, 0.5), at(0.76, 1), at(0.24, 1), at(0, 0.5)])
        case .star:
            // Stretched to touch all four sides, as the others do.
            let points = (0..<10).map { i -> CGPoint in
                let a = Double(i) * .pi / 5 - .pi / 2, d = i % 2 == 0 ? 1 : 0.45
                return CGPoint(x: cos(a) * d, y: sin(a) * d)
            }
            let wide = cos(Double.pi / 10), low = cos(Double.pi / 5)
            return corners(points.map { at(0.5 + $0.x / wide / 2, ($0.y + 1) / (1 + low)) })
        case .bubble:
            let body = CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.82)
            return Path(roundedRect: body, cornerRadius: min(round, body.height / 3), style: .continuous)
                .union(corners([at(0.16, 0.7), at(0.4, 0.7), at(0.14, 1)]))
        }
    }
}

extension EaselShape {
    struct Outline: Shape {
        let shape: EaselShape
        func path(in rect: CGRect) -> Path { shape.path(in: rect) }
    }
    var outline: Outline { Outline(shape: self) }
}

/// Every shape as it will look, in the colour picked, with its colour and fill underneath.
struct EaselShapePicker: View {
    /// The one it is now, for a shape that's already there.
    var current: EaselShape?
    let color: Int
    let isOutline: Bool
    let pick: (EaselShape) -> Void
    let recolor: (Int, Bool) -> Void
    let setOutline: (Bool) -> Void

    var body: some View {
        VStack(spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(60), spacing: 4), count: 4), spacing: 4) {
                ForEach(EaselShape.allCases) { s in
                    Tile(shape: s, color: color, isOutline: isOutline, isPicked: s == current) { pick(s) }
                }
            }
            Divider()
            EaselColorRow(shown: color, pick: recolor)
            HStack(spacing: 4) {
                fill(false, "Filled")
                fill(true, "Outline")
            }
        }
        .padding(12).frame(width: 276)
    }

    private func fill(_ outline: Bool, _ help: LocalizedStringKey) -> some View {
        Button { setOutline(outline) } label: {
            HStack(spacing: 7) {
                EaselShapeLook(shape: .rounded, color: color, isOutline: outline, line: 1.5).frame(width: 13, height: 13)
                Text(help).font(.system(size: 12, weight: .medium))
            }
            .frame(maxWidth: .infinity).frame(height: 28).modifier(BarHover(isOn: outline == isOutline))
        }
        .buttonStyle(.plain).accessibilityAddTraits(outline == isOutline ? .isSelected : [])
    }

    private struct Tile: View {
        let shape: EaselShape
        let color: Int
        let isOutline: Bool
        let isPicked: Bool
        let pick: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: pick) {
                EaselShapeLook(shape: shape, color: color, isOutline: isOutline, line: isOutline ? 2 : 1)
                    .frame(width: 38 * min(1, shape.size.width / shape.size.height), height: 38 * min(1, shape.size.height / shape.size.width))
                    .scaleEffect(hovering && !Motion.reduced ? 1.12 : 1)
                    .frame(width: 60, height: 56)
                    .background(Color.primary.opacity(isPicked ? 0.18 : hovering ? 0.12 : 0), in: .rect(cornerRadius: 10, style: .continuous))
                    .contentShape(.rect(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { h in withAnimation(Motion.snappy) { hovering = h } }
            .help(Text(shape.name)).accessibilityLabel(Text(shape.name)).accessibilityAddTraits(isPicked ? .isSelected : [])
        }
    }
}

/// The shape itself, on the canvas and in the picker.
struct EaselShapeLook: View {
    let shape: EaselShape
    let color: Int
    let isOutline: Bool
    var line: CGFloat?

    var body: some View {
        let paper = EaselColor.of(color)
        ZStack {
            if !isOutline { shape.outline.fill(EaselColor.paper(color, softer: 0.4)) }
            shape.outline.stroke(isOutline ? paper : paper.mix(with: EaselColor.isDark(color) ? .white : .black, by: EaselColor.isDark(color) ? 0.3 : 0.12), style: StrokeStyle(lineWidth: line ?? (isOutline ? 3 : 1.5), lineJoin: .round))
        }
    }
}
