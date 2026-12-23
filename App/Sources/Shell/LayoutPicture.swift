import SwiftUI

/// The two ways Browsa can use the iPhone Duo's screen.
enum BrowsingLayout: String, CaseIterable, Identifiable {
    case sideControls, fullWidth
    var id: String { rawValue }
}

/// A small iPhone Duo with Browsa on it. It opens and folds, its sidebar comes and goes, and its controls
/// move from one layout to the other.
///
/// Everything is placed in the real displays' points (951 by 669 inside, 466 by 678 outside) and scaled to
/// fit, so the controls sit where the app puts them. The device is drawn: Apple's own bezel artwork can't
/// be built into an app. Decorative, so VoiceOver reads the choices instead.
@Animatable
struct LayoutPicture: View {
    @AnimatableIgnored let layout: BrowsingLayout
    @AnimatableIgnored let showsClock: Bool
    /// The sidebar: 0 hidden, 1 docked beside the page.
    var dock: Double
    /// The hinge: 0 open flat, 1 closed.
    var fold: Double

    static let device = CGSize(width: LayoutFold.half * 2, height: LayoutFold.height)
    static let aspectRatio = device.width / device.height
    /// Room round the device for the half that swings out towards you.
    private static let room = CGSize(width: 40, height: 80)

    init(layout: BrowsingLayout, showsClock: Bool, dock: Double, fold: Double) {
        self.layout = layout
        self.showsClock = showsClock
        self.dock = dock
        self.fold = fold
    }

    var body: some View {
        GeometryReader { proxy in
            let k = proxy.size.width / Self.device.width
            let size = CGSize(width: (Self.device.width + Self.room.width * 2) * k,
                              height: (Self.device.height + Self.room.height * 2) * k)
            let turn = min(max(fold, 0), 1)
            let duo = LayoutFold(angle: turn * .pi, hinge: CGPoint(x: size.width / 2, y: size.height / 2), k: k)
            ZStack {
                DuoSpine(duo: duo)
                DuoStillHalf(layout: layout, showsClock: showsClock, dock: dock, duo: duo)
                DuoSwingingHalf(layout: layout, showsClock: showsClock, dock: dock, duo: duo)
            }
            .frame(width: size.width, height: size.height)
            // One picture, drawn in one go. As separate layers, each strip of metal was redrawn at full size on
            // every frame of a fold, which was too slow to keep up with the screen.
            .drawingGroup()
            // Outside it, because it spreads further than the device's room.
            .background { DuoShadow(duo: duo) }
            // Shut, it's half as wide, so it slides over to stay in the middle.
            .offset(x: -(LayoutFold.half - LayoutFold.spine) / 2 * k * turn * turn * (3 - 2 * turn))
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .aspectRatio(Self.aspectRatio, contentMode: .fit)
        // The picture is of a device, so it doesn't mirror in right-to-left languages.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityHidden(true)
    }
}

private func mix(_ a: CGFloat, _ b: CGFloat, _ x: Double) -> CGFloat { a + (b - a) * x }

private enum PictureColors {
    static let pageRGB = (red: 29.0 / 255, green: 8.0 / 255, blue: 4.0 / 255)
    static let page = Color(red: pageRGB.red, green: pageRGB.green, blue: pageRGB.blue)
}

// MARK: - Device

private enum DuoColors {
    /// Pale polished metal, a little warm. Above 1 is a glint.
    static func metal(_ light: Double) -> Color {
        let light = min(1, max(0, light))
        return Color(red: light, green: light * 0.988, blue: light * (0.945 + 0.045 * light))
    }
    static let insideGlass = Color(red: 0.15, green: 0.152, blue: 0.16)
    static let coverGlass = Color(white: 0.01)
}

/// The metal frame round one face: reflections that change along it and slide as it turns, a dark outer edge,
/// and a bright line where it meets the glass.
private struct DuoFrame: View {
    /// The side of the swinging half it's on, or nil for the half that stays put.
    let face: LayoutFold.Face?
    let duo: LayoutFold

