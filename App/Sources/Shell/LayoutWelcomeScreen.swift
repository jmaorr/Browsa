import SwiftUI

/// Why the layout is being asked about, which only changes the words and whether it can be put off.
enum LayoutWelcomeOccasion: String, Identifiable {
    /// The first thing a new person sees.
    case firstLaunch
    /// Someone who already uses Browsa, after the update that brought the choice.
    case newFeature
    /// Opened from Settings.
    case settings

    var id: String { rawValue }

    var eyebrow: LocalizedStringKey? { self == .newFeature ? "New in Browsa" : nil }
    var title: LocalizedStringKey {
        switch self {
        case .firstLaunch: "Welcome to Browsa"
        case .newFeature: "Browsa can now fill your screen"
        case .settings: "Choose your layout"
        }
    }
    var detail: LocalizedStringKey {
        switch self {
        case .firstLaunch: "First, choose how it fits your iPhone Duo. You can switch any time in Settings."
        case .newFeature: "Keep your buttons at the side, or give the page the full width. You can switch any time in Settings."
        case .settings: "Two ways to use Browsa on iPhone Duo."
        }
    }
    var action: LocalizedStringKey {
        switch self {
        case .firstLaunch: "Start Browsing"
        case .newFeature: "Continue"
        case .settings: "Done"
        }
    }
    var canCancel: Bool { self == .settings }
}

/// Asks how Browsa should use the iPhone Duo's screen. Fills the screen and stays until it's answered.
///
/// The picture acts out whichever layout is picked. Nothing changes in the app until the button is pressed.
struct LayoutWelcomeScreen: View {
    let occasion: LayoutWelcomeOccasion
    let showsClock: Bool
    /// Called with the answer, or nil if it was closed without one.
    let onFinish: (BrowsingLayout?) -> Void

    @State private var selection: BrowsingLayout
    /// The screen without the strips the system keeps clear, and how tall the top one is.
    @State private var size = CGSize(width: 466, height: 564)
    @State private var topInset: CGFloat = 0
    /// The heading and choices, which the picture leaves room for.
    @State private var wordsHeight: CGFloat = 270

    init(occasion: LayoutWelcomeOccasion, current: BrowsingLayout, showsClock: Bool, onFinish: @escaping (BrowsingLayout?) -> Void) {
        self.occasion = occasion
        self.showsClock = showsClock
        self.onFinish = onFinish
        // Someone new starts on the full page, which shows Browsa off best. Everyone else starts on what they have.
        _selection = State(initialValue: occasion == .firstLaunch ? .fullWidth : current)
    }

    /// Open, on its side: the picture gets most of the screen, with the choice beside it.
    private var isWide: Bool { size.width > 680 && size.width > size.height }
    /// Closed, the strip at the top is only there for the camera in its corner, so the picture uses it too.
    private var isClosed: Bool { size.width < 560 }
    private var height: CGFloat { size.height + (isClosed ? topInset : 0) }
    /// The button with the space round it, when it sits along the bottom.
    private static let buttonHeight: CGFloat = 80

    var body: some View {
        // A layout that changes in place, so folding the phone doesn't restart the picture.
        let arrangement = isWide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 34))
            : AnyLayout(VStackLayout(spacing: pictureGap))
        ScrollView {
            arrangement {
                LayoutDemo(layout: selection, showsClock: showsClock)
                    .frame(maxWidth: isWide ? .infinity : pictureWidth)
                VStack(spacing: isWide ? 26 : 20) {
                    LayoutWelcomeHeader(occasion: occasion, isLeading: isWide)
                        .modifier(LayoutArrival(delay: 0.25))
                    LayoutChoices(selection: $selection, isStacked: isWide)
                        .modifier(LayoutArrival(delay: 0.35))
                    if isWide {
                        LayoutContinueButton(title: occasion.action, action: finish)
                            .modifier(LayoutArrival(delay: 0.45))
                    }
                }
                .frame(maxWidth: isWide ? 316 : 520)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wordsHeight = $0 }
            }
            .padding(.leading, isWide ? 28 : 24)
            .padding(.trailing, isWide ? 36 : 24)
            .padding(.top, isWide ? 24 : topSpace)
            .padding(.bottom, isWide ? 24 : Self.bottomSpace)
            .frame(maxWidth: .infinity, minHeight: max(0, height - (isWide ? 0 : Self.buttonHeight)))
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !isWide {
                LayoutContinueButton(title: occasion.action, action: finish)
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 20)
                    .modifier(LayoutArrival(delay: 0.45))
            }
        }
        .overlay(alignment: .topLeading) {
            if occasion.canCancel {
                // Closed, it's level with the camera and as far from its own corner.
                LayoutCloseButton { onFinish(nil) }
                    .padding(.leading, isClosed ? 26 : 20)
                    .padding(.top, isClosed ? 25 : 20)
            }
        }
        .ignoresSafeArea(.container, edges: isClosed ? .top : [])
        .background {
            ZStack {
                Rectangle().fill(.background)
                LayoutGlow(layout: selection, reach: max(size.width, size.height) * 0.85)
            }
            .ignoresSafeArea()
        }
        .background {
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private func finish() { onFinish(selection) }

    /// Above the picture, for the half that swings up as it folds, and closed, for the close button.
    private var topSpace: CGFloat { isClosed && occasion.canCancel ? 64 : 32 }
    private static let bottomSpace: CGFloat = 20
    private var pictureGap: CGFloat { size.height > 760 ? 40 : 22 }

    /// As big as fits above the words, and closed, clear of the camera.
    private var pictureWidth: CGFloat {
        let room = height - Self.buttonHeight - topSpace - Self.bottomSpace - pictureGap - wordsHeight
        let widest = isClosed ? size.width - 148 : min(600, size.width - 72)
        return min(widest, max(180, room * LayoutPicture.aspectRatio))
    }
}

