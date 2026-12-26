import SwiftUI
import BrowserCore

/// The orb of the app icon, small and awake: an AI is thinking. Its colours flow while it works; still with
/// Reduce Motion, while paused, and behind another app.
struct ThinkingOrb: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    var size: CGFloat = 24
    var isPaused = false
    @State private var clock = GlowClock()
    private static let art = Bundle.main.image(forResource: "chat-orb") ?? NSImage()

    var body: some View {
        let still = reduceMotion || isPaused || activeState == .inactive
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: still)) { context in
            let t = clock.advance(to: context.date, speed: still ? 0 : 1)
            Image(nsImage: Self.art).resizable().interpolation(.high)
                .frame(width: size, height: size)
                .layerEffect(ShaderLibrary.iconOrb(.float(size), .float(t * 1.6)), maxSampleOffset: CGSize(width: size, height: size))
        }
        .frame(width: size, height: size)
        .saturation(isPaused ? 0.4 : 1)
        .shadow(color: .orange.opacity(isPaused ? 0 : 0.35), radius: size * 0.22)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
