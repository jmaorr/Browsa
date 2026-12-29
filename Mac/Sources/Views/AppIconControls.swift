import SwiftUI
import BrowserCore

/// Plays a pattern through its movement. Nothing is written while it plays: the views that move work out where it is
/// from the clock, so only they are redrawn.
@MainActor @Observable
final class OrbPlayer {
    private var startedAt: Date?

    var isPlaying: Bool { startedAt != nil }

    func play() { startedAt = .now }

    /// Where `design` has got to. It's `design.moment` when nothing is playing.
    func moment(of design: AppIconDesign, at date: Date) -> Double {
        guard let startedAt else { return design.moment }
        return design.moment(afterPlaying: max(date.timeIntervalSince(startedAt), 0))
    }

    /// Stops, leaving the design as it was before it played.
    func stop() { startedAt = nil }

    /// Stops, leaving the design where it had got to.
    func pause(_ design: inout AppIconDesign) {
        guard isPlaying else { return }
        design.moment = moment(of: design, at: .now)
        startedAt = nil
    }
}

/// A design's orb, moving while it's played.
struct PlayedOrb: View {
    let design: AppIconDesign
    let player: OrbPlayer

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying)) { context in
            OrbPicture(design: moved(to: player.moment(of: design, at: context.date)))
        }
    }

    private func moved(to moment: Double) -> AppIconDesign {
        var design = design
        design.moment = moment
        return design
    }
}

// MARK: The material

/// Controls moulded out of the panel itself: one soft surface, lit from the top left, that rises and dips.
struct Mould {
    let surface: Color
    let lit: Color
    let shade: Color
    /// The edge drawn round everything with Increase Contrast, where soft shadows alone aren't enough.
    let edge: Color

    init(design: AppIconDesign?, scheme: ColorScheme, contrast: ColorSchemeContrast) {
        let isDark = scheme == .dark
        let color = design?.body ?? SpaceRGB(hex: 0xF06A02)
        surface = Color(OrbColors.tinted(grey: isDark ? 0.165 : 0.905, toward: color, by: isDark ? 0.010 : 0.006))
        lit = .white.opacity(isDark ? 0.075 : 0.95)
        shade = isDark ? .black.opacity(0.55) : Color(OrbColors.tinted(grey: 0.42, toward: color, by: 0.02)).opacity(0.34)
        edge = contrast == .increased ? .primary.opacity(0.5) : .clear
    }

    func raised(_ shape: some InsettableShape, by depth: CGFloat) -> some View {
        shape.fill(surface
            .shadow(.drop(color: lit, radius: depth, x: -depth * 0.6, y: -depth * 0.6))
            .shadow(.drop(color: shade, radius: depth, x: depth * 0.6, y: depth * 0.6)))
            .overlay { shape.strokeBorder(edge) }
    }

    func sunken(_ shape: some InsettableShape, by depth: CGFloat) -> some View {
        shape.fill(surface
            .shadow(.inner(color: shade, radius: depth, x: depth * 0.6, y: depth * 0.6))
            .shadow(.inner(color: lit, radius: depth, x: -depth * 0.6, y: -depth * 0.6)))
            .overlay { shape.strokeBorder(edge) }
    }

    /// The shade a dip's rim throws on whatever fills it.
    func rim(_ shape: some InsettableShape, by depth: CGFloat) -> some View {
        shape.stroke(.black.opacity(0.30), lineWidth: depth)
            .blur(radius: depth * 0.7)
            .offset(x: depth * 0.4, y: depth * 0.4)
            .mask(shape)
            .allowsHitTesting(false)
    }
}

private struct MouldedButton: ButtonStyle {
    let mould: Mould

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 52, height: 52)
            .background {
                ZStack {
                    mould.raised(Circle(), by: 6).opacity(configuration.isPressed ? 0 : 1)
                    mould.sunken(Circle(), by: 4).opacity(configuration.isPressed ? 1 : 0)
                }
            }
            .contentShape(.circle)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: The controls

