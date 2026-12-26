import SwiftUI
import BrowserCore

/// Nothing open in this Space: Browsa's orb rising out of the corner of the page, in the Space's colour. The
/// app icon's liquid heat wakes in it around the pointer, and all over while the command bar is open.
struct EmptyPage: View {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme
    @State private var pointer: CGPoint?

    var body: some View {
        let space = browser.currentSpace
        GeometryReader { proxy in
            let size = proxy.size
            let narrow = size.width < 560
            ZStack(alignment: narrow ? .topLeading : .bottomLeading) {
                EmptyOrbView(size: size, pointer: pointer, isAwake: browser.commandBar != nil,
                             tint: SpacePalette.color(for: space), isDark: scheme == .dark, isPrivate: space.isPrivate)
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
struct EmptyOrbView: View {
    let size: CGSize
    let pointer: CGPoint?
    let isAwake: Bool
    let tint: Color
    let isDark: Bool
    let isPrivate: Bool
    /// Rising along the bottom edge instead of out of the corner, clear of what's in the middle of the page.
    var isHorizon = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.self) private var environment
    @State private var motion = OrbMotion()
    @State private var isResting = false

    var body: some View {
        // Three quarters of it in view, whatever the shape of the page.
        let radius = isHorizon ? max(size.width * 0.72, 60) : max(min(size.height * 0.60, size.width * 0.44), 60)
        let center = isHorizon ? CGPoint(x: size.width / 2, y: size.height + radius - min(size.height * 0.2, radius * 0.4))
            : CGPoint(x: size.width - radius * 0.42, y: size.height - radius * 0.34)
        let c = tint.resolve(in: environment)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || isResting || activeState == .inactive)) { context in
            let now = motion.step(to: context.date, pointer: pointer, home: center, isAwake: isAwake, isStill: reduceMotion || activeState == .inactive)
            Rectangle().colorEffect(ShaderLibrary.emptyOrb(
                .float2(CGPoint(x: center.x, y: center.y + radius * 0.30 * (1 - now.shown))), .float(radius), .float(now.time),
                .float2(now.pointer), .float(now.wake), .float3(c.red, c.green, c.blue),
                .float(isDark ? 1 : 0), .float(isPrivate ? 0 : 1), .float(now.shown)))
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

    private struct Activity: Equatable { let pointer: CGPoint?; let isAwake: Bool }
}

/// Where the orb is in its movement. Everything in it eases to where it's going, so the warmth trails the
/// pointer like something thick. Not observed: it's stepped by the drawing itself.
@MainActor
private final class OrbMotion {
    static let restsAfter = 24.0

    private(set) var time = Double.random(in: 0...400)
    private(set) var pointer: CGPoint?
    private(set) var wake = 0.0
    private(set) var shown = 0.0
    private var last: Date?
    private var lastTarget: CGPoint?
    private var quiet = 0.0

    func step(to date: Date, pointer target: CGPoint?, home: CGPoint, isAwake: Bool, isStill: Bool)
        -> (time: Double, pointer: CGPoint, wake: Double, shown: Double) {
        // Far off the page when there's no pointer, so its warmth fades by moving away.
        let aim = target ?? CGPoint(x: home.x * 2.2, y: home.y * 2.4)
        if isStill {
            // Reduce Motion, or behind another app (where it's drawn once): no movement, and no warmth following the pointer.
            shown = 1
            return (time, CGPoint(x: home.x * 2.2, y: home.y * 2.4), isAwake ? 0.5 : 0, 1)
        }
        let dt = min(max(last.map { date.timeIntervalSince($0) } ?? 0, 0), 0.1)
        last = date
        quiet = target == lastTarget && !isAwake ? quiet + dt : 0
        lastTarget = target
        // Slows down before it stops.
        time += dt * (1 + 1.6 * wake) * min(max((Self.restsAfter - quiet) / 6, 0), 1)
        let from = pointer ?? aim
        let follow = 1 - exp(-dt * (target == nil ? 1.2 : 4.5))
        pointer = CGPoint(x: from.x + (aim.x - from.x) * follow, y: from.y + (aim.y - from.y) * follow)
        wake += ((isAwake ? 0.85 : 0) - wake) * (1 - exp(-dt * 2.4))
        shown += (1 - shown) * (1 - exp(-dt * 3.2))
        if shown > 0.999 { shown = 1 }
        return (time, pointer ?? aim, wake, shown)
    }
}
