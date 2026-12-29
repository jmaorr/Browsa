import BrowserCore
import SwiftUI

/// A small Browsa window, laid out the way the choices in Settings lay out the real one. Each part is one view with a
/// place in every layout, so a pick moves the tabs and the address from where they were to where they go.
///
/// Everything is placed in the points of a real window and scaled to fit. Decorative, so VoiceOver reads the choices
/// instead.
struct WindowPicture: View {
    let plan: WindowPlan
    /// The parts that are Liquid Glass.
    let glass: LiquidGlassConfiguration
    /// What the window's Space lays over it, and how strongly.
    let tint: Color
    let tintOpacity: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let k = min(proxy.size.width / WindowPlan.size.width, proxy.size.height / WindowPlan.size.height)
            WindowPictureContent(plan: plan, glass: glass, tint: tint, tintOpacity: tintOpacity, k: k)
                .frame(width: WindowPlan.size.width * k, height: WindowPlan.size.height * k)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.55, bounce: 0.14), value: plan)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The window picture on a wash of the Space's colour: over the choices in Settings and in the
/// welcome page's look card.
struct LayoutPicture: View {
    let space: Space?
    let layout: LayoutPreferences
    let glass: LiquidGlassConfiguration
    var inset: CGFloat = 24
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let surface = space.map { SpacePalette.surface(for: $0, dark: colorScheme == .dark) }
        let color = space.map { SpacePalette.color(for: $0) } ?? .accentColor
        WindowPicture(plan: WindowPlan(layout: layout.tabLayout, density: layout.tabDensity, address: layout.addressBarPlacement),
                      glass: glass,
                      tint: surface.map { Color(nsColor: $0.color) } ?? .clear, tintOpacity: surface?.opacity ?? 0)
            .padding(inset)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(colors: [color.opacity(colorScheme == .dark ? 0.34 : 0.22), color.opacity(colorScheme == .dark ? 0.14 : 0.08)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
    }
}

/// Where everything goes in the picture's window, in its points from the leading top corner.
struct WindowPlan: Equatable {
    static let size = CGSize(width: 820, height: 440)
    static let tabs = 4

    let layout: TabLayout
    let density: TabDensity
    let address: AddressBarPlacement

    enum Arrangement { case expanded, rail, top }
    var arrangement: Arrangement { layout == .top ? .top : density == .compact ? .rail : .expanded }

    private var width: CGFloat { Self.size.width }
    private var height: CGFloat { Self.size.height }

    /// The page, the one card on the window.
    var page: CGRect {
        let left: CGFloat = switch arrangement { case .expanded: 192; case .rail: 48; case .top: 6 }
        let top: CGFloat = switch arrangement {
        case .expanded: address == .top ? 38 : 6
        case .rail: 38
        case .top: address == .top ? 76 : 41
        }
        return CGRect(x: left, y: top, width: width - left - 6, height: height - top - 6)
    }

    var addressBar: CGRect {
        switch (arrangement, address) {
        case (_, .floating): CGRect(x: page.midX - 160, y: page.minY + 12, width: 320, height: 34)
        case (_, .integrated): CGRect(x: page.minX + 74, y: page.minY + 3, width: 300, height: 28)
        case (.rail, _): CGRect(x: 158, y: 5, width: width - 196, height: 28)
        case (.expanded, .top): CGRect(x: 192, y: 5, width: width - 230, height: 28)
        case (.expanded, _): CGRect(x: 8, y: 37, width: 176, height: 28)
        case (.top, .top): CGRect(x: 78, y: 43, width: width - 84, height: 28)
        // The tab you're on is the address.
        case (.top, _): tab(0)
        }
    }
    var showsAddressBar: Bool { !(arrangement == .top && address == .tabBar) }

    /// Back, forward and reload.
    func navigation(_ i: Int) -> CGPoint {
        let i = CGFloat(i)
        return switch (arrangement, address) {
        case (_, .integrated): CGPoint(x: page.minX + 18 + i * 21, y: page.minY + 17)
        case (_, .floating): CGPoint(x: addressBar.minX + 20 + i * 21, y: addressBar.midY)
        case (.rail, _): CGPoint(x: 102 + i * 21, y: 19)
        case (.expanded, _): CGPoint(x: 132 + i * 21, y: 19)
        case (.top, _): CGPoint(x: 18 + i * 21, y: 57)
        }
    }

