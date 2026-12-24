import SwiftUI
import BrowserCore

/// Where each card's picture is, in window coordinates (the flying picture's). A plain reference,
/// because it changes on every frame of a scroll and only a take-off reads it.
@MainActor final class CardFrames {
    private(set) var byTab: [UUID: CGRect] = [:]
    /// The cards in the grid now. One scrolled well away is taken out, and keeps the last frame it had: good
    /// enough to grow a page out of, but not a place to scroll by.
    private var inGrid: Set<UUID> = []
    private var space: UUID?

    /// Favourites' tiles, by favourite. Every Space shows the same ones.
    var tiles: [UUID: CGRect] = [:]

    func current(_ tab: UUID) -> CGRect? { inGrid.contains(tab) ? byTab[tab] : nil }

    func set(_ tab: UUID, inGrid isIn: Bool, of space: UUID) {
        guard self.space == space else { return }
        if isIn { inGrid.insert(tab) } else { inGrid.remove(tab) }
    }

    /// The Space whose cards are showing. Another one starts with none, so a card is never looked for where
    /// it was the last time its Space was up.
    func show(_ space: UUID) {
        guard self.space != space else { return }
        self.space = space
        byTab = [:]
        inGrid = []
    }

    /// A card, or a pinned tab's row (nil: the row has gone, into a folder that was closed). Those still
    /// sliding away with the last Space aren't counted.
    func report(_ frame: CGRect?, of tab: UUID, in space: UUID) {
        if self.space == space { byTab[tab] = frame }
    }

    func forget() {
        space = nil
        byTab = [:]
        inGrid = []
        tiles = [:]
        scrollNumbers = nil
        scrollFrame = .zero
    }

    /// The grid's scroll view, in the same coordinates, for deciding when a zoom may land.
    var scrollFrame: CGRect = .zero
    var scrollNumbers: ScrollNumbers?

    /// What a scroll view's geometry says about its offset and insets.
    ///
    /// The gallery's scroll view runs under the status bar and the home indicator, and insets its
    /// content by them. SwiftUI reports its `containerSize`, and the frame measured into
    /// `scrollFrame`, without those areas, and only `visibleRect` has the scroll view's real height.
    /// Taking the limits from `containerSize` put the furthest offset the height of both insets too
    /// far, which is an offset the scroll view never reaches.
    struct ScrollNumbers: Equatable {
        var offset: CGFloat
        var minOffset: CGFloat
        var maxOffset: CGFloat
        /// Sideways, where the grid should never be scrolled.
        var sideways: CGFloat
        var insetTop: CGFloat
        var insetBottom: CGFloat
        /// The measured frame is already the area inside the insets.
        var frameLeavesOutInsets: Bool

        init(_ g: ScrollGeometry) {
            offset = g.contentOffset.y
            sideways = g.contentOffset.x + g.contentInsets.leading
            minOffset = -g.contentInsets.top
            maxOffset = g.contentSize.height + g.contentInsets.bottom - g.visibleRect.height
            insetTop = g.contentInsets.top
            insetBottom = g.contentInsets.bottom
            frameLeavesOutInsets = g.visibleRect.height > g.containerSize.height + 0.5
        }
    }

    /// The scroll view as `GalleryLanding` takes it, once both have been measured.
    var scroll: GalleryLanding.Scroll? {
        guard let n = scrollNumbers, scrollFrame != .zero else { return nil }
        var viewport = scrollFrame
        if !n.frameLeavesOutInsets {
            viewport.origin.y += n.insetTop
            viewport.size.height = max(0, viewport.height - n.insetTop - n.insetBottom)
        }
        return GalleryLanding.Scroll(viewport: viewport, offset: n.offset, minOffset: n.minOffset, maxOffset: n.maxOffset,
                                     sideways: n.sideways)
    }
}

/// One card: the page picture with a close button, and the title underneath.
struct TabGridCard: View {
    @Environment(BrowserState.self) private var browser
    let tab: BrowserTab
    let space: UUID
    let selected: Bool
    let aspect: CGFloat
    /// The hero is standing in for this card's picture.
    let hidden: Bool
    let frames: CardFrames
    var onOpen: () -> Void
    var onCloseTapped: () -> Void
    var onSwipedAway: () -> Void
    @State private var dragX: CGFloat = 0
    @State private var isPastCloseLine = false
    @State private var renaming: BrowserTab?

