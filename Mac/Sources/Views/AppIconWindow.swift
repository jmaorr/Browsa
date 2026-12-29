import AppKit
import SwiftUI
import BrowserCore

/// The App Icon window (Settings › Appearance › Customise…): any pattern in any colour.
@MainActor
enum AppIconWindow {
    private static var window: NSWindow?

    static func open() {
        if window == nil {
            let w = Window(contentRect: NSRect(x: 0, y: 0, width: 780, height: 576), styleMask: [.titled, .closable, .fullSizeContentView],
                           backing: .buffered, defer: false)
            w.title = String(localized: "App Icon")
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isReleasedWhenClosed = false
            w.tabbingMode = .disallowed
            w.collectionBehavior.insert(.fullScreenNone)
            w.center()
            window = w
        }
        // Closed, it starts again from the icon you have.
        if window?.isVisible == false {
            let view = NSHostingView(rootView: AppIconEditor().followsReduceMotion())
            // The preview's colour runs up under the title bar.
            view.safeAreaRegions = []
            window?.contentView = view
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// ⌘W and Escape close this window. ⌘W would otherwise reach the menu, and close a tab in the window behind.
    private final class Window: NSWindow {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "w" {
                performClose(nil)
                return true
            }
            return super.performKeyEquivalent(with: event)
        }

        override func cancelOperation(_ sender: Any?) { performClose(sender) }

        /// Whatever was playing stops.
        override func close() {
            super.close()
            contentView = NSView()
        }
    }
}

/// The icon in Settings, with the way to change it.
struct AppIconCard: View {
    private let switcher = AppIconSwitcher.shared

    var body: some View {
        HStack(spacing: 14) {
            AppIconPreview(design: switcher.current, isDark: switcher.systemStyle == .dark, side: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text("App Icon")
                if switcher.current != nil, switcher.systemStyle == .drawnBySystem {
                    Text("With Clear or Tinted icons, macOS shows the standard one.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Choose a pattern and a colour.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 16)
            Button("Customise…") { AppIconWindow.open() }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        }
        .padding(.vertical, 2)
    }
}

/// An icon as it will look. The plate is a picture, drawn once for each colour; the orb is live, so it keeps up with
/// a slider. Nil is the standard icon.
private struct AppIconPreview: View {
    let design: AppIconDesign?
    let isDark: Bool
    let side: CGFloat
    var player: OrbPlayer?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let design {
                if let plate = AppIconPlates.shared.picture(for: design, dark: isDark, pixels: side * scale) {
                    Image(decorative: plate, scale: scale).resizable()
                }
                Group { if let player { PlayedOrb(design: design, player: player) } else { OrbPicture(design: design) } }
                    .frame(width: side * 609 / 1024, height: side * 609 / 1024)
                    .shadow(color: .black.opacity(isDark ? 0.5 : 0.28), radius: side * 18 / 1024, y: side * 14 / 1024)
            } else {
                // Browsa's own, as macOS draws it, whatever is picked.
                Image(nsImage: AppIconPlates.shared.standard).resizable()
            }
        }
        .frame(width: side, height: side)
    }
}

/// Plates already drawn. All light ones are the same; a dark one takes a little of its orb's colour.
@MainActor
private final class AppIconPlates {
    static let shared = AppIconPlates()
    private struct Key: Hashable { let colors: [Int]; let isDark: Bool; let pixels: CGFloat }
    private var drawn: [Key: CGImage] = [:]
    let standard = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)

