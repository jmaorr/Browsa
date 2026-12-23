import SwiftUI
import AppKit
import BrowserCore

/// A space's theme: its colours (up to three on a wheel, or a ready-made colour or blend), Shade (lighter or darker), Grain (a film-like texture), and whether the space keeps the window light or dark. Shown in a
/// popover from Settings › Spaces and from the space's right-click menu in the sidebar.
struct SpaceThemeEditor: View {
    @Bindable var space: Space
    let save: () -> Void

    @State private var picking = false
    @State private var hoveringRevert = false

    /// The Space's colours as light or dark as Shade makes them, for the card.
    private var glow: [Color] {
        let mix = SpaceColors.mix(of: space), shade = space.themeShade ?? SpacePalette.defaultShade
        func tone(_ i: Int, _ l: Double) -> Color { let p = mix[min(i, mix.count - 1)]; return Color(nsColor: SpacePalette.hsl(p.hue, p.saturation, l * (1.25 - 0.8 * shade))) }
        return [tone(0, 0.74), tone(1, 0.6), tone(2, 0.46), tone(0, 0.26)]
    }

    var body: some View {
        VStack(spacing: 16) {
            hero
            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(SpacePalette.presets, id: \.name) { preset in
                        swatch(LocalizedStringResource(stringLiteral: preset.name), [ThemePoint(hue: preset.hue)])
                    }
                }
                HStack(spacing: 0) {
                    ForEach(SpacePalette.mixes, id: \.name.key) { swatch($0.name, $0.points) }
                }
            }
            .padding(6)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 14, style: .continuous))

            let tint = SpacePalette.swatch(SpaceColors.mix(of: space)).first ?? .primary
            TickSlider(title: "Shade", least: "Lighter", most: "Darker", value: Binding(
                get: { space.themeShade ?? SpacePalette.defaultShade },
                // The original shade holds on a little, so it's easy to come back to.
                set: { space.themeShade = abs($0 - SpacePalette.defaultShade) < 0.0125 ? nil : $0; save() }), tint: tint.mix(with: .primary, by: 0.35))
            TickSlider(title: "Grain", least: "None", most: "Strong", value: Binding(
                get: { space.themeGrain ?? 0 },
                set: { space.themeGrain = $0 < 0.02 ? nil : $0; save() }), tint: tint.mix(with: .primary, by: 0.35), isSpecks: true)

            AppearanceCards(value: Binding(
                get: { space.appearance ?? "" },
                set: { space.appearance = $0.isEmpty ? nil : $0; save() }), width: 80)
                .help("System follows Browsa's appearance in Settings › Appearance.")
        }
        .padding(16)
        .frame(width: 296)
    }

    /// The wheel on the Space's own colours, which flow, darken and get grain as you change them.
    private var hero: some View {
        let isOriginal = space.themeHue == nil && space.themeShade == nil && space.themeGrain == nil && space.appearance == nil
        return SpaceColourWheel(points: Binding(get: { SpaceColors.mix(of: space) }, set: { use($0); picking = true }), grain: space.themeGrain ?? 0) { picking = false; save() }
            .frame(height: 188)
            .padding(.top, 16).padding(.horizontal, 12).padding(.bottom, 12)
            .background {
                ZStack {
                    LivingGradient(colours: glow, speed: picking ? 3 : 1)
                    // Its shadows go to black; here they keep the Space's colour.
                    LinearGradient(colors: [glow[1], glow[2]], startPoint: .topLeading, endPoint: .bottomTrailing).opacity(0.6).blendMode(.lighten)
                    SurfaceGrain(amount: space.themeGrain ?? 0)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation(Motion.snappy) {
                        space.themeHue = nil
                        space.themeMix = nil
                        space.themeShade = nil
                        space.themeGrain = nil
                        space.appearance = nil
                    }
                    save()
                } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 26, height: 26).background(.black.opacity(hoveringRevert ? 0.45 : 0.25), in: .circle).contentShape(.circle)
                }
                .buttonStyle(.plain).padding(12)
                .onHover { h in withAnimation(Motion.snappy) { hoveringRevert = h } }
                .opacity(isOriginal ? 0 : 1).disabled(isOriginal)
                .help("Revert to Original").accessibilityLabel(Text("Revert to Original"))
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)) }
    }

    /// One colour at the usual strength is saved as before, so older versions show it too.
    private func use(_ points: [ThemePoint]) {
        guard let first = points.first else { return }
        space.themeHue = first.hue
        space.themeMix = points == [ThemePoint(hue: first.hue)] ? nil : points
    }

    private func swatch(_ name: LocalizedStringResource, _ points: [ThemePoint]) -> some View {
        let isChosen = space.themeHue != nil && SpaceColors.mix(of: space) == points
        return Button {
            withAnimation(Motion.snappy) { use(points) }
            save()
        } label: {
            Circle()
                .fill(LinearGradient(colors: SpacePalette.swatch(points), startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(.primary.opacity(isChosen ? 0.6 : 0), lineWidth: 2).padding(-3))
                .modifier(HoverGrow(isOff: isChosen))
                .frame(width: 28, height: 28).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .help(Text(name))
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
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
                hue = max(0, min(1, (ReadingDirection.x(g.location.x, in: width) - 9) / (width - 18))) * 360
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
            HStack(spacing: 6) {
                Circle()
                    .fill(LinearGradient(colors: SpacePalette.swatch(for: space), startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay { SurfaceGrain(amount: SpacePalette.grain(of: space)).clipShape(.circle) }
                    .frame(width: 16, height: 16)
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
                Text("Theme")
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
        .fixedSize()
        .help("Change this Space’s colour, tint, grain and appearance")
        .accessibilityLabel("Theme for \(space.name)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            SpaceThemeEditor(space: space, save: save)
        }
    }
}

/// System, Light and Dark, over the stored string shared by Settings and Space themes.
enum AppearanceChoice: String {
    case auto = "", light, dark
    var title: String { switch self { case .auto: String(localized: "System"); case .light: String(localized: "Light"); case .dark: String(localized: "Dark") } }
    var resourceName: String {
        switch self { case .auto: "AppearanceAuto"; case .light: "AppearanceLight"; case .dark: "AppearanceDark" }
    }
}

/// Xcode's appearance previews: the artwork shows the result, and an outer ring marks the choice.
struct AppearanceCards: View {
    @Binding var value: String
    var width: CGFloat = 67
    private let choices: [AppearanceChoice] = [.auto, .light, .dark]

    var body: some View {
        let selection = AppearanceChoice(rawValue: value) ?? .auto
        HStack(spacing: width > 70 ? 12 : 8) {
            ForEach(choices, id: \.self) { choice in
                AppearanceCard(choice: choice, selected: choice == selection, width: width, value: $value)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
    }
}

private struct AppearanceCard: View {
    let choice: AppearanceChoice
    let selected: Bool
    let width: CGFloat
    @Binding var value: String
    @State private var hovering = false

    var body: some View {
        Button {
            withAnimation(Motion.snappy) { value = choice.rawValue }
        } label: {
            VStack(spacing: 7) {
                AppearancePreview(choice: choice)
                    .frame(width: width, height: (width * 44 / 67).rounded())
                    .overlay {
                        if selected || hovering {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(ringColor, lineWidth: ringWidth)
                                .padding(-4)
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
        if selected { return Color(red: 63 / 255.0, green: 143 / 255.0, blue: 247 / 255.0) }
        return hovering ? .primary.opacity(0.35) : .clear
    }

    private var ringWidth: CGFloat {
        selected ? 3 : (hovering ? 1.25 : 0)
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
        if let image = Bundle.main.image(forResource: choice.resourceName) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                // The pictures' own corners carry stray, half-transparent pixels; a clean rounded
                // clip just inside them hides those, with the 9 pt ring 4 pt out staying concentric.
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous).inset(by: 0.5))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        } else {
            Color.clear
        }
    }
}
