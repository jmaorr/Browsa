import BrowserCore
import SwiftUI

/// A space's colours on a wheel: one to three points, blended in the order the line joins them.
/// Round the wheel is the colour, out from the middle is how strong it is.
struct SpaceColourWheel: View {
    @Binding var points: [ThemePoint]
    var grain: Double = 0
    let save: () -> Void
    /// The point − takes away: the last one touched.
    @State private var chosen = 0
    @State private var dragging = false

    private static let handle: CGFloat = 24

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let centre = CGPoint(x: geo.size.width / 2, y: side / 2)
            let radius = side / 2
            ZStack {
                wheel
                    .frame(width: side, height: side)
                    .position(centre)
                Path { path in
                    for (i, point) in points.enumerated() {
                        let place = spot(point, centre, radius)
                        if i == 0 { path.move(to: place) } else { path.addLine(to: place) }
                    }
                }
                .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.25), radius: 1)
                ForEach(points.indices, id: \.self) { i in
                    handle(i).position(spot(points[i], centre, radius))
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if !dragging {
                        dragging = true
                        // The nearest point comes along, so a click anywhere moves one there.
                        chosen = points.indices.min { distance(points[$0], g.startLocation, centre, radius) < distance(points[$1], g.startLocation, centre, radius) } ?? 0
                    }
                    guard points.indices.contains(chosen) else { return }
                    points[chosen] = point(at: g.location, centre, radius)
                }
                .onEnded { _ in dragging = false; save() })
        }
        // The colour wheel reads the same way round in every language.
        .environment(\.layoutDirection, .leftToRight)
        .overlay(alignment: .bottomLeading) {
            button("minus", "Remove Colour", isOn: points.count > 1) {
                points.remove(at: min(chosen, points.count - 1))
                chosen = max(0, min(chosen, points.count - 1))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            button("plus", "Add Colour", isOn: points.count < SpaceColors.mostColours) {
                let last = points[points.count - 1]
                points.append(ThemePoint(hue: (last.hue + 55).truncatingRemainder(dividingBy: 360), strength: max(last.strength, 0.5)))
                chosen = points.count - 1
            }
        }
    }

    private var wheel: some View {
        Circle()
            .fill(AngularGradient(colors: stride(from: 0.0, through: 360, by: 15).map {
                Color(nsColor: SpacePalette.hsl($0, SpaceColors.fullSaturation, 0.58))
            }, center: .center))
            .overlay {
                Circle().fill(RadialGradient(colors: [Color(white: 0.58), Color(white: 0.58).opacity(0)], center: .center, startRadius: 0, endRadius: 100))
            }
            .overlay { SurfaceGrain(amount: grain).clipShape(.circle) }
            // Light from the top left, as on the orb.
            .overlay { Circle().fill(RadialGradient(colors: [.white.opacity(0.28), .clear], center: UnitPoint(x: 0.3, y: 0.2), startRadius: 0, endRadius: 90)).allowsHitTesting(false) }
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
    }

    private func handle(_ i: Int) -> some View {
        Circle()
            .fill(Color(nsColor: SpacePalette.hsl(points[i].hue, points[i].saturation, 0.58)))
            .overlay(Circle().strokeBorder(.white, lineWidth: 3))
            .frame(width: Self.handle, height: Self.handle)
            .overlay { if i == chosen, points.count > 1 { Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5).padding(-4) } }
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .accessibilityElement()
            .accessibilityLabel("Colour \(i + 1)")
            .accessibilityValue("Hue \(Int(points[i].hue)) degrees")
            .accessibilityAdjustableAction { direction in
                points[i].hue = (points[i].hue + (direction == .increment ? 10 : 350)).truncatingRemainder(dividingBy: 360)
                save()
            }
    }

    private func button(_ symbol: String, _ help: LocalizedStringKey, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(Motion.snappy) { action() }
            save()
        } label: {
            Image(systemName: symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(.black.opacity(0.25), in: .circle).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(HoverGrow(isOff: !isOn))
        .opacity(isOn ? 1 : 0.4)
        .disabled(!isOn)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Between the wheel and its points

    private func spot(_ p: ThemePoint, _ centre: CGPoint, _ radius: CGFloat) -> CGPoint {
        let reach = (radius - Self.handle / 2) * min(1, max(0, p.strength)), angle = p.hue * .pi / 180
        return CGPoint(x: centre.x + cos(angle) * reach, y: centre.y + sin(angle) * reach)
    }

    private func distance(_ p: ThemePoint, _ to: CGPoint, _ centre: CGPoint, _ radius: CGFloat) -> CGFloat {
        let s = spot(p, centre, radius)
        return hypot(s.x - to.x, s.y - to.y)
    }

    private func point(at place: CGPoint, _ centre: CGPoint, _ radius: CGFloat) -> ThemePoint {
        let dx = place.x - centre.x, dy = place.y - centre.y
        let angle = atan2(dy, dx) * 180 / .pi
        return ThemePoint(hue: angle < 0 ? angle + 360 : angle, strength: min(1, hypot(dx, dy) / (radius - Self.handle / 2)))
    }
}

/// A space's colours laid out for a surface: flat for one, blended for more. Mostly downwards, so all of them show in
/// the narrow sidebar too.
struct SurfaceTint: View {
    let colours: [NSColor]

    var body: some View {
        // Always a gradient, so going from one colour to two blends instead of swapping views.
        LinearGradient(stops: stops, startPoint: UnitPoint(x: 0.2, y: 0), endPoint: UnitPoint(x: 0.45, y: 1))
    }

    private var stops: [Gradient.Stop] {
        // Three at all times, for the same reason.
        let three: [NSColor] = switch colours.count {
        case 0: [.gray, .gray, .gray]
        case 1: [colours[0], colours[0], colours[0]]
        case 2: [colours[0], colours[0].blended(withFraction: 0.5, of: colours[1]) ?? colours[0], colours[1]]
        default: Array(colours.prefix(3))
        }
        return three.enumerated().map { .init(color: Color(nsColor: $1), location: 0.05 + Double($0) * 0.45) }
    }
}
