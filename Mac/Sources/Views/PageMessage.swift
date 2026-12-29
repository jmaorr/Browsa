import SwiftUI
import BrowserCore

/// Said in place of a page, when it can't load or is somewhere else: the app icon's orb, with
/// the words inside. New Tab's orb sits in the corner of an empty Space (`EmptyPage`).
struct PageMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    /// The page's address, or its title.
    var subject: String?
    var note: String?
    /// The orb's colour. Nil is the Space's own.
    var tint: Color?
    /// Something is on its way: the liquid rises.
    var isBusy = false
    @ViewBuilder let actions: Actions

    @Environment(Browser.self) private var browser

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            // In a narrow pane the edge runs off the sides, and the words stay inside it.
            let radius = min(max(min(size.width, size.height) * 0.43, 225), 350)
            ZStack {
                OrbView(center: CGPoint(x: size.width / 2, y: size.height / 2), radius: radius, isAwake: isBusy,
                        colors: tint.map { [$0] } ?? SpacePalette.swatch(for: browser.currentSpace), shape: .pageMessage, light: 0.9, highlights: 0.6, calm: 0.78)
                words(radius: radius)
                    .frame(maxWidth: min(radius * 1.24, max(size.width - 40, 0)))
            }
            .frame(width: size.width, height: size.height)
        }
        .clipped()
        // The failed page is still underneath.
        .background(Color(nsColor: .textBackgroundColor))
    }

    /// White on the orb's deep middle, in light mode too.
    private func words(radius: CGFloat) -> some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .symbolEffect(.pulse, isActive: isBusy)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 26, weight: .semibold))
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.system(size: 14))
                .foregroundStyle(.primary.opacity(0.88))
                .padding(.top, 8)
            if let subject, !subject.isEmpty {
                Text(subject)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.72))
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
                    .foregroundStyle(.primary.opacity(0.72))
                    .padding(.top, 14)
                    // The orb is narrower down here.
                    .frame(maxWidth: radius)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .environment(\.colorScheme, .dark)
    }
}
