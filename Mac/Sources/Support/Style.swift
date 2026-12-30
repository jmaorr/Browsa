import SwiftUI
import AppKit
import BrowserCore
import Suggest

/// Space colours, the same six as the iPhone app. The numbers and the rule for which colour a space
/// has are shared with iOS in BrowserCore (`SpaceColors`); this turns them into AppKit and SwiftUI colours.
enum SpacePalette {
    static let colors: [Color] = [.indigo, .orange, .teal, .pink, .green, .purple]
    /// The theme's suggested colours, one for each colour of the rainbow and magenta to close the strip,
    /// in the strip's order.
    static let presets: [(name: String, hue: Double)] = SpaceColors.presets.map { ($0.name, $0.hue) }
    static func color(_ i: Int) -> Color { colors[SpaceColors.paletteIndex(i)] }
    /// The hue a space has before you pick one, from its palette colour (the iPhone's six, in its order).
    static let paletteHues: [Double] = SpaceColors.paletteHues
    /// How saturated a space's colour is: kept soft, so no hue on the strip turns loud.
    static let saturation = SpaceColors.saturation
    static let defaultShade = SpaceColors.defaultShade
    /// How much of the colour lies over the sidebar's glass. Fixed, so the material stays the Mac's own.
    static let tintOpacity = 0.5

    @MainActor static func hue(of space: Space) -> Double { SpaceColors.hue(of: space) }

