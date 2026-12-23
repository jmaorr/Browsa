import SwiftUI

/// How wide the sidebar can be, and where the chosen width is kept. One width for every layout.
enum SidebarWidth {
    static let key = "sidebarWidth"
    static let standard: CGFloat = 288
    /// Narrow enough to give the page room, wide enough for the Space icons and four favourites across.
    static let minimum: CGFloat = 240
    /// The Mac sidebar's own limit.
    static let maximum: CGFloat = 420

    /// The nearest width that fits, leaving the page at least the rest of `available`.
    static func fitted(_ width: CGFloat, in available: CGFloat, share: CGFloat) -> CGFloat {
        let most = available > 0 ? max(minimum, min(maximum, available * share)) : maximum
        return min(max(width, minimum), most)
    }
}

/// The strip along the sidebar's inner edge that you drag to change its width. Double-tap it to go back to
/// the standard width.
///
/// A faint grabber marks it for a few seconds when the sidebar opens, then fades out of the way. It's back
/// while you drag the edge or point at it, and the strip works the same whether it shows or not.
struct SidebarResizeHandle: View {
    var isSidebarOpen: Bool
    /// The sidebar's width as shown now.
    var width: CGFloat
    /// The side of the screen the sidebar is on.
    var edge: HorizontalEdge = .leading
    /// Keeps a width within what fits.
    var fit: (CGFloat) -> CGFloat
    /// Called throughout a drag.
    var onDrag: (CGFloat) -> Void
    /// Called once the drag is over, or the width was changed in one go.
    var onEnd: (CGFloat) -> Void

    /// Wide enough for a finger, and mostly over the sidebar's own margin, so it takes little of the page.
    static let thickness: CGFloat = 24

    @State private var startWidth: CGFloat?
    /// Unlike the gesture's own end, this also resets when the system takes the touch away.
    @GestureState private var isDragging = false
    @State private var isHovered = false
    @State private var isGrabberShown = true

    /// What brings the grabber back, and starts its wait again.
    private struct Attention: Equatable { let isOpen: Bool, isInUse: Bool }

    var body: some View {
        Capsule()
            .fill(.primary.opacity(isDragging || isHovered ? 0.45 : 0.16))
            .frame(width: isDragging ? 5 : 4, height: isDragging ? 48 : 36)
            .opacity(isGrabberShown ? 1 : 0)
            .frame(width: Self.thickness)
            // The whole height of the screen, as the sidebar is, so the grabber is halfway down it.
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(.all, edges: .vertical)
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .animation(Motion.snappy, value: isDragging)
            .animation(Motion.snappy, value: isHovered)
            .task(id: Attention(isOpen: isSidebarOpen, isInUse: isDragging || isHovered)) {
                guard isSidebarOpen else { return }
                withAnimation(Motion.snappy) { isGrabberShown = true }
                guard !isDragging, !isHovered else { return }
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.6)) { isGrabberShown = false }
            }
            .onTapGesture(count: 2) { onEnd(fit(SidebarWidth.standard)) }
            // Measured on the screen, because the strip itself moves with the drag.
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { drag in
                        let start = startWidth ?? width
                        startWidth = start
                        onDrag(fit(start + drag.translation.width * (edge == .leading ? 1 : -1)))
                    }
            )
            .onChange(of: isDragging) { _, dragging in
                guard !dragging else { return }
                startWidth = nil
                onEnd(width)
            }
            .accessibilityElement()
            .accessibilityLabel("Sidebar Width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: onEnd(fit(width + 24))
                case .decrement: onEnd(fit(width - 24))
                @unknown default: break
                }
            }
    }
}

extension View {
    /// Fades a scrolling list out at its top and bottom while there's more of it that way, instead of
    /// cutting rows off in a hard line.
    func softScrollEdges(_ length: CGFloat = 28) -> some View { modifier(SoftScrollEdges(length: length)) }
}

private struct SoftScrollEdges: ViewModifier {
    let length: CGFloat

    /// How far each edge has faded, 0 to 1, so it comes in as you scroll. Both stop changing a short way
    /// from the ends, so scrolling the middle of a long list redraws nothing here.
    private struct Fade: Equatable { var top: CGFloat = 0, bottom: CGFloat = 0 }
    @State private var fade = Fade()

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Fade.self) { scroll in
                let above = scroll.contentOffset.y + scroll.contentInsets.top
                let below = scroll.contentSize.height + scroll.contentInsets.bottom
                    - scroll.contentOffset.y - scroll.containerSize.height
                return Fade(top: min(max(above / length, 0), 1), bottom: min(max(below / length, 0), 1))
            } action: { _, new in fade = new }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(1 - fade.top), .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: length)
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(1 - fade.bottom)], startPoint: .top, endPoint: .bottom)
                        .frame(height: length)
                }
            }
    }
}