    static let cornerRadius: CGFloat = 14

    /// How far left a slow swipe has to go before letting go closes the tab.
    private let closeLine: CGFloat = 90

    var body: some View {
        VStack(spacing: 6) {
            Button(action: onOpen) {
                // The clear shape alone sets the card's size, so the picture can't push it wider.
                Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                    frames.report($0, of: tab.id, in: space)
                }
                .overlay {
                    // There at once, under the flying picture, while the outline and the close button fade in.
                    if !hidden {
                        TabThumbnail(tab: tab, image: browser.thumbnails[tab.id], cornerRadius: Self.cornerRadius)
                            .transition(.identity)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                      lineWidth: selected ? 2.5 : 0.5)
                        .opacity(hidden ? 0 : 1)
                }
                .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
            }
            .buttonStyle(CardPressStyle())
            .overlay(alignment: .topTrailing) {
                Button("Close", systemImage: "xmark", action: onCloseTapped)
                    .labelStyle(.iconOnly)
                    .font(.caption.weight(.bold))
                    .frame(width: 26, height: 26)
                    .background(.ultraThinMaterial, in: .circle)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
                    .buttonStyle(.plain)
                    .opacity(hidden ? 0 : 1)
            }
            HStack(spacing: 6) {
                if let url = tab.url { FaviconView(url: url, size: 14) }
                Text(tab.displayTitle).font(.caption).lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .onAppear { frames.set(tab.id, inGrid: true, of: space) }
        .onDisappear { frames.set(tab.id, inGrid: false, of: space) }
        .offset(x: dragX)
        .opacity(1 - min(0.6, abs(dragX) / 300))
        .gesture(HorizontalSwipeGesture(onChanged: dragged, onEnded: released))
        .sensoryFeedback(.selection, trigger: isPastCloseLine)
        .contextMenu { TabMenu(tab: tab) { renaming = tab } }
        .renameTabAlert($renaming)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityIdentifier("tabCard")
        .accessibilityValue(selected ? "Current tab" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpen() }
        .accessibilityAction(named: "Close Tab") { onSwipedAway() }
    }

    /// Follows the finger to the left, and resists to the right, where nothing happens.
    private func dragged(_ dx: CGFloat) {
        dragX = dx < 0 ? dx : dx * 0.15
        isPastCloseLine = dx < -closeLine
    }

    /// A slow swipe closes past the line. A flick closes sooner, but only if it travelled.
    private func released(dx: CGFloat, velocity: CGFloat) {
        isPastCloseLine = false
        if dx < -closeLine || (dx < -36 && velocity < -700) {
            withAnimation(Motion.snappy) { dragX = -600 } completion: { onSwipedAway() }
        } else {
            withAnimation(Motion.bouncy) { dragX = 0 }
        }
    }
}

private struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

/// A pan that only starts when the finger is moving clearly sideways. It's a UIKit recogniser so it
/// competes properly with the scroll view: whichever starts first wins and the other stands down,
/// which a SwiftUI simultaneous drag can't do.
private struct HorizontalSwipeGesture: UIGestureRecognizerRepresentable {
    var onChanged: (CGFloat) -> Void
    var onEnded: (_ dx: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let dx = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: onChanged(dx)
        case .ended: onEnded(dx, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: onEnded(0, 0)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 2
        }
    }
}

/// A tab's page picture, or its icon on a plain card when there isn't one yet.
struct TabThumbnail: View {
    let tab: BrowserTab
    let image: UIImage?
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let image {
                // In an overlay, because a scaled-to-fill image reports its overflowing size.
                Color.clear.overlay(alignment: .top) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // The picture is of the whole page, status bar area included. Full size
                        // (the gallery's flying picture at either end), the thumbnail touches the
                        // top of the screen and SwiftUI would push the image below the status
                        // bar, so it landed lower than the live page and snapped up.
                        .ignoresSafeArea(.container, edges: .vertical)
                }
            } else {
                ZStack {
                    Color(.secondarySystemGroupedBackground)
                    if let url = tab.url { FaviconView(url: url, size: 40) }
                    else { Image(systemName: "plus.square.on.square").font(.largeTitle).foregroundStyle(.tertiary) }
                }
            }
        }
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }
}