    private static let reflections: [(Double, Double)] = [
        (0, 0.7), (0.05, 0.98), (0.09, 1), (0.13, 0.52), (0.19, 0.74), (0.24, 0.44), (0.31, 0.82), (0.36, 1), (0.40, 0.95),
        (0.45, 0.5), (0.5, 0.72), (0.56, 1), (0.61, 0.9), (0.66, 0.46), (0.73, 0.78), (0.78, 0.5), (0.85, 0.96), (0.9, 1),
        (0.95, 0.56), (1, 0.7),
    ]

    var body: some View {
        let k = duo.k, rim = face == .cover ? LayoutFold.coverGlass : LayoutFold.insideGlass
        let edge = face.map { duo.path(LayoutFold.body.outline, on: $0) } ?? duo.still(LayoutFold.body)
        let glass = face.map { duo.path(rim.outline, on: $0) } ?? duo.still(rim)
        // The point the reflections go round.
        let middle = face == .cover ? duo.point(LayoutFold.half / 2, 0, depth: -LayoutFold.thickness) : duo.hinge
        ZStack {
            edge.fill(AngularGradient(
                stops: Self.reflections.map { .init(color: DuoColors.metal($0.1), location: $0.0) },
                center: UnitPoint(x: middle.x / (duo.hinge.x * 2), y: middle.y / (duo.hinge.y * 2)),
                angle: .radians(face == nil ? 0 : duo.angle * 0.6)))
            edge.stroke(DuoColors.metal(0.16).opacity(0.75), lineWidth: 2.4 * k)
            glass.stroke(DuoColors.metal(0.22).opacity(0.7), lineWidth: 4.6 * k)
            glass.stroke(DuoColors.metal(1).opacity(0.75), lineWidth: 1.8 * k)
        }
        .clipShape(FixedShape(edge))
    }
}

/// The frame seen side on, as thick as the real one: a rounded rail, polished along its middle.
private struct DuoEdge: View {
    let duo: LayoutFold

    /// How far in from each side of the rail a slice starts, and how bright it is.
    private static let rail: [(top: Double, bottom: Double, light: Double)] = [
        (0, 1, 0.24), (0.03, 0.97, 0.46), (0.07, 0.93, 0.62), (0.12, 0.88, 0.74), (0.18, 0.82, 0.84),
        (0.24, 0.52, 0.94), (0.29, 0.44, 1.08), (0.56, 0.8, 0.7), (0.61, 0.75, 0.56), (0.65, 0.71, 0.48),
    ]

    var body: some View {
        // The room's light slides down the rail as it swings.
        let slide = 0.16 * duo.cosine
        ZStack {
            ForEach(Self.rail.indices, id: \.self) { i in
                let slice = Self.rail[i]
                duo.side(from: slice.top, to: slice.bottom).fill(LinearGradient(stops: [
                    .init(color: DuoColors.metal(slice.light * 0.7), location: 0),
                    .init(color: DuoColors.metal(slice.light), location: 0.24 + slide),
                    .init(color: DuoColors.metal(slice.light * 1.12), location: 0.34 + slide),
                    .init(color: DuoColors.metal(slice.light * 0.74), location: 0.52 + slide),
                    .init(color: DuoColors.metal(slice.light * 0.92), location: 0.74 + slide),
                    .init(color: DuoColors.metal(slice.light * 0.62), location: 1),
                ], startPoint: .top, endPoint: .bottom))
            }
        }
    }
}

/// The brushed metal of the hinge, seen beside the shut Duo.
private struct DuoSpine: View {
    let duo: LayoutFold

    var body: some View {
        let path = duo.spinePath, box = path.boundingRect
        let wide = duo.hinge.x * 2, tall = duo.hinge.y * 2
        ZStack {
            path.fill(LinearGradient(stops: [
                .init(color: DuoColors.metal(0.3), location: 0), .init(color: DuoColors.metal(0.7), location: 0.05),
                .init(color: DuoColors.metal(1), location: 0.12), .init(color: DuoColors.metal(0.6), location: 0.21),
                .init(color: DuoColors.metal(0.5), location: 0.28), .init(color: DuoColors.metal(0.86), location: 0.4),
                .init(color: DuoColors.metal(0.3), location: 0.49),
            ], startPoint: UnitPoint(x: box.minX / wide, y: 0.5), endPoint: UnitPoint(x: box.maxX / wide, y: 0.5)))
            path.fill(LinearGradient(colors: [.black.opacity(0.3), .clear, .black.opacity(0.18), .clear, .black.opacity(0.34)],
                                     startPoint: UnitPoint(x: 0.5, y: box.minY / tall), endPoint: UnitPoint(x: 0.5, y: box.maxY / tall)))
        }
        .opacity(duo.cosine < 0 ? 1 : 0)
    }
}

/// The Duo's shadow, from its outline alone, so it isn't worked out again when only the screen changes.
private struct DuoShadow: View {
    let duo: LayoutFold