    /// A space's colour at full strength, for small accents (and the theme swatch). Private is a neutral
    /// grey; untouched (the classic look), the palette colour itself.
    @MainActor static func color(for space: Space) -> Color {
        switch SpaceColors.accent(for: space) {
        case .gray: .gray
        case .palette(let i): color(i)
        case .rgb(let c): Color(nsColor: NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
        }
    }

    /// What a space lays over the sidebar's glass: its colour at its shade, and how opaque that layer is.
    /// Shade moves lighter or darker inside the window's range: 88% to 55% lightness in light, 32% to 16%
    /// in dark, so a space on Auto keeps its character when the Mac switches.
    @MainActor static func surface(for space: Space, dark: Bool) -> (color: NSColor, opacity: Double, isDark: Bool) {
        // No colour or shade picked (a new space, or after Reset): the original subtle wash, the space's
        // palette colour lightly over the glass.
        if space.isPrivate || (space.themeHue == nil && space.themeShade == nil) {
            let base = space.isPrivate ? NSColor.gray : NSColor(color(space.colorIndex))
            return (base, dark ? 0.10 : 0.06, dark)
        }
        let shade = space.isPrivate ? defaultShade : (space.themeShade ?? defaultShade)
        let lightness = dark ? 0.32 - shade * 0.16 : 0.88 - shade * 0.33
        let colors = SpaceColors.mix(of: space).map { hsl($0.hue, space.isPrivate ? 0 : (dark ? $0.saturation * 0.8 : $0.saturation), lightness) }
        let color = average(colors)
        // Roughly how light the sidebar ends up, over the material, to pick dark or light text on it.
        let material = dark ? 0.2 : 0.9
        let result = material * (1 - tintOpacity) + luminance(color) * tintOpacity
        return (color, tintOpacity, result < 0.5)
    }

    /// The colours of that layer, one to three, for `SurfaceTint`.
    @MainActor static func surfaceColors(for space: Space, dark: Bool) -> [NSColor] {
        let mix = SpaceColors.mix(of: space)
        guard !space.isPrivate, mix.count > 1 else { return [surface(for: space, dark: dark).color] }
        let lightness = dark ? 0.32 - (space.themeShade ?? defaultShade) * 0.16 : 0.88 - (space.themeShade ?? defaultShade) * 0.33
        return mix.map { hsl($0.hue, dark ? $0.saturation * 0.8 : $0.saturation, lightness) }
    }

    /// The space's colours at full strength, for its swatch.
    @MainActor static func swatch(for space: Space) -> [Color] {
        guard !space.isPrivate, SpaceColors.isThemed(space) else { return [color(for: space)] }
        return swatch(SpaceColors.mix(of: space))
    }

    static func swatch(_ mix: [ThemePoint]) -> [Color] { mix.map { Color(nsColor: hsl($0.hue, $0.saturation, SpaceColors.accentLightness)) } }

    private static func average(_ colors: [NSColor]) -> NSColor {
        guard colors.count > 1 else { return colors.first ?? .gray }
        let n = CGFloat(colors.count)
        return NSColor(srgbRed: colors.reduce(0) { $0 + $1.redComponent } / n, green: colors.reduce(0) { $0 + $1.greenComponent } / n,
                       blue: colors.reduce(0) { $0 + $1.blueComponent } / n, alpha: 1)
    }

    /// Blends to start from.
    static let mixes: [(name: LocalizedStringResource, points: [ThemePoint])] = [
        ("Dusk", [.init(hue: 236, strength: 0.95), .init(hue: 300, strength: 0.7), .init(hue: 28, strength: 0.9)]),
        ("Sunset", [.init(hue: 340, strength: 0.85), .init(hue: 24, strength: 0.9)]),
        ("Citrus", [.init(hue: 46, strength: 0.9), .init(hue: 110, strength: 0.6)]),
        ("Meadow", [.init(hue: 95, strength: 0.6), .init(hue: 165, strength: 0.75)]),
        ("Lagoon", [.init(hue: 165, strength: 0.75), .init(hue: 208, strength: 0.9)]),
        ("Ocean", [.init(hue: 190, strength: 0.8), .init(hue: 225, strength: 0.9), .init(hue: 262, strength: 0.75)]),
        ("Berry", [.init(hue: 262, strength: 0.8), .init(hue: 330, strength: 0.85)]),
        ("Aurora", [.init(hue: 150, strength: 0.75), .init(hue: 200, strength: 0.7), .init(hue: 290, strength: 0.75)]),
    ]

    /// How much grain a space's surface has, 0 to 1.
    @MainActor static func grain(of space: Space) -> Double { space.isPrivate ? 0 : min(1, max(0, space.themeGrain ?? 0)) }

    /// The window appearance a space keeps to, or nil to follow Browsa's own setting.
    @MainActor static func appearance(for space: Space) -> NSAppearance? {
        switch space.isPrivate ? nil : space.appearance {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
    }

    static func hsl(_ hue: Double, _ saturation: Double, _ lightness: Double) -> NSColor {
        let c = SpaceColors.hsl(hue, saturation, lightness)
        return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
    }

    static func luminance(_ c: NSColor) -> Double {
        guard let c = c.usingColorSpace(.sRGB) else { return 0.5 }
        return 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
    }

    /// Symbols offered for a space (one list with iOS, in BrowserCore).
    static let symbols = SpaceSymbols.all
}

/// Fine film grain over a space's colour: specks one to a screen pixel, so it reads as texture rather than dirt.
/// Overlaid, so each speck is a lighter or darker shade of the colour under it: laid on plainly, black and white specks
/// grey the colour. Clip what it's drawn over, not the grain itself, which would then have nothing to blend with.
/// Drawn from one small tile, made once.
struct SurfaceGrain: View {
    let amount: Double
    @Environment(\.displayScale) private var scale

    var body: some View {
        if amount > 0.005 {
            Image(decorative: Self.tile, scale: max(1, scale))
                .resizable(resizingMode: .tile)
                .opacity(amount)
                .blendMode(.overlay)
                .allowsHitTesting(false)
        }
    }

    private static let tile: CGImage = {
        let side = 256
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        // Always the same specks, so the grain never shifts between launches.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(seed >> 11) / Double(1 << 53)
        }
        for i in 0..<(side * side) {
            // Two added together: mostly faint specks, a few strong ones.
            let speck = random() + random() - 1
            let alpha = min(1, abs(speck)) * 0.6
            let value: Double = speck > 0 ? alpha : 0
            for c in 0..<3 { pixels[i * 4 + c] = UInt8(value * 255) }
            pixels[i * 4 + 3] = UInt8(alpha * 255)
        }
        let data = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: .init(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()
}

/// One motion vocabulary, shared with the iPhone app. Reduce Motion turns springs into short eases.
enum Motion {
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Preferences.reducesMotion }
    private static let calm = Animation.easeInOut(duration: 0.18)

    @MainActor static var spring: Animation { reduced ? calm : .interpolatingSpring(mass: 1, stiffness: 320, damping: 30) }
    @MainActor static var snappy: Animation { reduced ? calm : .snappy(duration: 0.26) }
    @MainActor static var smooth: Animation { reduced ? calm : .smooth(duration: 0.35) }
    /// Quick and light, for opening and closing things in the sidebar (pinned folders).
    @MainActor static var quick: Animation { reduced ? calm : .snappy(duration: 0.2) }
    @MainActor static var bouncy: Animation { reduced ? calm : .bouncy(duration: 0.35, extraBounce: 0.08) }
    /// The sidebar docking or hiding. No overshoot: the page edge follows it and must not bounce.
    static let dockDuration = 0.3
    @MainActor static var dock: Animation { reduced ? calm : .smooth(duration: dockDuration) }
    /// The undocked sidebar sliding over the page.
    @MainActor static var peek: Animation { reduced ? calm : .interpolatingSpring(mass: 1, stiffness: 380, damping: 34) }
}

/// Passes Browsa's own Reduce Motion on to views that ask SwiftUI (`accessibilityReduceMotion`).
private struct ReducesMotion: ViewModifier {
    @AppStorage("reducesMotion") private var isOn = false

    func body(content: Content) -> some View {
        content.transformEnvironment(\._accessibilityReduceMotion) { if isOn { $0 = true } }
    }
}

extension View {
    func followsReduceMotion() -> some View { modifier(ReducesMotion()) }

    /// For anything of Browsa's own that lies over a web page. Going onto it, the pointer doesn't leave the page's
    /// rectangle, so macOS doesn't pick a new cursor and the page's own would stay: a custom one, or none at all.
    func ownCursorOverPage() -> some View { background(CursorEdge()) }
}

/// Has macOS pick the cursor again as the pointer crosses its edge: from whatever is under the pointer then (text,
/// a link, a divider), or else the arrow. `pointerStyle(.default)` isn't enough, as it skips the parts drawn by
/// AppKit, such as the sidebar's material.
private struct CursorEdge: NSViewRepresentable {
    func makeNSView(context: Context) -> Edge { Edge() }
    func updateNSView(_ view: Edge, context: Context) {}

    final class Edge: NSView {
        override init(frame: NSRect) {
            super.init(frame: frame)
            // Follows the view by itself (`inVisibleRect`), so it's made once.
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Space switch cascade

/// A tab row arriving because the space changed slides in from the new space's side, each a beat
/// after the last. Rows that appear for any other reason just appear.
private struct SpaceCascade: ViewModifier {
    let index: Int
    let distance: CGFloat
    let forward: Bool
    @State private var arrived: Bool

    init(index: Int, distance: CGFloat, spaceSwitch: SpaceSwitch?) {
        self.index = index
        self.distance = distance
        forward = spaceSwitch?.forward ?? true
        let justSwitched = spaceSwitch.map { Date().timeIntervalSince($0.at) < 0.3 } ?? false
        _arrived = State(initialValue: !justSwitched)
    }

    func body(content: Content) -> some View {
        content
            .offset(x: arrived || Motion.reduced ? 0 : (forward ? distance : -distance))
            .opacity(arrived ? 1 : 0)
            .onAppear {
                guard !arrived else { return }
                withAnimation(Motion.spring.delay(Double(min(index, 8)) * 0.035)) { arrived = true }
            }
    }
}

/// Browsa's own appearance: Auto (follows the Mac), Light or Dark. A space set to Light or Dark keeps
/// its windows that way over this.
enum BrowsaAppearance {
    static let key = "browsaAppearance"

    @MainActor static func apply(_ value: String? = nil) {
        let value = value ?? UserDefaults.standard.string(forKey: key) ?? ""
        let appearance: NSAppearance? = switch value {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
        guard NSApp.appearance?.name != appearance?.name else { return }
        // Cross-fade every window rather than snapping.
        for window in NSApp.windows where window.isVisible {
            guard let layer = window.contentView?.superview?.layer ?? window.contentView?.layer else { continue }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.3
            layer.add(fade, forKey: "appearance")
        }
        NSApp.appearance = appearance
    }
}

/// Text and icons in the sidebar stay readable on the space's colour: on a deep, solid colour in a light
/// window they turn light, and on a pale one in a dark window they turn dark.
private struct SpaceContrast: ViewModifier {
    @Environment(Browser.self) private var browser
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = SpacePalette.surface(for: browser.currentSpace, dark: scheme == .dark).isDark
        content.environment(\.colorScheme, dark ? .dark : .light)
    }
}

extension View {
    func spaceContrast() -> some View { modifier(SpaceContrast()) }

    func spaceCascade(index: Int, distance: CGFloat = 120, spaceSwitch: SpaceSwitch?) -> some View {
        modifier(SpaceCascade(index: index, distance: distance, spaceSwitch: spaceSwitch))
    }
}

extension AnyTransition {
    /// The outgoing list slides all the way out the way the fingers went (toward the side away from
    /// the new space), fully opaque so the movement reads (the sidebar clips it), while the new rows
    /// cascade in from the other side.
    ///
    /// The direction is read when the list leaves, not when it was shown: a removal transition is
    /// the one the view carried from its last render, so a direction baked in then was the previous
    /// switch's, and switching back the other way slid the old tabs out the wrong side.
    @MainActor static func spaceListChange(_ space: Space) -> AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(insertion: .identity, removal: leaving(space, past: 0))
    }

    /// The top tab strip slides in as one piece too. Its tabs can't come in one by one like the sidebar's rows: a strip
    /// longer than the window is wide would show its far end over the tabs still leaving.
    ///
    /// `past` is the room between the two strips.
    @MainActor static func spaceStripChange(_ space: Space, past: CGFloat) -> AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(insertion: .modifier(active: SpaceListArriving(active: true, past: past), identity: SpaceListArriving(active: false, past: past)),
                           removal: leaving(space, past: past))
    }

    @MainActor private static func leaving(_ space: Space, past: CGFloat) -> AnyTransition {
        .modifier(active: SpaceListLeaving(active: true, space: space.id, past: past),
                  identity: SpaceListLeaving(active: false, space: space.id, past: past))
    }
}

private struct SpaceListArriving: ViewModifier {
    let active: Bool
    let past: CGFloat
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        let forward = browser.lastSpaceSwitch?.forward ?? true
        let active = active, past = past
        content.visualEffect { effect, proxy in
            effect.offset(x: active ? (forward ? 1 : -1) * (proxy.size.width + past) : 0)
        }
    }
}

private struct SpaceListLeaving: ViewModifier {
    let active: Bool
    let space: UUID
    let past: CGFloat
    @Environment(Browser.self) private var browser

    func body(content: Content) -> some View {
        let exit = browser.spaceExits[space]
        let forward = exit?.forward ?? true
        // Between light and dark the window's cross-fade already takes the old list away. Sliding too, its names showed twice.
        let gone = active && exit?.crossFades == true
        let active = active, past = past
        content
            .visualEffect { effect, proxy in
                effect.offset(x: active ? (forward ? -1 : 1) * (proxy.size.width + past) : 0)
            }
            .opacity(gone ? 0 : 1)
            .animation(nil, value: gone)
    }
}

// MARK: - Favicons

/// Site icon from DuckDuckGo's icon service (sends only the host), with a letter tile meanwhile.
struct FaviconView: View {
    let url: URL
    var size: CGFloat = 16
    /// A light tile behind the icon, so dark logos (GitHub, Apple) show on dark tints.
    var chip = false
    /// Shown until the icon loads. Defaults to the host's first letter.
    var letter: String?
    /// A private tab's icon: fetched without the disk cache, so the site isn't left in Caches.
    var isPrivate = false

    private var host: String { URLNormalizer.displayHost(url) }

    /// DuckDuckGo gives every Google app the plain "G". Google's own icon service tells Gmail, Meet,
    /// Drive, Calendar, Docs and Sheets apart by host and first path segment ("docs.google.com/
    /// spreadsheets"), so Google pages ask it, and send it no more than that.
    var iconURL: URL? {
        // Notion has nothing at /favicon.ico, on any of its addresses.
        if let host = url.host()?.lowercased(), ["notion.com", "notion.so"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return URL(string: "https://www.notion.com/front-static/favicon.ico")
        }
        let h = host.lowercased()
        if h == "google.com" || h.hasSuffix(".google.com") {
            let first = url.pathComponents.dropFirst().first.map { "/\($0)/" } ?? "/"
            var c = URLComponents(string: "https://t1.gstatic.com/faviconV2")
            c?.queryItems = [.init(name: "client", value: "SOCIAL"), .init(name: "type", value: "FAVICON"),
                             .init(name: "fallback_opts", value: "TYPE,SIZE,URL"),
                             .init(name: "url", value: "https://\(h)\(first)"), .init(name: "size", value: "64")]
            return c?.url
        }
        return URL(string: "https://icons.duckduckgo.com/ip3/\(host).ico")
    }

    var body: some View {
        // Cached in memory, so a row that's rebuilt (dragged to another section, a space switch)
        // shows its icon straight away instead of flashing its letter while it loads again.
        FaviconImage(url: iconURL, isPrivate: isPrivate) { image in
            if let image {
                // Every icon is a squircle, whatever shape the site sent. A little rounder than most sites' own
                // rounding, so white corners baked into an icon are cut off with it.
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .clipShape(.rect(cornerRadius: size * (chip ? 0.21 : 0.28), style: .continuous))
                    .padding(chip ? size * 0.12 : 0)
                    .background(chip ? AnyShapeStyle(Color.white.opacity(0.92)) : AnyShapeStyle(.clear),
                                in: .rect(cornerRadius: size * 0.28, style: .continuous))
            } else {
                Text((letter ?? host).prefix(1).uppercased())
                    .font(.system(size: size * 0.6, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(width: size, height: size)
                    .background(.quaternary, in: .rect(cornerRadius: size * 0.28, style: .continuous))
            }
        }
        .frame(width: size, height: size)
    }
}

/// The raised look of the selected tab or favourite: a light pill in light mode, a lifted
/// translucent one in dark mode, never darker than the sidebar.
/// A slot routed into the sidebar, where something dragged will land. Lit from above: a chamfered
/// rim that's dark along the top edge and catches the light along the bottom, a soft shadow cast
/// down inside from the top lip, and a floor a shade darker at the top than the bottom. Deeper
/// while it's the target.
struct SunkenSlot: View {
    var cornerRadius: CGFloat = 9
    var active = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let depth = active ? 1.0 : 0.8
        shape
            .fill(LinearGradient(colors: dark
                                    ? [.black.opacity(0.34 * depth), .black.opacity(0.2 * depth)]
                                    : [.black.opacity(0.085 * depth), .black.opacity(0.03 * depth)],
                                 startPoint: .top, endPoint: .bottom)
                .shadow(.inner(color: .black.opacity((dark ? 0.6 : 0.22) * depth), radius: 3, y: 2.5)))
            .overlay {
                // The chamfer: shadowed where it faces down, lit where it faces up.
                shape.strokeBorder(LinearGradient(stops: dark
                    ? [.init(color: .black.opacity(0.7 * depth), location: 0), .init(color: .black.opacity(0.3 * depth), location: 0.45),
                       .init(color: .white.opacity(0.14), location: 1)]
                    : [.init(color: .black.opacity(0.2 * depth), location: 0), .init(color: .black.opacity(0.06 * depth), location: 0.45),
                       .init(color: .white.opacity(0.95), location: 1)],
                    startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
            }
            .animation(Motion.snappy, value: active)
    }
}

struct SelectedFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.88)
    }
}

/// The opaque surface of floating panels (command bar, toasts, find), in the window's appearance.
struct PanelFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .dark ? Color(white: 0.17) : Color(white: 0.985)
    }
}

