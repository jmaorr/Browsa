import SwiftUI
import BrowserCore

/// Arc-style sidebar, written from scratch rather than NavigationSplitView so every frame of the
/// motion is ours:
///
/// - **Docked**: the sidebar pushes the page aside, and the page becomes a card with a thin ring of the
///   space's colour round it, as on the Mac. Its corners follow the device's own (`ConcentricRectangle`:
///   an iPhone's or the Duo's display corners, an iPad window's), and on the Duo it runs on under the
///   system's vertical bar, whose buttons float over the page's colour.
/// - **Hidden**: the page is full-bleed. On the way there the ring closes up and the corners grow into the
///   screen's own, so the card widens into the page instead of snapping to it.
///
/// Laying out a web view is slow, so the page never resizes during the animation. It changes size once,
/// while it's off to the side of its final position, and the motion only slides it. The ring is drawn by
/// a mask that stays put on the screen, so it opens and closes smoothly whatever the page is doing.
///
/// Dragging the sidebar wider or narrower works the same way: the page slides with the sidebar's edge, and is
/// laid out again when your finger rests or lifts.
struct SidebarContainer<Sidebar: View, Content: View>: View {
    var isDocked: Bool
    /// Which screen edge the sidebar lives on.
    var edge: HorizontalEdge
    /// The sidebar's width now, which changes throughout a drag of its edge.
    var width: CGFloat
    var tint: Color
    /// The page's own background. It fills the card where the page's content stops short of the card's
    /// edge: under the system's vertical bar.
    var pageFill: Color
    @ViewBuilder var sidebar: () -> Sidebar
    @ViewBuilder var content: () -> Content

    /// The page's actual size follows this, not `isDocked`, so it changes only between animations.
    @State private var laidOutDocked: Bool
    /// The sidebar width the page was last laid out beside.
    @State private var laidOutWidth: CGFloat
    @State private var slide: CGFloat = 0
    /// How open the ring round the page is: 1 docked, 0 full-bleed.
    @State private var ring: CGFloat
    /// Bumped by every move, so a move that was overtaken can't finish on top of the newer one.
    @State private var moveID = 0
    /// The system's bar on the far side (the Duo's vertical bar), which the card runs on under.
    @State private var farBar: CGFloat = 0

    /// The ring's width: the Mac's page card inset.
    static var gap: CGFloat { 6 }
    /// How much tighter than the system's the card's corners are. The Duo's screen isn't cut to the standard smooth
    /// corner the system describes it with, which left the ring half a point too wide round the bend. An iPad's
    /// window is, so it's left alone.
    private static var cornerTrim: CGFloat { UIDevice.current.userInterfaceIdiom == .phone ? 1 : 0 }
    /// The corners next to the sidebar, which aren't near a corner of the screen.
    private let innerRadius: CGFloat = 12
    private var sign: CGFloat { edge == .leading ? 1 : -1 }
    private var nearEdge: Edge.Set { edge == .leading ? .leading : .trailing }
    private var farEdge: Edge.Set { edge == .leading ? .trailing : .leading }

    init(isDocked: Bool, edge: HorizontalEdge, width: CGFloat, tint: Color,
         pageFill: Color = Color(.systemBackground),
         @ViewBuilder sidebar: @escaping () -> Sidebar, @ViewBuilder content: @escaping () -> Content) {
        self.isDocked = isDocked
        self.edge = edge
        self.width = width
        self.tint = tint
        self.pageFill = pageFill
        self.sidebar = sidebar
        self.content = content
        _laidOutDocked = State(initialValue: isDocked)
        _laidOutWidth = State(initialValue: width)
        _ring = State(initialValue: isDocked ? 1 : 0)
    }