    var body: some View {
        ZStack {
            duo.still(LayoutFold.body).fill(.black)
            duo.path(LayoutFold.body.outline, on: .cover).fill(.black)
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.22), radius: 64 * duo.k, y: 38 * duo.k)
    }
}

private struct DuoCaps: View {
    let isStill: Bool
    let duo: LayoutFold

    var body: some View {
        ForEach([true, false], id: \.self) { isTop in
            let cap = isTop ? LayoutFold.topCap : LayoutFold.bottomCap
            (isStill ? duo.still(cap) : duo.path(cap.outline, on: .inside)).stroke(.black.opacity(0.5), lineWidth: max(0.5, duo.k))
        }
    }
}

/// The half that stays facing you, which dims as the other one closes over it. While the Duo is flat it shows the
/// whole screen by itself, so nothing is drawn twice.
private struct DuoStillHalf: View {
    let layout: BrowsingLayout
    let showsClock: Bool
    let dock: Double
    let duo: LayoutFold

    var body: some View {
        ZStack {
            DuoFrame(face: nil, duo: duo)
            duo.still(LayoutFold.insideGlass).fill(DuoColors.insideGlass)
            DuoCaps(isStill: true, duo: duo)
        }
        .zIndex(0)
        FlatOpenScreen(layout: layout, showsClock: showsClock, dock: dock, duo: duo)
            .overlay { Color.black.opacity(1 - duo.stillLight) }
            .overlay { DuoCrease(duo: duo) }
            .clipShape(FixedShape(duo.still(duo.isFlat ? LayoutFold.flatScreen
                                            : duo.cosine > 0 ? LayoutFold.insideScreenPastHinge : LayoutFold.insideScreen)))
            .environment(\.isPictureArtStill, duo.isShut)
            // Flat, it lies over the other half's frame; folding, that half passes in front of it.
            .zIndex(duo.isFlat ? 2 : 0)
    }
}

/// The half that swings over: the open screen on one side, the cover screen on the other, and metal between.
private struct DuoSwingingHalf: View {
    let layout: BrowsingLayout
    let showsClock: Bool
    let dock: Double
    let duo: LayoutFold

    var body: some View {
        let showsCover = duo.isVisible(.cover), showsInside = duo.isVisible(.inside) && !duo.isFlat
        ZStack {
            DuoEdge(duo: duo)
            DuoFrame(face: showsCover ? .cover : .inside, duo: duo)

            ZStack {
                duo.bent(LayoutFold.insideGlass.outline, past: 0).fill(DuoColors.insideGlass)
                DuoCaps(isStill: false, duo: duo)
                // Out of sight, it doesn't follow the sidebar.
                FlatOpenScreen(layout: layout, showsClock: showsClock, dock: showsInside ? dock : 0, duo: duo)
                    .modifier(FoldGlass(duo: duo, face: .inside, screen: CGRect(x: -475.5, y: -334.5, width: 951, height: 669),
                                        edgeLoss: 0.55, light: duo.stillLight))
                    .overlay { DuoCrease(duo: duo) }
                    .clipShape(FixedShape(duo.bent(LayoutFold.insideScreen.outline, past: 1)))
                    .opacity(showsInside ? 1 : 0)
                    .environment(\.isPictureArtStill, !showsInside)
            }
            .opacity(showsCover ? 0 : 1)

            ZStack {
                duo.path(LayoutFold.coverGlass.outline, on: .cover).fill(DuoColors.coverGlass)
                FlatClosedScreen(layout: layout, showsClock: showsClock, duo: duo)
                    .modifier(FoldGlass(duo: duo, face: .cover, screen: FlatClosedScreen.place,
                                        edgeLoss: 0.35, light: 1 - 0.35 * duo.sine * duo.sine))
                    .clipShape(FixedShape(duo.path(LayoutFold.coverScreen.outline, on: .cover)))
                    .environment(\.isPictureArtStill, !showsCover)
                duo.path(LayoutFold.camera.outline, on: .cover).fill(.black)
            }
            .opacity(showsCover ? 1 : 0)
        }
        .zIndex(1)
    }
}