/// A tab's icon: its favicon, or a globe before it has a page.
@MainActor enum FaviconCache {
    static var images: [URL: NSImage] = [:]
    /// No disk cache or cookies, for private tabs' icons.
    static let ephemeral = URLSession(configuration: .ephemeral)

    /// A site's icon as a plain image, for places a view can't go, like a menu.
    static func load(_ site: URL) async -> NSImage? {
        guard let url = FaviconView(url: site).iconURL else { return nil }
        if let hit = images[url] { return hit }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode ?? 200 < 400, let image = NSImage(data: data) else { return nil }
        images[url] = image
        return image
    }
}

/// Loads a site icon once per launch and keeps it in memory.
private struct FaviconImage<Content: View>: View {
    let url: URL?
    var isPrivate = false
    @ViewBuilder let content: (NSImage?) -> Content
    @State private var image: NSImage?

    var body: some View {
        content(image ?? url.flatMap { FaviconCache.images[$0] })
            .task(id: url) {
                guard let url else { image = nil; return }
                if let hit = FaviconCache.images[url] { image = hit; return }
                image = nil
                guard let (data, response) = try? await (isPrivate ? FaviconCache.ephemeral : .shared).data(from: url),
                      (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let loaded = NSImage(data: data) else { return }
                FaviconCache.images[url] = loaded
                image = loaded
            }
    }
}

struct TabIcon: View {
    let tab: BrowserTab
    var size: CGFloat = 16