    var body: some View {
        ZStack(alignment: edge == .leading ? .leading : .trailing) {
            // The space's colour, behind the sidebar and in the ring round the page, on the app's own
            // background so the page's colour (which fills in behind everything) stays inside the card.
            ZStack {
                Color(.systemBackground)
                tint.opacity(SpacePalette.surfaceOpacity)
            }
            .opacity(isDocked ? 1 : 0)
            .ignoresSafeArea()

            pageCard

            sidebar()
                .padding(.vertical, Self.gap)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .ignoresSafeArea(.all, edges: .vertical)
                .offset(x: isDocked ? 0 : -(width + 16) * sign)
                .allowsHitTesting(isDocked)
        }
        .onGeometryChange(for: CGFloat.self) { edge == .leading ? $0.safeAreaInsets.trailing : $0.safeAreaInsets.leading } action: {
            farBar = $0
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isDocked)
        .onChange(of: isDocked) { _, docked in docked ? dock() : undock() }
        // A drag of the sidebar's edge resting for a moment. While the sidebar is still opening, the end of
        // that does it.
        .task(id: width) {
            guard laidOutDocked, laidOutWidth != width else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, laidOutDocked else { return }
            settle()
        }
        // Coming back from the other posture: any move in progress never got to finish.
        .onAppear { settle() }
    }

    private var pageCard: some View {
        // Where the page's near edge is on screen right now, sliding or not.
        let near = laidOutDocked ? width : slide
        // How far the page is from where it was laid out.
        let shift = laidOutDocked ? width - laidOutWidth : slide
        // One card, whose page changes inside it. Without the stack, a page swapped for another (a tab or
        // space change) would take its card with it, and the sidebar's colour would show between the two.
        return ZStack { content() }
            // Inside the ring, so it doesn't cover the page's edges.
            .padding(.vertical, laidOutDocked ? Self.gap : 0)
            // The page's content stays clear of the system's bar; the card runs on under it in the page's colour.
            .padding(farEdge, laidOutDocked ? max(farBar, Self.gap) : farBar)
            .background(pageFill)
            .padding(nearEdge, laidOutDocked ? laidOutWidth : 0)
            // Down as the ring opens, to where the resized page will start.
            .offset(x: shift * sign, y: laidOutDocked ? 0 : Self.gap * ring)
            // Where the page falls short of the far edge, while the sidebar is being made narrower.
            .background { if shift < 0 { pageFill } }
            .mask {
                // Laid out a little small, which tightens its corners, then grown back to size.
                let trim = Self.cornerTrim * ring
                GeometryReader { proxy in
                    // The outline is grown, not the view: the system allows for a scaled view, and undoes the trim.
                    ConcentricRectangle(corners: .concentric(minimum: .fixed(innerRadius * ring)))
                        .scale(x: 1 + 2 * trim / max(proxy.size.width, 1), y: 1 + 2 * trim / max(proxy.size.height, 1))
                }
                .padding(.vertical, Self.gap * ring + trim)
                .padding(farEdge, Self.gap * ring + trim)
                .padding(nearEdge, near + trim)
            }
            .shadow(color: .black.opacity(0.08 * ring), radius: 10, y: 2)
            // The card measures its ring from the screen, not from the safe area or the keyboard.
            .ignoresSafeArea(.all, edges: Edge.Set.vertical.union(farEdge))
    }

    /// Slide the full-size page aside, then resize it to fit beside the sidebar.
    private func dock() {
        moveID += 1
        let move = moveID
        withAnimation(Motion.spring) {
            slide = width
            ring = 1
        } completion: {
            guard move == moveID else { return }
            settle()
        }
    }

    /// Resize the page to full size while it's still beside the sidebar, then slide it into place.
    private func undock() {
        moveID += 1
        let move = moveID
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if laidOutDocked {
                laidOutDocked = false
                slide = width
            }
        }
        Task { @MainActor in
            await Task.yield()
            guard move == moveID else { return }
            withAnimation(Motion.spring) {
                slide = 0
                ring = 0
            }
        }
    }

    /// Puts everything exactly where `isDocked` says, with no animation.
    private func settle() {
        moveID += 1
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            laidOutDocked = isDocked
            laidOutWidth = width
            slide = 0
            ring = isDocked ? 1 : 0
        }
    }
}
