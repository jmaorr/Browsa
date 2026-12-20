import SwiftUI
import AppKit
import BrowserCore

/// A space's theme: its colour (eight presets, or anywhere along a soft colour
/// strip), Shade (lighter or darker), and whether the space keeps the window light or dark. Shown in a
/// popover from Settings › Spaces and from the space's right-click menu in the sidebar.
struct SpaceThemeEditor: View {
    @Bindable var space: Space
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                label("Colour")
                // Spread across the strip's width, so each sits roughly over its own colour below.
                HStack(spacing: 0) {
                    ForEach(SpacePalette.presets, id: \.name) { preset in
                        let selected = space.themeHue.map { abs($0 - preset.hue) < 1 } ?? false
                        Button {
                            withAnimation(Motion.snappy) { space.themeHue = preset.hue }
                            save()
                        } label: {
                            Circle()
                                .fill(Color(nsColor: SpacePalette.hsl(preset.hue, SpacePalette.saturation, 0.55)))
                                .frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(.primary.opacity(selected ? 0.6 : 0), lineWidth: 2).padding(-3))
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity)
                        .help(preset.name)
                        .accessibilityLabel(preset.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                HueStrip(hue: Binding(
                    get: { SpacePalette.hue(of: space) },
                    set: { space.themeHue = $0 }), save: save)
            }

            VStack(alignment: .leading, spacing: 6) {
                label("Shade")
                Slider(value: Binding(
                    get: { space.themeShade ?? SpacePalette.defaultShade },
                    set: { space.themeShade = abs($0 - SpacePalette.defaultShade) < 0.01 ? nil : $0; save() }),
                       in: 0...1) {
                    Text("Shade")
                } minimumValueLabel: {
                    Text("Lighter")
                } maximumValueLabel: {
                    Text("Darker")
                }
                .labelsHidden()
                .controlSize(.small)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                label("Appearance")
                AppearanceCards(value: Binding(
                    get: { space.appearance ?? "" },
                    set: { space.appearance = $0.isEmpty ? nil : $0; save() }))
                Text("Auto follows Browsa's appearance in Settings › General.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Revert to Original") {
                    withAnimation(Motion.snappy) {
                        space.themeHue = nil
                        space.themeShade = nil
                        space.appearance = nil
                    }
                    save()
                }
                .help("Back to the original subtle colour, following Browsa's appearance")
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .disabled(space.themeHue == nil && space.themeShade == nil && space.appearance == nil)
            }
        }
        .padding(16)
        .frame(width: 290)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
}

/// Every hue along a soft strip; drag or click to pick one.
struct HueStrip: View {
    @Binding var hue: Double
    let save: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: stride(from: 0.0, through: 360, by: 30).map {
                        Color(nsColor: SpacePalette.hsl($0, SpacePalette.saturation, 0.6))
                    }, startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.1)))
                Circle()
                    .fill(Color(nsColor: SpacePalette.hsl(hue, SpacePalette.saturation, 0.55)))
                    .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .frame(width: 18, height: 18)
                    .offset(x: (hue / 360) * (width - 18))
                    .allowsHitTesting(false)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                hue = max(0, min(1, (g.location.x - 9) / (width - 18))) * 360
            }.onEnded { _ in save() })
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityLabel("Colour")
        .accessibilityValue("Hue \(Int(hue)) degrees")
        .accessibilityAdjustableAction { direction in
            hue = max(0, min(360, hue + (direction == .increment ? 10 : -10)))
            save()
        }
    }
}

/// The space's colour as a swatch that opens its theme.
struct SpaceThemeButton: View {
    @Bindable var space: Space
    let save: () -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Circle()
                .fill(SpacePalette.color(for: space))
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                .overlay(alignment: .bottomTrailing) {
                    if space.appearance != nil {
                        Image(systemName: space.appearance == "dark" ? "moon.fill" : "sun.max.fill")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundStyle(.secondary)
                            .padding(2)
                            .background(.background, in: .circle)
                            .offset(x: 4, y: 4)
                    }
                }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help("Change colour and appearance")
        .accessibilityLabel("Theme for \(space.name)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SpaceThemeEditor(space: space, save: save)
        }
    }
}

/// Light, Dark and Auto, over the stored string shared by Settings and Space themes.
enum AppearanceChoice: String {
    case auto = "", light, dark
    var title: String { switch self { case .auto: "Auto"; case .light: "Light"; case .dark: "Dark" } }
}

