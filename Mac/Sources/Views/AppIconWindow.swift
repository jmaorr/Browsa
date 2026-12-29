import AppKit
import SwiftUI
import BrowserCore

/// The App Icon window (Settings › Appearance › Customise…): pick a ready-made icon, or make one.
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
    }
}

/// The icon in Settings, with the way to change it.
struct AppIconCard: View {
    private let switcher = AppIconSwitcher.shared

    var body: some View {
        HStack(spacing: 14) {
            AppIconThumbnail(design: switcher.current, isDark: switcher.systemStyle == .dark, side: 72)
            VStack(alignment: .leading, spacing: 2) {
                Text("App Icon")
                if switcher.current != nil, switcher.systemStyle == .drawnBySystem {
                    Text("With Clear or Tinted icons, macOS shows the standard one.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Choose another, or make your own.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 16)
            Button("Customise…") { AppIconWindow.open() }
        }
        .padding(.vertical, 2)
    }
}

/// An icon at a small size, drawn once and kept. Nil is the standard icon.
private struct AppIconThumbnail: View {
    let design: AppIconDesign?
    let isDark: Bool
    let side: CGFloat
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let design {
                if let image = AppIconPictures.shared.picture(of: design, dark: isDark, pixels: side * scale) {
                    Image(decorative: image, scale: scale).resizable()
                }
            } else {
                Image(nsImage: AppIconPictures.shared.standard).resizable()
            }
        }
        .frame(width: side, height: side)
    }
}

/// Icons already drawn at a small size.
@MainActor
private final class AppIconPictures {
    static let shared = AppIconPictures()
    private struct Key: Hashable { let design: AppIconDesign; let isDark: Bool; let pixels: CGFloat }
    private var drawn: [Key: CGImage] = [:]

    /// Browsa's own, as macOS draws it, whatever is picked.
    var standard: NSImage { NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) }

    func picture(of design: AppIconDesign, dark: Bool, pixels: CGFloat) -> CGImage? {
        let key = Key(design: design, isDark: dark, pixels: pixels)
        if let image = drawn[key] { return image }
        // Every icon you make passes through the Settings card, so it's emptied now and then.
        if drawn.count > 80 { drawn.removeAll() }
        let image = AppIconPicture(design: design, isDark: dark).image(side: pixels)
        drawn[key] = image
        return image
    }
}

private struct AppIconEditor: View {
    private enum Tab: Hashable { case choose, make }

    private let switcher = AppIconSwitcher.shared
    /// The icon in the preview. Nil is the standard one.
    @State private var draft = AppIconSwitcher.shared.current
    @State private var tab = Tab.choose
    @State private var isDark = AppIconSwitcher.shared.systemStyle == .dark

    var body: some View {
        HStack(spacing: 0) {
            AppIconStage(design: draft, isDark: $isDark)
                .frame(width: 300)
            Divider()
            VStack(spacing: 0) {
                GlassTabs(selection: $tab, options: [.choose, .make]) {
                    $0 == .choose ? String(localized: "Choose") : String(localized: "Make Your Own")
                }
                .padding(.top, 20)
                .padding(.bottom, 14)
                switch tab {
                case .choose: AppIconGallery(draft: $draft, isDark: isDark)
                case .make: AppIconMaker(design: making)
                }
                Divider()
                footer
            }
            .frame(width: 479)
        }
        .frame(width: 780, height: 576)
        .onChange(of: tab) {
            // There's nothing to change in the standard icon, so making one starts from the first ready-made.
            if tab == .make, draft == nil { draft = AppIconDesign.readyMade[0] }
        }
    }