    /// The sidebar's first row, under what's above it.
    private var firstRow: CGFloat { arrangement == .rail ? 44 : address == .sidebar ? 76 : 44 }

    var newTab: CGRect {
        switch arrangement {
        case .expanded: CGRect(x: 8, y: firstRow, width: 176, height: 28)
        case .rail: CGRect(x: 8, y: firstRow, width: 32, height: 26)
        case .top: CGRect(x: tab(Self.tabs - 1).maxX + 4, y: 7, width: 28, height: 28)
        }
    }

    func tab(_ i: Int) -> CGRect {
        let i = CGFloat(i)
        return switch arrangement {
        case .expanded: CGRect(x: 8, y: firstRow + 31 + i * 31, width: 176, height: 28)
        case .rail: CGRect(x: 8, y: firstRow + 30 + i * 36, width: 32, height: 32)
        case .top: CGRect(x: 170 + i * 124, y: 7, width: 120, height: 28)
        }
    }

    /// The capsule of Spaces and the panel's button at the sidebar's foot. With no sidebar they fade where they are:
    /// only the tabs and the address cross the page.
    var spaces: CGRect {
        arrangement == .rail ? CGRect(x: 11, y: height - 118, width: 26, height: 82) : CGRect(x: 55, y: height - 36, width: 82, height: 26)
    }
    func space(_ i: Int) -> CGPoint {
        let i = CGFloat(i)
        return arrangement == .rail ? CGPoint(x: spaces.midX, y: spaces.minY + 17 + i * 24)
            : CGPoint(x: spaces.minX + 17 + i * 24, y: spaces.midY)
    }

    var sidebarButton: CGPoint { CGPoint(x: 78, y: 19) }
    var panelButton: CGPoint {
        arrangement == .rail ? CGPoint(x: 24, y: height - 19) : CGPoint(x: 173, y: height - 23)
    }
}

// MARK: - The window

private struct WindowPictureContent: View {
    let plan: WindowPlan
    let glass: LiquidGlassConfiguration
    let tint: Color
    let tintOpacity: Double
    let k: CGFloat

