import SwiftUI
import BrowserCore

// The moving pictures on What's New: some made of the app's own parts, some short films. Each moves only while it's on screen in the window
// in front, and holds still with Reduce Motion.

/// Tells a picture whether there's someone to see it move.
private struct WhileSeen<Content: View>: View {
    @ViewBuilder let content: (_ isMoving: Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var isVisible = false

    private var isForced: Bool {
        #if DEBUG
        WhatsNew.Debug.shared.moves
        #else
        false
        #endif
    }

    var body: some View {
        content(isVisible && !reduceMotion && (activeState != .inactive || isForced))
            .onScrollVisibilityChange(threshold: 0.3) { isVisible = $0 }
    }
}

/// Steps through a picture's scenes while it's seen.
private struct Scenes<Content: View>: View {
    let count: Int
    let every: Double
    @ViewBuilder let content: (Int, _ isMoving: Bool) -> Content
    @State private var scene = 0

    var body: some View {
        WhileSeen { isMoving in
            content(scene, isMoving)
                .task(id: isMoving) {
                    while isMoving, !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(every))
                        guard !Task.isCancelled else { return }
                        withAnimation(.smooth(duration: 0.9)) { scene = (scene + 1) % count }
                    }
                }
        }
    }
}

/// The window rearranging itself, in this Space's colour.
struct LayoutsArt: View {
    @Environment(Browser.self) private var browser

    private static let layouts: [LayoutPreferences] = [
        .init(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .sidebar),
        .init(tabLayout: .sidebar, tabDensity: .comfortable, addressBarPlacement: .floating),
        .init(tabLayout: .sidebar, tabDensity: .compact, addressBarPlacement: .sidebar),
        .init(tabLayout: .top, tabDensity: .comfortable, addressBarPlacement: .top),
    ]

    var body: some View {
        Scenes(count: Self.layouts.count, every: 2.8) { scene, _ in
            LayoutPicture(space: browser.currentSpace, layout: Self.layouts[scene], glass: browser.library.liquidGlassConfiguration)
                .padding(.horizontal, 32).padding(.top, 32).padding(.bottom, 8)
        }
        .background { StageColour(colours: SpacePalette.swatch(for: browser.currentSpace)) }
    }
}

/// One icon whose liquid keeps moving as it changes colour.
struct AppIconArt: View {
    @Environment(\.colorScheme) private var scheme
    @State private var player = OrbPlayer()

    private static let colours: [(AppIconDesign.Color, Double)] = [
        (.flame, 0), (.rgb(0xFF57A2), 0.4), (.rgb(0x0A84FF), 0.55), (.gold, 0), (.rgb(0x8E4DFF), 0.6), (.rgb(0x12A5B5), 0.7),
    ]
    private static let designs: [AppIconDesign] = colours.enumerated().map { i, c in
        AppIconDesign(shape: OrbShape.all[i * 3 % OrbShape.all.count].id, color: c.0, highlights: c.1)
    }

    var body: some View {
        Scenes(count: Self.designs.count, every: 3.4) { scene, isMoving in
            ZStack {
                AppIconPreview(design: Self.designs[scene], isDark: scheme == .dark, side: 208, player: player)
                    .id(scene)
                    .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { StageColour(colours: [Color(Self.designs[scene].body)]) }
            .onChange(of: isMoving, initial: true) { if isMoving { player.play() } else { player.stop() } }
        }
    }
}

/// A window taking on one theme after another, over the theme's own colours.
struct ThemesArt: View {
    private struct Theme { let points: [ThemePoint]; let grain: Double }
    private static let themes: [Theme] = zip(SpacePalette.mixes.map(\.points), [0.55, 0.0, 0.8, 0.3, 0.6, 0.0]).map(Theme.init)

    var body: some View {
        Scenes(count: Self.themes.count, every: 3.1) { scene, _ in
            let theme = Self.themes[scene], colours = SpacePalette.swatch(theme.points)
            WindowPicture(plan: WindowPlan(layout: .sidebar, density: .comfortable, address: .sidebar),
                          glass: LiquidGlassConfiguration(isMasterOn: true), tint: colours.first ?? .clear, tintOpacity: 0.55)
                .frame(width: 640, height: 640 * WindowPlan.size.height / WindowPlan.size.width)
                // Close in on the sidebar: that's what a theme colours.
                .padding(.leading, 40).padding(.top, 40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    ZStack {
                        LinearGradient(colors: colours.count > 1 ? colours : colours + colours, startPoint: .topLeading, endPoint: .bottomTrailing)
                        SurfaceGrain(amount: theme.grain)
                    }
                    .id(scene)
                    .transition(.opacity)
                }
        }
    }
}

/// A short film of a feature, silent and looping, over a still of it. The still is all there is with Reduce Motion. The
/// films are drawn in `website/scripts/whats-new-anim/1-5`, and the website has larger copies.
struct ClipArt: View {
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let id = "whats-new-\(name)"
        WhileSeen { isMoving in
            Color.clear
                .overlay {
                    if let still = LibraryArt.poster(id) { Image(nsImage: still).resizable().aspectRatio(contentMode: .fill) }
                }
                .overlay {
                    if !reduceMotion, let url = LibraryArt.clip(id) { LoopingPlayer(url: url, playing: isMoving) }
                }
                .clipped()
        }
    }
}

/// A soft wash of colour behind a picture.
private struct StageColour: View {
    let colours: [Color]

    var body: some View {
        LinearGradient(colors: colours.count > 1 ? colours : colours + colours, startPoint: .topLeading, endPoint: .bottomTrailing)
            .opacity(0.22)
    }
}