    func picture(for design: AppIconDesign, dark: Bool, pixels: CGFloat) -> CGImage? {
        let colors = design.plate(dark: dark, deeper: AppIconPicture.isDeeper)
        let key = Key(colors: colors.map(\.hex), isDark: dark, pixels: pixels)
        if let image = drawn[key] { return image }
        // Trying out colours in dark draws a lot of them.
        if drawn.count > 60 { drawn.removeAll() }
        let renderer = ImageRenderer(content: AppIconPlate(colors: colors.map(Color.init), edge: .current(dark: dark)) { EmptyView() })
        renderer.scale = pixels / 1024
        let image = renderer.cgImage
        drawn[key] = image
        return image
    }
}

private struct AppIconEditor: View {
    private let switcher = AppIconSwitcher.shared
    /// The pattern and colour picked. The colour stays while the standard icon is picked.
    @State private var design: AppIconDesign
    @State private var isStandard: Bool
    @State private var isCustomising = false
    @State private var isDark = AppIconSwitcher.shared.systemStyle == .dark
    @State private var player = OrbPlayer()
    /// The design as it was when Customise was opened.
    @State private var opened: AppIconDesign?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    init() {
        let current = AppIconSwitcher.shared.current
        _design = State(initialValue: current ?? AppIconDesign(shape: OrbShape.all[0].id, color: .flame))
        _isStandard = State(initialValue: current == nil)
    }

    private var picked: AppIconDesign? { isStandard ? nil : design }
    private var isInUse: Bool { !player.isPlaying && picked == switcher.current }