    private var arrangement: WindowPlan.Arrangement { plan.arrangement }
    private var hasSidebar: Bool { arrangement != .top }
    /// On the page, the controls are white like its own text.
    private var isOnPage: Bool { plan.address == .integrated || plan.address == .floating }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16 * k, style: .continuous)
        ZStack {
            foot
            PicturePage(k: k)
                .modifier(Placed(rect: plan.page, k: k))
            chrome
            addressBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Color(nsColor: .windowBackgroundColor)
            tint.opacity(tintOpacity)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5) }
        .background { shape.fill(.black).shadow(color: .black.opacity(0.28), radius: 14, y: 8) }
        .font(.system(size: 13 * k))
    }

    @ViewBuilder private var chrome: some View {
        ForEach(0..<3, id: \.self) { i in
            Circle().fill([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.26)][i])
                .modifier(Placed(rect: CGRect(x: 11 + CGFloat(i) * 18, y: arrangement == .top ? 15 : 13, width: 12, height: 12), k: k))
        }
        symbol("sidebar.leading", at: plan.sidebarButton, shown: hasSidebar)
        symbol("sidebar.trailing", at: CGPoint(x: WindowPlan.size.width - 20, y: 21), shown: !hasSidebar)

        HStack(spacing: 9 * k) {
            Image(systemName: "plus").frame(width: 16 * k)
            if arrangement == .expanded { Text("New Tab").fixedSize().transition(.opacity) }
        }
        .foregroundStyle(.secondary)
        .modifier(PlacedRow(rect: plan.newTab, isIcon: arrangement != .expanded, k: k))

        ForEach(0..<WindowPlan.tabs, id: \.self) { i in
            PictureTab(index: i, isIcon: arrangement == .rail, k: k)
                .modifier(PlacedRow(rect: plan.tab(i), isIcon: arrangement == .rail, isRaised: i == 0,
                                    isGlass: glass.isEnabled(.activeTab), k: k))
        }

        // The Space you're in, by name, before the tabs across the top.
        HStack(spacing: 6 * k) {
            Image(systemName: "house.fill").font(.system(size: 11.5 * k, weight: .medium))
            Text(verbatim: "Personal").font(.system(size: 13 * k, weight: .medium))
        }
        .fixedSize()
        .modifier(PlacedAt(point: CGPoint(x: 118, y: 21), k: k))
        .opacity(hasSidebar ? 0 : 1)
    }

    /// The foot of the sidebar, which the page covers as the sidebar goes.
    private var foot: some View {
        Group {
            PictureRaised(radius: 13, isGlass: glass.isEnabled(.spaceSwitcher), k: k)
                .modifier(Placed(rect: plan.spaces, k: k))
            ForEach(0..<3, id: \.self) { i in
                Image(systemName: ["house.fill", "briefcase.fill", "airplane"][i])
                    .font(.system(size: 11.5 * k, weight: .medium))
                    .opacity(i == 0 ? 1 : 0.45)
                    .modifier(PlacedAt(point: plan.space(i), k: k))
            }
            symbol("sidebar.trailing", at: plan.panelButton)
        }
        .opacity(hasSidebar ? 1 : 0)
    }

    @ViewBuilder private var addressBar: some View {
        let shows = plan.showsAddressBar, isFloating = plan.address == .floating
        // Its two materials, one over the other, so it changes as it travels.
        PictureRaised(radius: 9, isGlass: glass.isEnabled(.addressBar), k: k)
            .modifier(Placed(rect: plan.addressBar, k: k))
            .opacity(shows && !isOnPage ? 1 : 0)
        PictureGlass(k: k)
            .modifier(Placed(rect: plan.addressBar, k: k))
            .opacity(isFloating ? 1 : 0)

        HStack(spacing: 8 * k) {
            PictureSiteIcon(size: 16, k: k)
            Text(verbatim: "studio.example")
            if plan.address == .integrated {
                Text(verbatim: "/  Studio").opacity(0.55).transition(.opacity)
            }
        }
        .fixedSize()
        .padding(.leading, (isFloating ? 70 : 0) * k)
        .foregroundStyle(isOnPage ? .white : .primary)
        .modifier(PlacedRow(rect: plan.addressBar, isIcon: false, k: k))
        .opacity(shows ? 1 : 0)

        ForEach(0..<3, id: \.self) { i in
            Image(systemName: ["chevron.backward", "chevron.forward", "arrow.clockwise"][i])
                .font(.system(size: 12 * k, weight: .medium))
                .foregroundStyle(isOnPage ? .white : .primary)
                .opacity(!shows ? 0 : i == 1 ? 0.3 : 0.7)
                .modifier(PlacedAt(point: plan.navigation(i), k: k))
        }
    }

    private func symbol(_ name: String, at point: CGPoint, shown: Bool = true) -> some View {
        Image(systemName: name).font(.system(size: 13 * k)).foregroundStyle(.secondary)
            .opacity(shown ? 1 : 0)
            .modifier(PlacedAt(point: point, k: k))
    }
}

// MARK: - Placing

/// Puts a part where the plan says. In a right-to-left language the window is the other way round.
private struct Placed: ViewModifier {
    let rect: CGRect
    let k: CGFloat

    func body(content: Content) -> some View {
        content
            .frame(width: rect.width * k, height: rect.height * k)
            .modifier(PlacedAt(point: CGPoint(x: rect.midX, y: rect.midY), k: k))
    }
}

private struct PlacedAt: ViewModifier {
    let point: CGPoint
    let k: CGFloat
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        content.position(x: (direction == .rightToLeft ? WindowPlan.size.width - point.x : point.x) * k, y: point.y * k)
    }
}

/// A row of an icon and a name, cut off at its edge, or the icon alone in the middle.
private struct PlacedRow: ViewModifier {
    let rect: CGRect
    let isIcon: Bool
    var isRaised = false
    var isGlass = false
    let k: CGFloat

    func body(content: Content) -> some View {
        content
            .lineLimit(1)
            .padding(.leading, (isIcon ? (rect.width - 16) / 2 : isRaised || rect.width > 100 ? 9 : 0) * k)
            .frame(width: rect.width * k, height: rect.height * k, alignment: .leading)
            .clipShape(.rect(cornerRadius: 8 * k, style: .continuous))
            .background { if isRaised { PictureRaised(radius: 8, isGlass: isGlass, k: k) } }
            .modifier(Placed(rect: rect, k: k))
    }
}