    private var making: Binding<AppIconDesign> {
        Binding { draft ?? AppIconDesign.readyMade[0] } set: { draft = $0 }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if switcher.systemStyle == .drawnBySystem {
                Text("Your Mac shows icons Clear or Tinted, which only the standard one can be. Yours shows in Default and Dark.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(draft == switcher.current ? "In Use" : "Use This Icon") { switcher.use(draft) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(draft == switcher.current)
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
    }
}

/// The icon, large, on a wash of its own colour.
private struct AppIconStage: View {
    let design: AppIconDesign?
    @Binding var isDark: Bool

    var body: some View {
        VStack(spacing: 28) {
            Group {
                if let design {
                    AppIconPicture(design: design, isDark: isDark)
                        .scaleEffect(260.0 / 1024)
                } else {
                    Image(nsImage: AppIconPictures.shared.standard).resizable()
                }
            }
            .frame(width: 260, height: 260)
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

// MARK: Choose

private struct AppIconGallery: View {
    @Binding var draft: AppIconDesign?
    let isDark: Bool
    private let switcher = AppIconSwitcher.shared
    private let columns = Array(repeating: GridItem(.fixed(96), spacing: 14), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(columns: columns, spacing: 10) {
                    AppIconTile(design: nil, name: String(localized: "Standard"), isDark: isDark, draft: $draft)
                    ForEach(AppIconDesign.readyMade, id: \.self) { design in
                        AppIconTile(design: design, name: design.orb?.name ?? "", isDark: isDark, draft: $draft)
                    }
                }
                if !switcher.made.isEmpty {
                    Text("Yours").font(.headline).padding(.leading, 6)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(switcher.made, id: \.self) { design in
                            AppIconTile(design: design, name: design.orb?.name ?? "", isDark: isDark, draft: $draft)
                                .contextMenu { Button("Remove", role: .destructive) { withAnimation(Motion.snappy) { switcher.forget(design) } } }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct AppIconTile: View {
    let design: AppIconDesign?
    let name: String
    let isDark: Bool
    @Binding var draft: AppIconDesign?
    @State private var isHovering = false

    var body: some View {
        let isPicked = draft == design
        Button { draft = design } label: {
            VStack(spacing: 2) {
                AppIconThumbnail(design: design, isDark: isDark, side: 80)
                Text(name).font(.caption).foregroundStyle(isPicked ? .primary : .secondary).lineLimit(1)
            }
            .frame(width: 96, height: 108)
            .background(.primary.opacity(isPicked ? 0.10 : isHovering ? 0.05 : 0), in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

// MARK: Make your own

private struct AppIconMaker: View {
    @Binding var design: AppIconDesign

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                section("Shape") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 8) {
                        ForEach(OrbShape.all) { orb in
                            OrbShapeButton(orb: orb, design: $design)
                        }
                    }
                }
                section("Colour") { AppIconColorRow(design: $design) }
                section("Highlights") {
                    // What the crests turn to at each end. In the middle they stay the one colour.
                    slider($design.highlights, -1...1, "Highlights") { crest(-1) } high: { crest(1) }
                        .disabled(!hasHighlights)
                        .opacity(hasHighlights ? 1 : 0.4)
                }
                section("Flow") {
                    slider($design.moment, -AppIconDesign.mostMoment...AppIconDesign.mostMoment, "Flow") {
                        Text("Back").font(.caption).foregroundStyle(.secondary)
                    } high: {
                        Text("Forward").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 8)
        }
    }

    /// Flame and Gold come with theirs.
    private var hasHighlights: Bool { if case .rgb = design.color { true } else { false } }

    private func section(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private func crest(_ highlights: Double) -> some View {
        Circle()
            .fill(Color(AppIconDesign(shape: design.shape, color: design.color, highlights: highlights).ramp[8]))
            .frame(width: 14, height: 14)
            .accessibilityHidden(true)
    }

    private func slider(_ value: Binding<Double>, _ range: ClosedRange<Double>, _ title: LocalizedStringKey,
                        @ViewBuilder _ low: () -> some View, @ViewBuilder high: () -> some View) -> some View {
        HStack(spacing: 10) {
            low()
            Slider(value: value, in: range) { Text(title) }.labelsHidden()
            high()
        }
    }
}

private struct OrbShapeButton: View {
    let orb: OrbShape
    @Binding var design: AppIconDesign

    var body: some View {
        let isPicked = design.shape == orb.id
        Button {
            // Each shape at its own best moment: the old one's means nothing here.
            design.shape = orb.id
            design.moment = 0
        } label: {
            OrbPicture(design: AppIconDesign(shape: orb.id, color: design.color, highlights: design.highlights))
                .frame(width: 46, height: 46)
                .padding(6)
                .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2.5).opacity(isPicked ? 1 : 0) }
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .modifier(HoverGrow(isOff: isPicked))
        .help(orb.name)
        .accessibilityLabel(orb.name)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

private struct AppIconColorRow: View {
    @Binding var design: AppIconDesign

    private static let choices: [(name: String, color: AppIconDesign.Color)] = [
        (String(localized: "Flame"), .flame), (String(localized: "Gold"), .gold), (String(localized: "Pink"), .rgb(0xFF57A2)),
        (String(localized: "Red"), .rgb(0xE5352B)), (String(localized: "Orange"), .rgb(0xF07A1A)), (String(localized: "Green"), .rgb(0x1FA95B)),
        (String(localized: "Teal"), .rgb(0x12A5B5)), (String(localized: "Blue"), .rgb(0x0A84FF)), (String(localized: "Purple"), .rgb(0x8E4DFF)),
        (String(localized: "Graphite"), .rgb(0x7C818C)),
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.choices, id: \.color) { choice in
                AppIconColorButton(name: choice.name, color: choice.color, picked: $design.color)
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
    @Binding var picked: AppIconDesign.Color

    var body: some View {
        let isPicked = picked == color
        let ramp = AppIconDesign(shape: "", color: color, highlights: 0).ramp
        Button { picked = color } label: {
            Circle()
                // The named runs show as one; the rest are the one colour.
                .fill(LinearGradient(colors: (color == .flame || color == .gold ? [ramp[3], ramp[4], ramp[6]] : [ramp[4], ramp[4]]).map(Color.init),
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