    var body: some View {
        if BuiltInPage.isOne(tab.url) {
            Image(systemName: BuiltInPage.symbol(tab.url))
                .font(.system(size: size * 0.75))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        } else if Welcome.isWelcome(tab.url) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else if let url = tab.url {
            FaviconView(url: url, size: size, isPrivate: tab.isPrivate)
        } else {
            Image(systemName: tab.isPrivate ? "eye.slash" : "globe")
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
        }
    }
}

// MARK: - AppKit bridges

/// The translucent window material behind the sidebar and around the page.
struct WindowMaterial: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
    }
}

/// Reaches the hosting NSWindow, to set it up and hide the traffic lights with the sidebar.
struct WindowAccessor: NSViewRepresentable {
    let configure: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.configure = configure
        return v
    }

    func updateNSView(_ v: Probe, context: Context) {
        v.configure = configure
        if let w = v.window { configure(w) }
    }

    final class Probe: NSView {
        var configure: (@MainActor (NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { configure?(window) }
        }
    }
}

/// A disclosure whose whole title line opens and closes it, not just the small arrow.
struct RowDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Motion.snappy) { configuration.isExpanded.toggle() } } label: {
                HStack(spacing: 6) {
                    configuration.label
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if configuration.isExpanded { configuration.content }
        }
    }
}