/// Changes the picked pattern: its moment, on a player, and how its liquid lies.
struct AppIconCustomiser: View {
    @Binding var design: AppIconDesign
    let player: OrbPlayer
    let mould: Mould

    var body: some View {
        VStack(spacing: 22) {
            playback
            HStack(spacing: 22) {
                LightTube(design: $design, mould: mould)
                    .frame(width: 104)
                VStack(spacing: 22) {
                    HStack(spacing: 22) {
                        MouldedDial(title: "Folds", value: value(\.folds, 0), range: AppIconDesign.foldsRange, own: own(0), colors: liquid, mould: mould)
                        MouldedDial(title: "Swirl", value: value(\.swirl, 1), range: AppIconDesign.swirlRange, own: own(1), colors: liquid, mould: mould)
                    }
                    HighlightsTrack(design: $design, mould: mould)
                }
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 14)
        .padding(.bottom, 26)
    }

    private var playback: some View {
        HStack(spacing: 16) {
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                if player.isPlaying { player.pause(&design) } else { player.play() }
            }
            .contentTransition(.symbolEffect(.replace))
            .keyboardShortcut(.space, modifiers: [])
            Scrubber(design: $design, player: player, mould: mould)
            Button("New Pattern", systemImage: "shuffle") {
                let wasPlaying = player.isPlaying
                player.pause(&design)
                design = AppIconDesign(shape: OrbShape.found(.random(in: 0...OrbShape.mostNumber)).id, color: design.color, highlights: design.highlights)
                if wasPlaying { player.play() }
            }
            .help("New Pattern")
        }
        .labelStyle(.iconOnly)
        .font(.system(size: 17, weight: .semibold))
        .buttonStyle(MouldedButton(mould: mould))
        .padding(14)
        .background { mould.raised(Capsule(), by: 9) }
    }

    private var liquid: [Color] { [Color(design.ramp[4]), Color(design.ramp[6])] }

    private func own(_ place: Int) -> Double { design.orb?.form[place] ?? 0 }

    /// A part of the form: the pattern's own until it's moved.
    private func value(_ change: WritableKeyPath<AppIconDesign, Double?>, _ place: Int) -> Binding<Double> {
        Binding { design[keyPath: change] ?? own(place) } set: { design[keyPath: change] = $0 }
    }
}

/// Where the pattern is in its movement, as liquid along a channel. Drag anywhere in it.
private struct Scrubber: View {
    @Binding var design: AppIconDesign
    let player: OrbPlayer
    let mould: Mould
    @State private var resumes: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let range = -AppIconDesign.mostMoment...AppIconDesign.mostMoment

    var body: some View {
        let colors = [Color(design.ramp[4]), Color(design.ramp[6])]
        GeometryReader { proxy in
            ZStack {
                mould.sunken(Capsule(), by: 5)
                TimelineView(.animation(paused: reduceMotion && !player.isPlaying)) { context in
                    let moment = player.moment(of: design, at: context.date)
                    Liquid(level: Self.range.fraction(of: moment), time: Liquid.time(context.date, isStill: reduceMotion), edge: .trailing)
                        .fill(LinearGradient(colors: colors, startPoint: .bottomTrailing, endPoint: .topLeading))
                }
                .clipShape(.capsule)
                mould.rim(Capsule(), by: 4)
            }
            .contentShape(.capsule)
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                if resumes == nil {
                    resumes = player.isPlaying
                    player.pause(&design)
                }
                design.moment = Self.range.value(at: drag.location.x / proxy.size.width)
            }.onEnded { _ in
                if resumes == true { player.play() }
                resumes = nil
            })
        }
        .frame(height: 44)
        .modifier(Adjustable(title: "Flow", value: $design.moment, range: Self.range))
    }
}

/// How light the orb is, as a tube of its liquid.
private struct LightTube: View {
    @Binding var design: AppIconDesign
    let mould: Mould
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var light: Binding<Double> { Binding { design.light ?? design.orb?.form[5] ?? 0 } set: { design.light = $0 } }

