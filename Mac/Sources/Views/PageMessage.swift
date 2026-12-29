import SwiftUI
import BrowserCore

/// Said in place of a page, when it can't load or is somewhere else. Browsa's orb has gone out: an eclipse, with the
/// words inside. Dark in light mode too, so it's never taken for a new tab (`EmptyPage`, where the orb is warm).
struct PageMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    /// The page's address, or its title.
    var subject: String?
    var note: String?
    /// The light at the edge, and the symbol.
    var tint = Color.white
    /// How much light is left at the edge.
    var light = 1.0
    /// Something is on its way: the light comes up.
    var isBusy = false
    @ViewBuilder let actions: Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // In a narrow pane the edge runs off the sides, and the words stay inside it.
            let radius = min(max(min(size.width, size.height) * 0.37, 260), 330)
            ZStack {
                Eclipse(tint: tint, radius: radius, strength: hasAppeared || reduceMotion ? light * (isBusy ? 1.6 : 1) : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 1.1), value: hasAppeared)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: isBusy)
                VStack(spacing: 0) {
                    Image(systemName: symbol)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(tint.opacity(0.9))
                        .symbolEffect(.pulse, isActive: isBusy)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.system(size: 26, weight: .semibold))
                        .padding(.top, 14)
                        .accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                        .padding(.top, 8)
                    if let subject, !subject.isEmpty {
                        Text(subject)
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .padding(.top, 8)
                    }
                    HStack(spacing: 10) { actions }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                        .padding(.top, 20)
                    if let note {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.top, 14)
                    }
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: min(radius * 1.32, max(size.width - 40, 0)))
            }
            .frame(width: size.width, height: size.height)
        }
        .clipped()
        // Going to another Space cross-fades from a still of the window, and the eclipse drops out of that still partway
        // through. This stays, so the failed page's empty white web view doesn't show under it.
        .background(.black)
        .environment(\.colorScheme, .dark)
        .onAppear { hasAppeared = true }
    }
}

/// Drawn once, and again only while its light changes.
private struct Eclipse: View, @MainActor Animatable {
    let tint: Color
    let radius: CGFloat
    var strength: Double
    @Environment(\.self) private var environment

    var animatableData: Double {
        get { strength }
        set { strength = newValue }
    }

    var body: some View {
        let c = tint.resolve(in: environment)
        GeometryReader { proxy in
            Rectangle().colorEffect(ShaderLibrary.eclipse(
                .float2(CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)), .float(radius),
                .float3(c.red, c.green, c.blue), .float(strength),
                // The bright place slides along the edge as the light comes up.
                .float(-2.75 + 0.55 * strength)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