extension DisclosureGroupStyle where Self == RowDisclosureStyle {
    static var row: RowDisclosureStyle { RowDisclosureStyle() }
}

extension View {
    /// Liquid Glass (macOS 26) when `enabled`, otherwise the view unchanged. The glass draws in
    /// `shape`, fitted to the view's bounds, behind the view's own content — so callers skip
    /// their usual fill when this is on, or the fill would hide the glass.
    ///
    /// The system gives glass the shadow of something floating over a page: on macOS 26 it reaches some
    /// 40 pt. Glass that's part of the window (a tab, the address, a card) sits among neighbours a few
    /// points away, in lists and columns that clip, so there it's cut to its shape and gets the small
    /// shadow a selected tab has without glass. Only what really floats over the page keeps the system's.
    @ViewBuilder func liquidGlass(_ enabled: Bool, in shape: some Shape = Capsule(), floats: Bool = false) -> some View {
        if enabled {
            if floats {
                glassEffect(.regular, in: shape)
            } else {
                background { WindowGlass(shape: shape) }
            }
        } else {
            self
        }
    }
}

private struct WindowGlass<S: Shape>: View {
    @Environment(\.colorScheme) private var colorScheme
    let shape: S

    var body: some View {
        Color.clear
            .glassEffect(.regular, in: shape)
            .clipShape(shape)
            .shadow(color: .black.opacity(0.1), radius: 1.5, y: 1)
            // Made anew for light and dark: macOS leaves wide glass in the old one for some seconds.
            .id(colorScheme)
    }
}

