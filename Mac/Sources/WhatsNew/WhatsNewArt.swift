import SwiftUI
import BrowserCore

// The moving pictures on What's New, made of the app's own parts. Each moves only while it's on screen in the window
// in front, and holds still with Reduce Motion.

/// Steps through a picture's scenes while there's someone to see them.
private struct Scenes<Content: View>: View {
    let count: Int
    let every: Double
    @ViewBuilder let content: (Int, _ isMoving: Bool) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var scene = 0
    @State private var isVisible = false

    private var isForced: Bool {
        #if DEBUG
        WhatsNew.Debug.shared.moves
        #else
        false
        #endif
    }

    var body: some View {
        let isMoving = isVisible && !reduceMotion && (activeState != .inactive || isForced)
        content(scene, isMoving)
            .onScrollVisibilityChange(threshold: 0.3) { isVisible = $0 }
            .task(id: isMoving) {
                while isMoving, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(every))
                    guard !Task.isCancelled else { return }
                    withAnimation(.smooth(duration: 0.9)) { scene = (scene + 1) % count }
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

/// The plugins that are new, each a tile.
struct PluginsArt: View {
    private static let new = ["scratchpad", "smart-folders"]

    var body: some View {
        let plugins = Self.new.compactMap(LibraryCatalog.plugin)
        HStack(spacing: 44) {
            ForEach(plugins) { plugin in
                VStack(spacing: 14) {
                    PluginIcon(plugin: plugin, size: 96)
                    Text(plugin.title).font(.system(size: 14, weight: .medium))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { StageColour(colours: plugins.map(\.tint)) }
    }
}

/// Tabs going to rest one after another, and one waking.
struct RestingTabsArt: View {
    private static let tabs: [(name: String, colour: Color)] = [
        ("Studio", .orange), ("Projects", .indigo), ("Brand Kit", .pink), ("Field Radio", .teal), ("Atlas", .green),
    ]

    var body: some View {
        Scenes(count: 6, every: 1.5) { scene, _ in
            VStack(spacing: 8) {
                ForEach(Self.tabs.indices, id: \.self) { i in
                    // The first is the one you're on.
                    row(i, isResting: i > 0 && scene >= Self.tabs.count - i && scene < 5)
                }
            }
            .frame(width: 270)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { StageColour(colours: [.teal, .indigo]) }
    }

    private func row(_ i: Int, isResting: Bool) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Self.tabs[i].colour.gradient).frame(width: 18, height: 18)
                .saturation(isResting ? 0 : 1)
            Text(verbatim: Self.tabs[i].name).font(.system(size: 13, weight: .medium))
            Spacer()
            Image(systemName: "moon.fill").font(.system(size: 11)).foregroundStyle(.secondary).opacity(isResting ? 1 : 0)
        }
        .opacity(isResting ? 0.5 : 1)
        .padding(.horizontal, 12).frame(height: 38)
        .background(Color(nsColor: .textBackgroundColor).opacity(isResting ? 0.35 : 0.85), in: .rect(cornerRadius: 11, style: .continuous))
    }
}

/// The lock, and what it stands for.
struct SecurityArt: View {
    var body: some View {
        Image(systemName: "lock.shield.fill")
            .font(.system(size: 112, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.blue)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { StageColour(colours: [.blue, .cyan]) }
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