/// Fades up into place, a moment after the picture.
private struct LayoutArrival: ViewModifier {
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasArrived = false

    func body(content: Content) -> some View {
        content
            .opacity(hasArrived ? 1 : 0)
            .offset(y: hasArrived || reduceMotion ? 0 : 16)
            .onAppear { withAnimation(.smooth(duration: 0.6).delay(delay)) { hasArrived = true } }
    }
}

private struct LayoutCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .background(.primary.opacity(0.07), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(LayoutPressStyle())
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close")
    }
}

/// The picture, going round: the page filling the open Duo, the sidebar coming in, folded shut, and open again.
private struct LayoutDemo: View {
    let layout: BrowsingLayout
    let showsClock: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDocked = false
    @State private var isFolded = false
    @State private var hasArrived = false

    private static let folding = Animation.timingCurve(0.45, 0, 0.25, 1, duration: 1.7)

    var body: some View {
        LayoutPicture(layout: layout, showsClock: showsClock, dock: isDocked ? 1 : 0, fold: isFolded ? 1 : 0)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.65, bounce: 0.18), value: layout)
            .scaleEffect(hasArrived || reduceMotion ? 1 : 0.92)
            .opacity(hasArrived ? 1 : 0)
            .onAppear { withAnimation(.spring(duration: 0.7, bounce: 0.2).delay(0.1)) { hasArrived = true } }
            // A pick shows on the step it's at, then the round carries on from there.
            .task(id: layout) { await goRound() }
    }

    private func goRound() async {
        guard !reduceMotion else { return }
        do {
            while true {
                try await Task.sleep(for: .seconds(2.2))
                if isFolded {
                    // Out of sight, so it opens to the full page.
                    var instantly = Transaction()
                    instantly.disablesAnimations = true
                    withTransaction(instantly) { isDocked = false }
                    try await Task.sleep(for: .milliseconds(50))
                    withAnimation(Self.folding) { isFolded = false }
                    try await Task.sleep(for: .seconds(1.4))
                } else if isDocked {
                    withAnimation(Self.folding) { isFolded = true }
                    try await Task.sleep(for: .seconds(1.4))
                } else {
                    withAnimation(.spring(duration: 0.6, bounce: 0.12)) { isDocked = true }
                }
            }
        } catch {}
    }
}

private struct LayoutWelcomeHeader: View {
    let occasion: LayoutWelcomeOccasion
    let isLeading: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: isLeading ? .leading : .center, spacing: 8) {
            if let eyebrow = occasion.eyebrow {
                Text(eyebrow)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(red: 1, green: 0.6, blue: 0.3) : Color(red: 0.78, green: 0.25, blue: 0.04))
            }
            Text(occasion.title)
                .font(isLeading ? .largeTitle.weight(.bold) : .title.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(occasion.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(isLeading ? .leading : .center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: isLeading ? .leading : .center)
    }
}

private struct LayoutChoices: View {
    @Binding var selection: BrowsingLayout
    let isStacked: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Side by side when there's width for it and the text isn't too big to share a row.
        let arrangement = isStacked || typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        arrangement {
            LayoutChoice(title: "Side controls", detail: "Buttons sit beside the page, always in reach.",
                         layout: .sideControls, selection: $selection)
            LayoutChoice(title: "Full width", detail: "The page fills the screen. Buttons float over it and tuck away as you scroll.",
                         layout: .fullWidth, selection: $selection)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct LayoutChoice: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let layout: BrowsingLayout
    @Binding var selection: BrowsingLayout

    private var isSelected: Bool { selection == layout }

    var body: some View {
        Button { selection = layout } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    LayoutGlyph(layout: layout)
                    Spacer(minLength: 0)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                }
                .padding(.bottom, 5)
                Text(title).font(.headline)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.primary.opacity(isSelected ? 0.07 : 0.035), in: .rect(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.primary.opacity(isSelected ? 1 : 0.08), lineWidth: isSelected ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(LayoutPressStyle())
        .animation(.snappy(duration: 0.25), value: isSelected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The layout as an icon: the screen, with its controls down the side or along the bottom.
private struct LayoutGlyph: View {
    let layout: BrowsingLayout

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(.primary, lineWidth: 1.75)
            .frame(width: 38, height: 27)
            .overlay(alignment: layout == .fullWidth ? .bottom : .trailing) {
                Capsule(style: .circular)
                    .fill(.primary)
                    .frame(width: layout == .fullWidth ? 18 : 3.5, height: layout == .fullWidth ? 3.5 : 14)
                    .padding(4.5)
            }
            .accessibilityHidden(true)
    }
}

private struct LayoutContinueButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.background)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(.primary, in: Capsule(style: .circular))
                .contentShape(.capsule)
        }
        .buttonStyle(LayoutPressStyle())
        .keyboardShortcut(.defaultAction)
    }
}

private struct LayoutPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// A little of the picture's ember light behind everything.
private struct LayoutGlow: View {
    let layout: BrowsingLayout
    let reach: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let strength = colorScheme == .dark ? 0.3 : 0.2
        ZStack {
            RadialGradient(colors: [Color(red: 1, green: 0.62, blue: 0.13).opacity(strength), .clear],
                           center: layout == .fullWidth ? .topTrailing : .topLeading, startRadius: 0, endRadius: reach)
            RadialGradient(colors: [Color(red: 0.93, green: 0.25, blue: 0.03).opacity(strength), .clear],
                           center: layout == .fullWidth ? .topLeading : .topTrailing, startRadius: 0, endRadius: reach)
        }
        .animation(.smooth(duration: 0.9), value: layout)
    }
}