private extension EnvironmentValues {
    /// The art doesn't drift while it's out of sight.
    @Entry var isPictureArtStill = false
}

private extension LayoutFold {
    /// How bright the open screen is: full when flat, and dim by the time the other half stands up.
    var stillLight: Double { 1 - 0.6 * (1 - max(0, cosine)) }
}

/// The soft shade where the inner screen bends.
private struct DuoCrease: View {
    let duo: LayoutFold

    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.12), location: 0.2),
                               .init(color: .black.opacity(0.42), location: 0.4), .init(color: .black.opacity(0.5), location: 0.5),
                               .init(color: .black.opacity(0.42), location: 0.6), .init(color: .black.opacity(0.12), location: 0.8),
                               .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing)
            .frame(width: 110 * duo.k)
            .position(x: duo.hinge.x, y: duo.hinge.y)
            .opacity(duo.sine)
    }
}

/// `FoldGlass.metal`, set up for one side of the swinging half.
private struct FoldGlass: ViewModifier {
    let duo: LayoutFold
    let face: LayoutFold.Face
    /// Where the flat picture is, in device points from the hinge.
    let screen: CGRect
    let edgeLoss: Double
    let light: Double

    private static let blur: CGFloat = 34

    func body(content: Content) -> some View {
        let k = duo.k, reach = 3 * Self.blur * k
        content
            .compositingGroup()
            .layerEffect(
                ShaderLibrary.foldGlass(
                    .float(max(k, 0.01)), .float(duo.hinge.x),
                    .float4(duo.hinge.x + screen.minX * k, duo.hinge.y + screen.minY * k,
                            duo.hinge.x + screen.maxX * k, duo.hinge.y + screen.maxY * k),
                    .float2(duo.cosine, duo.sine),
                    .float4(LayoutFold.half, LayoutFold.depth(face) - LayoutFold.axis, LayoutFold.axis, LayoutFold.eye),
                    .float3(Self.blur, edgeLoss, light)),
                maxSampleOffset: CGSize(width: reach, height: reach),
                isEnabled: duo.sine > 0.001)
    }
}

/// The open screen lying flat across both halves, whatever the hinge is doing.
private struct FlatOpenScreen: View {
    let layout: BrowsingLayout
    let showsClock: Bool
    let dock: Double
    let duo: LayoutFold

    var body: some View {
        ZStack {
            Color.black
            OpenScreen(layout: layout, showsClock: showsClock, dock: dock, k: duo.k)
                .frame(width: OpenScreen.size.width * duo.k, height: OpenScreen.size.height * duo.k)
                .clipped()
                .position(duo.hinge)
        }
    }
}

/// The cover screen, lying where it will be when the Duo is shut.
private struct FlatClosedScreen: View {
    /// The shut cover is nearer to you than the open screen, so it's a touch bigger.
    static let nearer = LayoutFold.eye / (LayoutFold.eye - LayoutFold.thickness - LayoutFold.axis * 2)
    static let place = CGRect(x: 13.7 * nearer, y: -339 * nearer, width: 466 * nearer, height: 678 * nearer)

    let layout: BrowsingLayout
    let showsClock: Bool
    let duo: LayoutFold

    var body: some View {
        let k = duo.k * Self.nearer
        ZStack {
            Color.black
            ClosedScreen(layout: layout, showsClock: showsClock, k: k)
                .frame(width: ClosedScreen.size.width * k, height: ClosedScreen.size.height * k)
                .clipped()
                .position(x: duo.hinge.x + Self.place.midX * duo.k, y: duo.hinge.y)
        }
    }
}

// MARK: - Screens

private struct OpenScreen: View {
    static let size = CGSize(width: 951, height: 669)
    static let sidebar: CGFloat = 288
    static let gutter: CGFloat = 84

    let layout: BrowsingLayout
    let showsClock: Bool
    let dock: Double
    let k: CGFloat

    private var full: Bool { layout == .fullWidth }

