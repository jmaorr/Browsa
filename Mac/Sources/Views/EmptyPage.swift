import SwiftUI
import BrowserCore

/// Nothing open in this Space: Browsa's orb rising out of the corner of the page, in the Space's colours. It swells
/// toward the pointer, and all over while the command bar is open.
struct EmptyPage: View {
    @Environment(Browser.self) private var browser
    @State private var pointer: CGPoint?

    var body: some View {
        let space = browser.currentSpace
        GeometryReader { proxy in
            let size = proxy.size
            let narrow = size.width < 560
            ZStack(alignment: narrow ? .topLeading : .bottomLeading) {
                // Three quarters of it in view, whatever the shape of the page.
                let radius = max(min(size.height * 0.60, size.width * 0.44), 60)
                OrbView(center: CGPoint(x: size.width - radius * 0.42, y: size.height - radius * 0.34), radius: radius, pointer: pointer, isAwake: browser.commandBar != nil, colors: SpacePalette.swatch(for: space))
                VStack(alignment: .leading, spacing: 14) {
                    Label {
                        Text(space.name).lineLimit(1)
                    } icon: {
                        Image(systemName: space.symbol).foregroundStyle(SpacePalette.color(for: space))
                    }
                    .font(.system(size: narrow ? 20 : 26, weight: .semibold))
                    Button { browser.showCommandBar(.newTab) } label: {
                        HStack(spacing: 6) {
                            Text("New Tab")
                            if let key = Shortcuts.shared.display(.newTab) { Text(key).foregroundStyle(.secondary) }
                        }
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                }
                .padding(narrow ? 24 : 36)
                // The floating address bar opens over the top.
                .padding(.top, narrow ? 44 : 0)
            }
            .frame(width: size.width, height: size.height, alignment: narrow ? .topLeading : .bottomLeading)
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active(let at) = phase { pointer = ReadingDirection.point(at, in: size.width) } else { pointer = nil }
            }
        }
        .clipped()
    }
}

/// The orb, drawn by `emptyOrb`. It only moves while there's something to see: once nobody has touched it for a
/// while it slows to a stop and stops drawing, and it doesn't move behind another app.
struct OrbView: View {
    let center: CGPoint
    let radius: CGFloat
    var pointer: CGPoint?
    let isAwake: Bool
    /// The Space's colours, one to three. The first is the orb's body; any others are in its highlights.
    let colors: [Color]
    /// Which orb.
    var shape = OrbShape.emptySpace
    /// The highest place on the run of colours it reaches, where that isn't the shape's own (`OrbShape.form`).
    var light: Double?
    /// How far a single colour's highlights turn round the wheel. See `OrbColors.ramp`.
    var highlights = 0.4
    /// How far its middle sinks into the deeper colours, 0 to 1, for words to sit on.
    var calm = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.self) private var environment
    @State private var motion = OrbMotion()
    @State private var isResting = false

    var body: some View {
        let ramp = ramp, form = shape.form
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || isResting || activeState == .inactive)) { context in
            let now = motion.step(to: context.date, shape: shape, pointer: pointer, isAwake: isAwake, isStill: reduceMotion || activeState == .inactive)
            Rectangle().colorEffect(ShaderLibrary.emptyOrb(
                .float2(CGPoint(x: center.x, y: center.y + radius * 0.30 * (1 - now.shown))), .float(radius), .float(now.turn),
                .float4(shape.seed[0], shape.seed[1], shape.seed[2], shape.seed[3]),
                .float4(form[0], form[1], form[2], form[3]), .float4(form[4], light ?? form[5], form[6], form[7]),
                .float2(now.pointer), .float(now.reach), .float(now.wake), .float(calm), .float(now.shown), .floatArray(ramp)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // Starts over with every move of the pointer.
        .task(id: Activity(pointer: pointer, isAwake: isAwake)) {
            isResting = false
            try? await Task.sleep(for: .seconds(OrbMotion.restsAfter))
            if !Task.isCancelled { isResting = true }
        }
    }

    private var ramp: [Float] { Self.ramp(colors, highlights: highlights, in: environment) }

    /// `OrbColors.ramp` as the shaders take it.
    static func ramp(_ colors: [Color], highlights: Double = 0.4, in environment: EnvironmentValues) -> [Float] {
        let rgb = colors.map { color in
            let c = color.resolve(in: environment)
            return SpaceRGB(red: Double(c.red), green: Double(c.green), blue: Double(c.blue))
        }
        guard let first = rgb.first else { return [] }
        return OrbColors.ramp(from: first, blend: Array(rgb.dropFirst()), turn: highlights).flatMap { [Float($0.red), Float($0.green), Float($0.blue)] }
    }

    private struct Activity: Equatable { let pointer: CGPoint?; let isAwake: Bool }
}

/// Where the orb is in its movement. Everything in it eases to where it's going, so the liquid trails the
/// pointer like something thick. Not observed: it's stepped by the drawing itself.
@MainActor
private final class OrbMotion {
    static let restsAfter = 24.0
    /// How many of the orb's seconds pass in one of ours.
    private static let speed = 0.5

    /// The orb's seconds since it was first seen.
    private var run = 0.0
    private(set) var pointer = CGPoint.zero
    private(set) var reach = 0.0
    private(set) var wake = 0.0
    private(set) var shown = 0.0
    private var last: Date?
    private var lastTarget: CGPoint?
    private var quiet = 0.0

    func step(to date: Date, shape: OrbShape, pointer target: CGPoint?, isAwake: Bool, isStill: Bool)
        -> (turn: Double, pointer: CGPoint, reach: Double, wake: Double, shown: Double) {
        // First seen at its best moment. The simple ones don't loop, so they go out and back.
        func turn() -> Double {
            let most = OrbShape.period / 2
            return 2 * .pi * (shape.moment + (shape.form[7] > 0.5 ? run : most * sin(run / most))) / OrbShape.period
        }
        if isStill {
            // Reduce Motion, or behind another app (where it's drawn once): no movement, and nothing follows the pointer.
            shown = 1
            return (turn(), pointer, 0, isAwake ? 1 : 0, 1)
        }
        let dt = min(max(last.map { date.timeIntervalSince($0) } ?? 0, 0), 0.1)
        last = date
        quiet = target == lastTarget && !isAwake ? quiet + dt : 0
        lastTarget = target
        // Slows down before it stops.
        let pace = (1 + 1.2 * wake) * min(max((Self.restsAfter - quiet) / 6, 0), 1)
        run += dt * pace * Self.speed
        if let target {
            // The swell starts where the pointer comes in, and follows it from there.
            let follow = reach < 0.02 ? 1 : 1 - exp(-dt * 4.5)
            pointer = CGPoint(x: pointer.x + (target.x - pointer.x) * follow, y: pointer.y + (target.y - pointer.y) * follow)
        }
        reach += ((target == nil ? 0 : 1) - reach) * (1 - exp(-dt * 2.4))
        wake += ((isAwake ? 1 : 0) - wake) * (1 - exp(-dt * 2.4))
        shown += (1 - shown) * (1 - exp(-dt * 3.2))
        if shown > 0.999 { shown = 1 }
        return (turn(), pointer, reach, wake, shown)
    }
}