    var body: some View {
        let level = AppIconDesign.lightRange.fraction(of: light.wrappedValue)
        let colors = [Color(design.ramp[4]), Color(design.ramp[6])]
        VStack(spacing: 12) {
            GeometryReader { proxy in
                ZStack {
                    mould.sunken(Capsule(), by: 5)
                    // It never runs dry, so there's always something to take hold of.
                    TimelineView(.animation(paused: reduceMotion)) { context in
                        Liquid(level: 0.10 + 0.84 * level, time: Liquid.time(context.date, isStill: reduceMotion), edge: .top)
                            .fill(LinearGradient(colors: colors, startPoint: .bottom, endPoint: .top))
                    }
                    .clipShape(.capsule)
                    mould.rim(Capsule(), by: 4)
                }
                .contentShape(.capsule)
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    light.wrappedValue = AppIconDesign.lightRange.value(at: ((1 - drag.location.y / proxy.size.height) - 0.10) / 0.84)
                })
            }
            .frame(width: 50)
            Text("Light").font(.callout.weight(.medium))
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
        .background { mould.raised(.rect(cornerRadius: 34, style: .continuous), by: 9) }
        .modifier(Adjustable(title: "Light", value: light, range: AppIconDesign.lightRange))
    }
}

/// A knob to turn, with a ring of colour for how far round it is. Double-click puts it back to the pattern's own.
private struct MouldedDial: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let own: Double
    let colors: [Color]
    let mould: Mould
    /// Where the pointer was, as an angle, while it's being turned.
    @State private var held: Double?

    /// The part of a full turn it covers, with the gap at the bottom.
    private static let sweep = 0.75
    private static let size: CGFloat = 104

    var body: some View {
        let fraction = range.fraction(of: value)
        VStack(spacing: 8) {
            ZStack {
                mould.sunken(Circle(), by: 5)
                Circle().inset(by: 8).trim(from: 0, to: Self.sweep * fraction)
                    .stroke(AngularGradient(colors: colors, center: .center, startAngle: .zero, endAngle: .degrees(360 * Self.sweep)),
                            style: StrokeStyle(lineWidth: 7, lineCap: .round))
                    .rotationEffect(.degrees(90 + 180 * (1 - Self.sweep)))
                    .opacity(fraction > 0.002 ? 1 : 0)
                mould.raised(Circle(), by: 6).padding(18)
                Capsule().fill(colors[0]).frame(width: 4, height: 13).offset(y: -22).rotationEffect(.degrees(angle(fraction)))
            }
            .frame(width: Self.size, height: Self.size)
            .contentShape(.circle)
            .gesture(turning)
            .simultaneousGesture(TapGesture(count: 2).onEnded { withAnimation(Motion.snappy) { value = own } })
            Text(title).font(.callout.weight(.medium))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { mould.raised(.rect(cornerRadius: 34, style: .continuous), by: 9) }
        .modifier(Adjustable(title: title, value: $value, range: range))
    }

    /// From straight up, clockwise.
    private func angle(_ fraction: Double) -> Double { 360 * Self.sweep * (fraction - 0.5) }

    /// It turns by as much as the pointer goes round, wherever it was taken hold of.
    private var turning: some Gesture {
        DragGesture(minimumDistance: 1).onChanged { drag in
            func angle(_ p: CGPoint) -> Double { atan2(p.y - Self.size / 2, p.x - Self.size / 2) }
            let now = angle(drag.location), before = held ?? angle(drag.startLocation)
            held = now
            // Near the middle a small move is a big turn.
            guard hypot(drag.location.x - Self.size / 2, drag.location.y - Self.size / 2) > 8 else { return }
            let change = (now - before).remainder(dividingBy: 2 * .pi) / (2 * .pi * Self.sweep)
            value = range.value(at: range.fraction(of: value) + change)
        }.onEnded { _ in held = nil }
    }
}