// MARK: - Scrolling lists

/// Where a list is scrolled to. An object of its own rather than state of the list, so scrolling
/// re-renders only what reads it (the fade at the list's ends) and not every row on every frame.
@MainActor @Observable
final class ListScroll {
    private(set) var offset: CGFloat = 0
    private(set) var maxOffset: CGFloat = 0

    func set(offset: CGFloat, maxOffset: CGFloat) {
        if self.offset != offset { self.offset = offset }
        if self.maxOffset != maxOffset { self.maxOffset = maxOffset }
    }
}

// MARK: - Close buttons on tabs

/// Whether ⌘ is held, for buttons that offer something else while it is.
@MainActor @Observable
final class CommandKey {
    static let shared = CommandKey()
    private(set) var isDown = false
    @ObservationIgnored private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let down = event.modifierFlags.contains(.command)
            MainActor.assumeIsolated { self?.set(down) }
            return event
        }
        // ⌘-Tab: the key goes up in another app, which this one never hears.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.set(false) }
        }
    }

    private func set(_ down: Bool) { if isDown != down { isDown = down } }
}

/// The sign on a tab's close button. A pinned tab's is a minus, as it only unloads the tab and leaves
/// it in the list; with ⌘ held it turns into a cross, and closes the tab for good.
struct TabCloseGlyph: View {
    let tab: BrowserTab