    var body: some View {
        ZStack(alignment: .topLeading) {
            PictureSidebar(showsAddress: !full, k: k)
                .frame(width: Self.sidebar * k, height: Self.size.height * k)
                .offset(x: mix(-304, 0, dock) * k)
            PicturePage(edge: full ? 1440 : mix(930, 660, dock), titleSize: 84, titleTop: 366, margin: 40, k: k)
                .frame(width: Self.size.width * k, height: Self.size.height * k, alignment: .topLeading)
                .background(PictureColors.page)
                .offset(x: Self.sidebar * dock * k)
                .clipShape(PageCardShape(near: Self.sidebar * dock, ring: dock, k: k))
                .shadow(color: .black.opacity(0.18 * dock), radius: 12 * k, y: 3 * k)
            OpenControls(layout: layout, showsClock: showsClock, dock: dock, k: k)
        }
        .background { PictureSidebarBackground() }
    }
}

private struct ClosedScreen: View {
    static let size = CGSize(width: 466, height: 678)

    let layout: BrowsingLayout
    let showsClock: Bool
    let k: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            PicturePage(edge: layout == .fullWidth ? 1100 : 450, titleSize: 64, titleTop: 408, margin: 32, k: k)
                .frame(width: Self.size.width * k, height: Self.size.height * k, alignment: .topLeading)
            ClosedControls(layout: layout, showsClock: showsClock, k: k)
        }
        .background(PictureColors.page)
    }
}

/// The page: filling the screen, or a card with a thin ring round it whose outer corners follow the
/// screen's, as `SidebarContainer` draws it.
private struct PageCardShape: Shape {
    let near: CGFloat
    let ring: Double
    let k: CGFloat

    func path(in rect: CGRect) -> Path {
        let ring = max(0, ring), gap = 6 * ring * k
        let card = CGRect(x: near * k, y: gap, width: rect.width - near * k - gap, height: rect.height - gap * 2)
        let inner = 14 * ring * k, outer = mix(0, 49, ring) * k
        return UnevenRoundedRectangle(topLeadingRadius: inner, bottomLeadingRadius: inner,
                                      bottomTrailingRadius: outer, topTrailingRadius: outer, style: .continuous).path(in: card)
    }
}

// MARK: - Page

/// A made-up studio's website. Its art melts into the page's colour before the gutter, which takes that
/// colour too, so the page seems to carry on behind the buttons. At full width the art runs to the edge.
private struct PicturePage: View {
    let edge: CGFloat
    let titleSize: CGFloat
    let titleTop: CGFloat
    let margin: CGFloat
    let k: CGFloat

    var body: some View {
        PictureArt(edge: edge, k: k)
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    HStack(spacing: 10 * k) {
                        PictureSiteIcon(size: 28, k: k)
                        Text(verbatim: "Studio").font(.system(size: 21 * k, weight: .semibold))
                    }
                    .padding(.top, 33 * k)
                    VStack(alignment: .leading, spacing: -0.17 * titleSize * k) {
                        Text(verbatim: "Room")
                        Text(verbatim: "to think.")
                    }
                    .font(.system(size: titleSize * k, weight: .semibold))
                    .tracking(-0.035 * titleSize * k)
                    .padding(.top, titleTop * k)
                }
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.leading, margin * k)
            }
    }
}

/// The page's art (`PageArt.metal`), drifting slowly.
@Animatable
private struct PictureArt: View {
    /// Where the art has melted into the page, in the page's points.
    var edge: CGFloat
    @AnimatableIgnored let k: CGFloat
    @AnimatableIgnored @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AnimatableIgnored @Environment(\.isPictureArtStill) private var isStill

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || isStill)) { timeline in
            let time = reduceMotion ? 0 : 0.16 * sin(timeline.date.timeIntervalSinceReferenceDate * 0.11)
            GeometryReader { proxy in
                Rectangle().fill(.white).colorEffect(ShaderLibrary.pageArt(
                    .float2(proxy.size), .float(max(k, 0.01)), .float(edge), .float(time), .float2(4.3, 0.9),
                    .float3(PictureColors.pageRGB.red, PictureColors.pageRGB.green, PictureColors.pageRGB.blue)))
            }
        }
    }
}

/// The studio's icon: a small glowing ember.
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

// MARK: - Sidebar

private struct PictureSidebarBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        colorScheme == .dark ? Color(red: 0.15, green: 0.115, blue: 0.105) : Color(red: 0.985, green: 0.95, blue: 0.93)
    }
}