/// Three miniature windows rather than a tab track: the artwork shows the result, and the accent
/// ring marks the choice. Auto splits the same scene between light and dark.
struct AppearanceCards: View {
    @Binding var value: String
    private let choices: [AppearanceChoice] = [.light, .dark, .auto]

    var body: some View {
        let selection = AppearanceChoice(rawValue: value) ?? .auto
        HStack(spacing: 10) {
            ForEach(choices, id: \.self) { choice in
                AppearanceCard(choice: choice, selected: choice == selection, value: $value)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

private struct AppearanceCard: View {
    let choice: AppearanceChoice
    let selected: Bool
    @Binding var value: String
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(Motion.snappy) { value = choice.rawValue }
        } label: {
            VStack(spacing: 4) {
                AppearancePreview(choice: choice)
                    .frame(width: 68, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(ringColor, lineWidth: ringWidth)
                    }
                    .overlay {
                        if hovering && !selected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                        }
                    }
                Text(choice.title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AppearanceCardButtonStyle())
        .onHover { hovering = $0 }
        .help(choice.title)
        .accessibilityLabel(choice.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var ringColor: Color {
        if selected { return .accentColor }
        return hovering ? .primary.opacity(0.35) : .primary.opacity(0.14)
    }

    private var ringWidth: CGFloat {
        selected ? 2.5 : (hovering ? 1.25 : 0.75)
    }
}

private struct AppearanceCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct AppearancePreview: View {
    let choice: AppearanceChoice

    var body: some View {
        HStack(spacing: 0) {
            if choice != .dark {
                AppearancePreviewScene(isDark: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if choice != .light {
                AppearancePreviewScene(isDark: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Fixed colors are intentional: each preview depicts its own mode even when Browsa is in the other.
private struct AppearancePreviewScene: View {
    let isDark: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let dot = max(3, w * 0.065)
            let sheet = isDark ? Color(red: 0.075, green: 0.085, blue: 0.12) : Color(red: 0.96, green: 0.96, blue: 0.98)
            let wallpaper = isDark
                ? [Color(red: 0.04, green: 0.07, blue: 0.20), Color(red: 0.20, green: 0.08, blue: 0.38), Color(red: 0.04, green: 0.20, blue: 0.42)]
                : [Color(red: 0.10, green: 0.55, blue: 0.95), Color(red: 0.32, green: 0.28, blue: 0.86), Color(red: 0.08, green: 0.72, blue: 0.88)]

            ZStack(alignment: .top) {
                LinearGradient(colors: wallpaper, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .frame(width: w, height: h)
                Ellipse()
                    .fill(Color.white.opacity(isDark ? 0.08 : 0.18))
                    .frame(width: w * 1.2, height: h * 0.42)
                    .offset(x: -w * 0.22, y: -h * 0.12)
                    .rotationEffect(.degrees(-18))
                Ellipse()
                    .fill(Color.blue.opacity(isDark ? 0.22 : 0.28))
                    .frame(width: w * 1.1, height: h * 0.5)
                    .offset(x: w * 0.28, y: h * 0.12)
                    .rotationEffect(.degrees(-18))

                ZStack {
                    Capsule()
                        .fill(isDark ? Color(red: 0.12, green: 0.38, blue: 0.95) : Color.white.opacity(0.88))
                    Capsule()
                        .fill(isDark ? Color.white.opacity(0.65) : Color(red: 0.12, green: 0.38, blue: 0.95).opacity(0.85))
                        .frame(width: w * 0.42, height: max(1.5, h * 0.055))
                }
                .frame(width: w * 0.62, height: max(4, h * 0.15))
                .offset(y: h * 0.12)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ZStack(alignment: .topLeading) {
                        UnevenRoundedRectangle(topLeadingRadius: h * 0.16, bottomLeadingRadius: 0,
                                               bottomTrailingRadius: 0, topTrailingRadius: h * 0.16)
                            .fill(sheet)
                            .frame(width: w, height: h * 0.46)
                        HStack(spacing: max(2, w * 0.05)) {
                            Circle().fill(Color(red: 1, green: 0.36, blue: 0.32)).frame(width: dot, height: dot)
                            Circle().fill(Color(red: 1, green: 0.78, blue: 0.22)).frame(width: dot, height: dot)
                            Circle().fill(Color(red: 0.25, green: 0.82, blue: 0.36)).frame(width: dot, height: dot)
                        }
                        .padding(.top, h * 0.09)
                        .padding(.leading, max(4, w * 0.08))
                    }
                    .frame(width: w, height: h * 0.46)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