    var body: some View {
        let mould = Mould(design: picked, scheme: scheme, contrast: contrast)
        HStack(spacing: 0) {
            AppIconStage(design: picked, isDark: $isDark, player: player)
                .frame(width: 300)
            Divider()
            VStack(spacing: 0) {
                AppIconColorRow(design: $design)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                Group {
                    if isCustomising {
                        AppIconCustomiser(design: $design, player: player, mould: mould)
                    } else {
                        AppIconPatterns(design: $design, isStandard: $isStandard, isDark: isDark)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                Divider().opacity(isCustomising ? 0 : 1)
                footer
            }
            .frame(width: 479)
            .background(mould.surface)
        }
        .frame(width: 780, height: 576)
    }

    private func startCustomising() {
        opened = design
        if !Motion.reduced { player.play() }
    }

    private func finishCustomising() {
        // It plays by itself, so only looking isn't a change: the pattern goes back to how it was.
        if design.pattern == opened?.pattern { player.stop() }
        player.pause(&design)
        // Kept whether or not it's used, so picking another pattern doesn't lose it.
        switcher.keep(design)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Button(isCustomising ? "All Patterns" : "Customise") {
                if isCustomising { finishCustomising() } else { startCustomising() }
                withAnimation(Motion.snappy) { isCustomising.toggle() }
            }
            .controlSize(.large)
            // There's nothing to change in the standard icon.
            .disabled(isStandard)
            if isCustomising {
                Button("Reset") {
                    // Still playing if it was, from the start.
                    if player.isPlaying { player.play() }
                    withAnimation(Motion.snappy) { design = AppIconDesign(shape: design.shape, color: design.color, highlights: design.highlights) }
                }
                .controlSize(.large)
                .disabled(!player.isPlaying && design.pattern == AppIconDesign(shape: design.shape, color: .flame))
            }
            if switcher.systemStyle == .drawnBySystem {
                Text("Your Mac shows icons Clear or Tinted, which only the standard one can be.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(isInUse ? "In Use" : "Use This Icon") {
                player.pause(&design)
                switcher.use(picked)
            }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(isInUse)
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
    }
}

/// The icon, large, on a wash of its own colour.
private struct AppIconStage: View {
    let design: AppIconDesign?
    @Binding var isDark: Bool
    let player: OrbPlayer

    var body: some View {
        VStack(spacing: 28) {
            AppIconPreview(design: design, isDark: isDark, side: 260, player: player)
                .accessibilityElement()
                .accessibilityLabel("Preview")
            GlassTabs(selection: $isDark, options: [false, true], size: .small) {
                $0 ? String(localized: "Dark") : String(localized: "Light")
            }
            // macOS draws the standard icon, only in the style it's using now.
            .opacity(design == nil ? 0 : 1)
            .disabled(design == nil)
            .accessibilityHidden(design == nil)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            let color = Color(design?.body ?? SpaceRGB(hex: 0xF06A02))
            LinearGradient(colors: [color.opacity(isDark ? 0.34 : 0.22), color.opacity(isDark ? 0.14 : 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .background(isDark ? Color(white: 0.12) : Color(white: 0.97))
        }
        // The switch sits on the preview's backdrop, not the window's.
        .environment(\.colorScheme, isDark ? .dark : .light)
    }
}

// MARK: Patterns

/// The standard icon, then every pattern in the colour picked, then the ones customised here.
private struct AppIconPatterns: View {
    @Binding var design: AppIconDesign
    @Binding var isStandard: Bool
    let isDark: Bool
    private let switcher = AppIconSwitcher.shared

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(84), spacing: 4), count: 5), spacing: 2) {
                AppIconTile(design: nil, name: String(localized: "Standard"), isDark: isDark, isPicked: isStandard) { isStandard = true }
                ForEach(OrbShape.all) { orb in
                    tile(AppIconDesign(shape: orb.id, color: design.color, highlights: design.highlights), name: orb.name)
                }
                ForEach(switcher.made, id: \.pattern) { made in
                    tile(made.colored(like: design), name: String(localized: "Yours"))
                        .contextMenu { Button("Remove", role: .destructive) { withAnimation(Motion.snappy) { switcher.forget(made) } } }
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
    }

    private func tile(_ option: AppIconDesign, name: String) -> some View {
        AppIconTile(design: option, name: name, isDark: isDark, isPicked: !isStandard && design == option) {
            design = option
            isStandard = false
        }
    }
}

private struct AppIconTile: View {
    let design: AppIconDesign?
    let name: String
    let isDark: Bool
    let isPicked: Bool
    let pick: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 0) {
                AppIconPreview(design: design, isDark: isDark, side: 74)
                Text(name).font(.caption).foregroundStyle(isPicked ? .primary : .secondary).lineLimit(1)
            }
            .frame(width: 84, height: 98)
            .background(.primary.opacity(isPicked ? 0.10 : isHovering ? 0.05 : 0), in: .rect(cornerRadius: 14, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

// MARK: Colour

private struct AppIconColorRow: View {
    @Binding var design: AppIconDesign

    /// Most catch the light in another colour: red in lilac, blue in pink, purple in peach.
    private static let choices: [(name: String, color: AppIconDesign.Color, highlights: Double)] = [
        (String(localized: "Flame"), .flame, 0), (String(localized: "Gold"), .gold, 0), (String(localized: "Pink"), .rgb(0xFF57A2), 0.4),
        (String(localized: "Red"), .rgb(0xE5352B), -0.55), (String(localized: "Orange"), .rgb(0xF07A1A), -0.6),
        (String(localized: "Green"), .rgb(0x1FA95B), -0.65), (String(localized: "Teal"), .rgb(0x12A5B5), 0.7),
        (String(localized: "Blue"), .rgb(0x0A84FF), 0.55), (String(localized: "Purple"), .rgb(0x8E4DFF), 0.6),
        (String(localized: "Graphite"), .rgb(0x7C818C), 0),
    ]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Self.choices, id: \.color) { choice in
                AppIconColorButton(name: choice.name, color: choice.color, highlights: choice.highlights, isPicked: design.color == choice.color) {
                    design.color = choice.color
                    design.highlights = choice.highlights
                }
            }
            ColorPicker("Any Colour", selection: any, supportsOpacity: false)
                .labelsHidden()
                .help("Any Colour")
        }
    }

    private var any: Binding<Color> {
        Binding { Color(design.body) } set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            design.color = .rgb(SpaceRGB(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent).hex)
        }
    }
}

private struct AppIconColorButton: View {
    let name: String
    let color: AppIconDesign.Color
    let highlights: Double
    let isPicked: Bool
    let pick: () -> Void

    var body: some View {
        let ramp = AppIconDesign(shape: "", color: color, highlights: highlights).ramp
        Button(action: pick) {
            Circle()
                // The named runs show as one; the rest go from the colour to what its highlights turn to.
                .fill(LinearGradient(colors: (color == .flame || color == .gold ? [ramp[3], ramp[4], ramp[6]] : [ramp[4], ramp[4], ramp[6], ramp[8]]).map(Color.init),
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 24, height: 24)
                .padding(4)
                .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2).opacity(isPicked ? 1 : 0) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(HoverGrow(isOff: isPicked))
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