/// The sidebar of a work Space. The address is in it only beside the gutter, as in the app.
private struct PictureSidebar: View {
    let showsAddress: Bool
    let k: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 9 * k) {
                PictureSiteIcon(size: 20, k: k)
                Text(verbatim: "browsa.app")
                Spacer(minLength: 0)
                Image(systemName: "arrow.clockwise").opacity(0.5)
            }
            .padding(.horizontal, 14 * k)
            .frame(width: 264 * k, height: 44 * k)
            .background(.primary.opacity(0.055), in: Capsule(style: .circular))
            .offset(x: 14 * k, y: 16 * k)
            .opacity(showsAddress ? 1 : 0)

            VStack(alignment: .leading, spacing: 3 * k) {
                row("Release Notes", "doc.text.fill", .green)
                Rectangle().fill(.primary.opacity(0.1)).frame(height: max(0.5, k)).padding(.vertical, 7 * k)
                HStack(spacing: 11 * k) {
                    Image(systemName: "plus").frame(width: 22 * k)
                    Text(verbatim: "New Tab")
                }
                .opacity(0.5)
                .padding(.horizontal, 12 * k)
                .frame(height: 42 * k)
                HStack(spacing: 11 * k) {
                    PictureSiteIcon(size: 22, k: k)
                    Text(verbatim: "Studio")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12 * k)
                .frame(height: 42 * k)
                .background { PictureSelectedRow(k: k) }
                row("Project Board", "square.grid.2x2.fill", .indigo)
                row("Roadmap", "point.topleft.down.to.point.bottomright.curvepath.fill", .blue)
                row("Brand Kit", "swatchpalette.fill", .orange)
                row("Field Radio", "waveform", .teal)
            }
            .frame(width: 264 * k)
            .offset(x: 14 * k, y: (showsAddress ? 80 : 26) * k)

            HStack(spacing: 6 * k) {
                space("house.fill", false)
                space("briefcase.fill", true)
                space("airplane", false)
                Spacer(minLength: 0)
                Image(systemName: "ellipsis").opacity(0.5).padding(.trailing, 10 * k)
            }
            .frame(width: 264 * k)
            .offset(x: 14 * k, y: 611 * k)
        }
        .font(.system(size: 18 * k, weight: .regular))
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(_ title: String, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing: 11 * k) {
            RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
                .fill(color.gradient)
                .frame(width: 22 * k, height: 22 * k)
                .overlay { Image(systemName: symbol).font(.system(size: 11 * k, weight: .bold)).foregroundStyle(.white) }
            Text(verbatim: title).opacity(0.8)
        }
        .padding(.horizontal, 12 * k)
        .frame(height: 42 * k)
    }

    private func space(_ symbol: String, _ isCurrent: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17 * k, weight: .medium))
            .opacity(isCurrent ? 1 : 0.45)
            .frame(width: 42 * k, height: 42 * k)
            .background { if isCurrent { PictureSelectedRow(k: k).clipShape(.circle) } }
    }
}

private struct PictureSelectedRow: View {
    let k: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 12 * k, style: .continuous)
            .fill(.white.opacity(colorScheme == .dark ? 0.12 : 0.95))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.07), radius: 4 * k, y: 1 * k)
    }
}

// MARK: - Controls

/// The open Duo's buttons, each one the same view in both layouts so it travels between its two places.
private struct OpenControls: View {
    let layout: BrowsingLayout
    let showsClock: Bool
    let dock: Double
    let k: CGFloat

    private var full: Bool { layout == .fullWidth }
    private let gutterX: CGFloat = 909, barY: CGFloat = 611

    var body: some View {
        ZStack {
            PictureClock(k: k)
                .position(at(full ? 884 : gutterX, full ? 52 : 58))
                .opacity(showsClock ? 1 : 0)
            // Back, forward and more. More has no place on the floating bar, which starts beside the sidebar.
            PictureHistory(isBar: full, k: k)
                .position(at(full ? mix(249, 412, dock) : gutterX, full ? barY : 200))
            PictureButton(symbol: "plus", k: k)
                .position(at(full ? 911 : gutterX, full ? barY : 555))
            PictureButton(symbol: "sidebar.left", k: k)
                .position(at(full ? mix(40, 328, dock) : gutterX, barY))
            // Beside the gutter, the docked sidebar has the address instead.
            PictureAddress(width: full ? mix(440, 407, dock) : 440, k: k)
                .position(at(full ? mix(521, 667.5, dock) : mix(433.5, 577, dock), barY))
                .opacity(full ? 1 : 1 - min(1, max(0, dock * 1.6)))
        }
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
}

private struct ClosedControls: View {
    let layout: BrowsingLayout
    let showsClock: Bool
    let k: CGFloat