/// What the crests turn to, along every colour they can be. In the middle they stay the one colour. Flame and Gold
/// come with theirs, so there it only shows them.
private struct HighlightsTrack: View {
    @Binding var design: AppIconDesign
    let mould: Mould

    private static let range = -1.0...1.0
    private static let thumb: CGFloat = 38

    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { proxy in
                let run = proxy.size.width - Self.thumb
                ZStack(alignment: .leading) {
                    mould.sunken(Capsule(), by: 4)
                    Capsule().inset(by: 5)
                        .fill(LinearGradient(colors: hasHighlights ? stride(from: -1.0, through: 1, by: 0.25).map(crest) : design.ramp[3...8].map { Color($0) }, startPoint: .leading, endPoint: .trailing))
                    if hasHighlights {
                        mould.raised(Circle(), by: 5)
                            .overlay { Circle().inset(by: 10).fill(crest(design.highlights)) }
                            .frame(width: Self.thumb, height: Self.thumb)
                            .offset(x: run * Self.range.fraction(of: design.highlights))
                    }
                }
                .contentShape(.capsule)
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    design.highlights = Self.range.value(at: (drag.location.x - Self.thumb / 2) / run)
                })
            }
            .frame(height: Self.thumb)
            Text("Highlights").font(.callout.weight(.medium)).foregroundStyle(hasHighlights ? .primary : .secondary)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 16)
        .background { mould.raised(.rect(cornerRadius: 34, style: .continuous), by: 9) }
        .modifier(Adjustable(title: "Highlights", value: $design.highlights, range: Self.range))
        .disabled(!hasHighlights)
    }

    private var hasHighlights: Bool { if case .rgb = design.color { true } else { false } }

    private func crest(_ highlights: Double) -> Color {
        Color(AppIconDesign(shape: design.shape, color: design.color, highlights: highlights).ramp[8])
    }
}

// MARK: Parts

/// Liquid filling a channel up to `level`. Its surface rolls gently by the clock, whatever the level is doing.
private struct Liquid: Shape {
    var level: Double
    var time: Double
    /// The way it fills: `.top` from the bottom, `.trailing` from the leading end.
    let edge: Edge

    static func time(_ date: Date, isStill: Bool) -> Double { isStill ? 0 : date.timeIntervalSinceReferenceDate }

    func path(in rect: CGRect) -> Path {
        let isUpright = edge == .top
        let length = isUpright ? rect.height : rect.width, across = isUpright ? rect.width : rect.height
        // The roll dies away at both ends, so full is full and empty is empty.
        let surface = length * level, height = min(1, surface / 4, (length - surface) / 4)
        var path = Path()
        func add(_ along: CGFloat, _ over: CGFloat) {
            let point = isUpright ? CGPoint(x: rect.minX + over, y: rect.maxY - along) : CGPoint(x: rect.minX + along, y: rect.minY + over)
            if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
        }
        add(0, 0)
        for step in 0...24 {
            let place = Double(step) / 24
            // Two slow swells going opposite ways, so it never quite repeats.
            let swell = 1.1 * sin(place * 3.6 - time * 1.3) + 0.6 * sin(place * 5.4 + time * 0.8)
            add(surface + height * swell, across * place)
        }
        add(0, across)
        path.closeSubpath()
        return path
    }
}

/// Arrow keys, and VoiceOver as a slider, for a control that's drawn by hand.
private struct Adjustable: ViewModifier {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .focusable(isEnabled, interactions: .activate)
            .onMoveCommand { direction in
                let step = direction == .right || direction == .up ? 0.04 : -0.04
                value = range.value(at: range.fraction(of: value) + step)
            }
            .accessibilityRepresentation { Slider(value: $value, in: range) { Text(title) } }
    }
}

private extension ClosedRange<Double> {
    func fraction(of value: Double) -> Double { Swift.min(Swift.max((value - lowerBound) / (upperBound - lowerBound), 0), 1) }
    func value(at fraction: Double) -> Double { lowerBound + (upperBound - lowerBound) * Swift.min(Swift.max(fraction, 0), 1) }
}