// MARK: - Parts

private struct PictureTab: View {
    let index: Int
    let isIcon: Bool
    let k: CGFloat

    private static let others: [(title: String, symbol: String, color: Color)] = [
        ("Projects", "square.grid.2x2.fill", .indigo), ("Brand Kit", "swatchpalette.fill", .orange), ("Field Radio", "waveform", .teal),
    ]

    var body: some View {
        HStack(spacing: 9 * k) {
            if index == 0 {
                PictureSiteIcon(size: 16, k: k)
            } else {
                let tab = Self.others[index - 1]
                RoundedRectangle(cornerRadius: 4.5 * k, style: .continuous)
                    .fill(tab.color.gradient)
                    .frame(width: 16 * k, height: 16 * k)
                    .overlay { Image(systemName: tab.symbol).font(.system(size: 8 * k, weight: .bold)).foregroundStyle(.white) }
            }
            Text(verbatim: index == 0 ? "Studio" : Self.others[index - 1].title).fixedSize()
                .opacity(isIcon ? 0 : index == 0 ? 1 : 0.75)
        }
    }
}

/// The raised fill of the tab you're on, the address and the Spaces.
private struct PictureRaised: View {
    let radius: CGFloat
    /// Clearer, with light along its edge.
    var isGlass = false
    let k: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius * k, style: .continuous)
        shape
            .fill(.white.opacity(colorScheme == .dark ? (isGlass ? 0.08 : 0.13) : (isGlass ? 0.42 : 0.75)))
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(colorScheme == .dark ? 0.5 : 1), .white.opacity(colorScheme == .dark ? 0.12 : 0.5)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(0.75, k))
                    .opacity(isGlass ? 1 : 0)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.08), radius: 2 * k, y: 1 * k)
    }
}

/// Glass, near enough at this size. Drawn, because the real one doesn't scale down with the picture.
private struct PictureGlass: View {
    let k: CGFloat

    var body: some View {
        Capsule()
            .fill(Color(red: 0.24, green: 0.17, blue: 0.15).opacity(0.78))
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom),
                          lineWidth: max(0.5, k))
            .shadow(color: .black.opacity(0.25), radius: 8 * k, y: 3 * k)
    }
}

/// The studio's icon: a small glowing ember, as in the iPhone app's picture.
private struct PictureSiteIcon: View {
    let size: CGFloat
    let k: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27 * k, style: .continuous)
            .fill(RadialGradient(colors: [Color(red: 1, green: 0.76, blue: 0.42), Color(red: 0.95, green: 0.32, blue: 0.08),
                                          Color(red: 0.36, green: 0.05, blue: 0.02)],
                                 center: UnitPoint(x: 0.66, y: 0.3), startRadius: 0, endRadius: size * 0.95 * k))
            .frame(width: size * k, height: size * k)
    }
}

/// The made-up studio's website from the iPhone app's picture. Its art keeps its size and the page is a window onto it,
/// so it's drawn once and only moved while the layout changes.
private struct PicturePage: View {
    let k: CGFloat
    private static let color = (red: 29.0 / 255, green: 8.0 / 255, blue: 4.0 / 255)

    var body: some View {
        Color(red: Self.color.red, green: Self.color.green, blue: Self.color.blue)
            .overlay(alignment: .bottomTrailing) {
                Rectangle().fill(.white)
                    .colorEffect(ShaderLibrary.pageArt(
                        .float2(WindowPlan.size.width * k, WindowPlan.size.height * k), .float(max(k, 0.01)), .float(1440), .float(0),
                        .float2(4.3, 0.9), .float3(Self.color.red, Self.color.green, Self.color.blue)))
                    .frame(width: WindowPlan.size.width * k, height: WindowPlan.size.height * k)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: -9 * k) {
                    Text(verbatim: "Room")
                    Text(verbatim: "to think.")
                }
                .font(.system(size: 54 * k, weight: .semibold))
                .tracking(-1.9 * k)
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.leading, 28 * k)
                .padding(.bottom, 24 * k)
            }
            .clipShape(.rect(cornerRadius: 10 * k, style: .continuous))
    }
}