    private var full: Bool { layout == .fullWidth }
    private let gutterX: CGFloat = 418, barY: CGFloat = 622

    var body: some View {
        ZStack {
            PictureClock(k: k)
                .position(at(full ? 362 : gutterX, full ? 47 : 108))
                .opacity(showsClock ? 1 : 0)
            // The closed Duo's floating bar has only back.
            PictureHistory(isBar: full, hasForward: false, k: k)
                .position(at(full ? 40 : gutterX, full ? barY : 238))
            PictureButton(symbol: "plus", k: k)
                .position(at(full ? 426 : gutterX, full ? barY : 566))
            PictureButton(symbol: "square.on.square", k: k)
                .position(at(full ? 370 : gutterX, barY))
            PictureAddress(width: full ? 266 : 330, k: k)
                .position(at(full ? 205 : 189, barY))
        }
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
}

/// Back, forward and more in the gutter, lying down as back and forward on the bar.
private struct PictureHistory: View {
    let isBar: Bool
    var hasForward = true
    let k: CGFloat

    var body: some View {
        let half: CGFloat = isBar && !hasForward ? 0 : 20
        ZStack {
            PictureGlass(k: k)
                .frame(width: (isBar ? 48 + half * 2 : 48) * k, height: (isBar ? 48 : 152) * k)
            PictureSymbol(name: "chevron.backward", k: k)
                .offset(x: isBar ? -half * k : 0, y: isBar ? 0 : -50 * k)
            PictureSymbol(name: "chevron.forward", k: k)
                .opacity(isBar && !hasForward ? 0 : 0.4)
                .offset(x: isBar ? half * k : 0)
            PictureSymbol(name: "ellipsis", k: k)
                .opacity(isBar ? 0 : 1)
                .offset(y: isBar ? 0 : 50 * k)
        }
    }
}

private struct PictureButton: View {
    let symbol: String
    let k: CGFloat

    var body: some View {
        PictureGlass(k: k).frame(width: 48 * k, height: 48 * k).overlay { PictureSymbol(name: symbol, k: k) }
    }
}

private struct PictureSymbol: View {
    let name: String
    let k: CGFloat

    var body: some View {
        Image(systemName: name).font(.system(size: 20 * k, weight: .semibold)).foregroundStyle(.white)
    }
}

private struct PictureAddress: View {
    let width: CGFloat
    let k: CGFloat

    var body: some View {
        PictureGlass(k: k)
            .overlay {
                HStack(spacing: 10 * k) {
                    PictureSiteIcon(size: 21, k: k)
                    Text(verbatim: "browsa.app").font(.system(size: 18 * k, weight: .medium)).fixedSize()
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.clockwise").font(.system(size: 16 * k, weight: .semibold)).opacity(0.6)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16 * k)
            }
            .frame(width: width * k, height: 48 * k)
    }
}

private struct PictureClock: View {
    let k: CGFloat

    var body: some View {
        VStack(spacing: 7 * k) {
            Text(verbatim: "9:41").font(.system(size: 17 * k, weight: .semibold))
            Image(systemName: "wifi").font(.system(size: 16 * k, weight: .semibold))
        }
        .foregroundStyle(.white)
    }
}

/// Glass, near enough at this size. Drawn, because the real one doesn't scale down with the picture.
private struct PictureGlass: View {
    let k: CGFloat

    var body: some View {
        Capsule(style: .circular)
            .fill(Color(red: 0.24, green: 0.17, blue: 0.15).opacity(0.72))
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.12)],
                                         startPoint: .top, endPoint: .bottom),
                          lineWidth: max(0.5, 1.4 * k))
            .shadow(color: .black.opacity(0.25), radius: 9 * k, y: 3 * k)
    }
}