    var body: some View {
        let offloads = tab.isPinned && !CommandKey.shared.isDown
        Image(systemName: offloads ? "minus" : "xmark")
            .contentTransition(Motion.reduced ? .identity : .symbolEffect(.replace.offUp))
            .animation(Motion.snappy, value: offloads)
            .accessibilityLabel(offloads ? String(localized: "Offload Tab") : String(localized: "Close Tab"))
    }
}

// MARK: - Scroll bars

/// Whether the page is scrolling. Not observed on purpose: nothing needs drawing again when it changes.
@MainActor final class PageMotion { var isScrolling = false }

extension EnvironmentValues {
    /// Set by `SteadyScrollView` for what's in it.
    @Entry var pageMotion: PageMotion?
}

extension View {
    /// `onHover`, but not for what only passes under the pointer while the page scrolls: that waits until it stops.
    func onRestingHover(_ action: @escaping (Bool) -> Void) -> some View { modifier(RestingHover(action: action)) }
}

private struct RestingHover: ViewModifier {
    @Environment(\.pageMotion) private var motion
    let action: (Bool) -> Void
    @State private var waiting: Task<Void, Never>?
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .onHover { over in
                waiting?.cancel()
                waiting = nil
                guard over, motion?.isScrolling == true else { set(over); return }
                waiting = Task {
                    while motion?.isScrolling == true {
                        try? await Task.sleep(for: .milliseconds(80))
                        if Task.isCancelled { return }
                    }
                    set(true)
                }
            }
            .onDisappear { waiting?.cancel() }
    }

    private func set(_ over: Bool) {
        guard over != isOver else { return }
        isOver = over
        action(over)
    }
}

/// A scroll view for pages of different lengths that take each other's place. With a mouse, macOS's
/// scroll bar takes room beside the content, and only once there's something to scroll, so a long page
/// sat further left than a short one. Here the content is always as wide as if the bar were there,
/// with the same room on the other side, so it stays centred and never moves. It changes nothing with
/// a trackpad, where the bar floats over the page.
struct SteadyScrollView<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var style = NSScroller.preferredScrollerStyle
    @State private var motion = PageMotion()

    var body: some View {
        let bar = style == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        GeometryReader { page in
            ScrollView {
                content
                    .frame(width: max(0, page.size.width - bar * 2))
                    .padding(.leading, bar)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onScrollPhaseChange { _, phase in motion.isScrolling = phase.isScrolling }
        }
        .environment(\.pageMotion, motion)
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
            style = NSScroller.preferredScrollerStyle
        }
    }
}
