import AppKit
import SwiftUI

/// Independent corner radii for one page card. Only the bottom pair changes on PROLED hardware.
struct PageCardRadii: Equatable, Sendable {
    var topLeft: CGFloat
    var topRight: CGFloat
    var bottomLeft: CGFloat
    var bottomRight: CGFloat

    init(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomLeft = bottomLeft
        self.bottomRight = bottomRight
    }

    static func flat(_ radius: CGFloat) -> PageCardRadii {
        PageCardRadii(topLeft: radius, topRight: radius, bottomLeft: radius, bottomRight: radius)
    }

    /// macOS 27's PROLED behavior: each outer bottom corner eases from 16pt toward 30pt as that
    /// corner approaches the corresponding physical display corner. The card is inset by 6pt, so
    /// its inner radius eases from 10pt toward 24pt; inner = outer - inset keeps the curves
    /// concentric instead of giving both curves the same radius. The normal inset counts as flush.
    static func proLED(frame: CGRect, screenFrame: CGRect, baseRadius: CGFloat, enabled: Bool,
                       maximumRadius: CGFloat = 30, transitionDistance: CGFloat = 120,
                       inset: CGFloat = PageCard.inset) -> PageCardRadii {
        guard enabled else { return .flat(baseRadius) }
        let bottom = max(0, frame.minY - screenFrame.minY - inset)
        let left = max(0, frame.minX - screenFrame.minX - inset)
        let right = max(0, screenFrame.maxX - frame.maxX - inset)
        // maximumRadius describes the outer window/display curve, not the inset card's curve.
        let innerMaximum = max(baseRadius, maximumRadius - inset)
        func radius(_ horizontal: CGFloat) -> CGFloat {
            let distance = hypot(horizontal, bottom)
            let t = min(1, max(0, 1 - distance / transitionDistance))
            let eased = t * t * (3 - 2 * t)
            return baseRadius + (innerMaximum - baseRadius) * eased
        }
        return PageCardRadii(topLeft: baseRadius, topRight: baseRadius,
                             bottomLeft: radius(left), bottomRight: radius(right))
    }
}

private enum PageCardCorner: Sendable {
    case topLeft, topRight, bottomRight, bottomLeft
}

private struct PageCardCubic: Sendable {
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint
}

private struct PageCardContinuousCorner: Sendable {
    let start: CGPoint
    let segments: [PageCardCubic]
    let reachX: CGFloat
    let reachY: CGFloat
    var end: CGPoint { segments.last?.end ?? start }
}

/// SwiftUI does not expose a continuous rounded rectangle with independent radii. Reuse its own
/// exported corner segments rather than approximating them with circular arcs, which would not be
/// concentric with the window. The normalized geometry is cached and scaled for each card radius.
private enum PageCardContinuousGeometry {
    static let referenceRadius: CGFloat = 100
    static let corners: [PageCardCorner: PageCardContinuousCorner]? = makeCorners()

    private static func normalize(_ point: CGPoint, origin: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / referenceRadius,
                y: (point.y - origin.y) / referenceRadius)
    }

    private static func makeCorners() -> [PageCardCorner: PageCardContinuousCorner]? {
        let side: CGFloat = 1000
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        var elements: [Path.Element] = []
        RoundedRectangle(cornerRadius: referenceRadius, style: .continuous).path(in: rect).forEach {
            elements.append($0)
        }
        // The continuous path exports a move, then a line and three curves for each corner in
        // bottom-right, bottom-left, top-left, top-right order, then closeSubpath. If a future OS
        // changes that topology, PageCardShape keeps its previous circular fallback.
        guard elements.count == 18 else { return nil }

        func extract(lineIndex: Int, curveIndex: Int, origin: CGPoint) -> PageCardContinuousCorner? {
            guard case .line(to: let start) = elements[lineIndex] else { return nil }
            var segments: [PageCardCubic] = []
            for index in curveIndex..<(curveIndex + 3) {
                guard case .curve(to: let end, control1: let control1, control2: let control2) = elements[index] else {
                    return nil
                }
                segments.append(PageCardCubic(control1: normalize(control1, origin: origin),
                                              control2: normalize(control2, origin: origin),
                                              end: normalize(end, origin: origin)))
            }
            let normalizedStart = normalize(start, origin: origin)
            let points = [normalizedStart] + segments.flatMap { [$0.control1, $0.control2, $0.end] }
            return PageCardContinuousCorner(start: normalizedStart, segments: segments,
                                            reachX: points.map { abs($0.x) }.max() ?? 0,
                                            reachY: points.map { abs($0.y) }.max() ?? 0)
        }

        let extracted: [PageCardCorner: PageCardContinuousCorner?] = [
            .bottomRight: extract(lineIndex: 1, curveIndex: 2, origin: CGPoint(x: side, y: side)),
            .bottomLeft: extract(lineIndex: 5, curveIndex: 6, origin: CGPoint(x: 0, y: side)),
            .topLeft: extract(lineIndex: 9, curveIndex: 10, origin: .zero),
            .topRight: extract(lineIndex: 13, curveIndex: 14, origin: CGPoint(x: side, y: 0))
        ]
        var corners: [PageCardCorner: PageCardContinuousCorner] = [:]
        for (corner, geometry) in extracted {
            guard let geometry else { return nil }
            corners[corner] = geometry
        }
        return corners.count == 4 ? corners : nil
    }
}

/// A rounded rectangle with independent corners. PROLED cards reuse SwiftUI's continuous corner
/// segments so the inset card stays concentric with the window; all radii scale down in tiny panes.
struct PageCardShape: Shape {
    let radii: PageCardRadii

    /// The radii are measured on the screen, so left stays left in a right-to-left language too.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        // Preserve the original continuous corner path whenever no PROLED expansion is active.
        if radii.topLeft == radii.topRight && radii.topLeft == radii.bottomLeft && radii.topLeft == radii.bottomRight {
            return RoundedRectangle(cornerRadius: max(0, radii.topLeft), style: .continuous).path(in: rect)
        }
        guard let corners = PageCardContinuousGeometry.corners else { return circularPath(in: rect) }
        // makeCorners returns either all four corners or nil.
        let limit = min(rect.width, rect.height) / 2
        var values: [PageCardCorner: CGFloat] = [
            .topLeft: min(max(0, radii.topLeft), limit),
            .topRight: min(max(0, radii.topRight), limit),
            .bottomLeft: min(max(0, radii.bottomLeft), limit),
            .bottomRight: min(max(0, radii.bottomRight), limit)
        ]
        func reach(_ corner: PageCardCorner, _ axis: KeyPath<PageCardContinuousCorner, CGFloat>) -> CGFloat {
            corners[corner]![keyPath: axis] * values[corner]!
        }
        let top = reach(.topLeft, \.reachX) + reach(.topRight, \.reachX)
        let bottom = reach(.bottomLeft, \.reachX) + reach(.bottomRight, \.reachX)
        let left = reach(.topLeft, \.reachY) + reach(.bottomLeft, \.reachY)
        let right = reach(.topRight, \.reachY) + reach(.bottomRight, \.reachY)
        let scale = min(1, rect.width / max(1, top), rect.width / max(1, bottom),
                        rect.height / max(1, left), rect.height / max(1, right))
        for corner in values.keys { values[corner]! *= scale }

        let origins: [PageCardCorner: CGPoint] = [
            .topLeft: CGPoint(x: rect.minX, y: rect.minY),
            .topRight: CGPoint(x: rect.maxX, y: rect.minY),
            .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY),
            .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        ]
        func point(_ corner: PageCardCorner, _ normalized: CGPoint) -> CGPoint {
            let origin = origins[corner]!
            let radius = values[corner]!
            return CGPoint(x: origin.x + normalized.x * radius, y: origin.y + normalized.y * radius)
        }

        var path = Path()
        path.move(to: point(.topLeft, corners[.topLeft]!.end))
        for corner in [PageCardCorner.topRight, .bottomRight, .bottomLeft, .topLeft] {
            let geometry = corners[corner]!
            path.addLine(to: point(corner, geometry.start))
            guard values[corner]! > 0 else { continue }
            for segment in geometry.segments {
                path.addCurve(to: point(corner, segment.end),
                              control1: point(corner, segment.control1),
                              control2: point(corner, segment.control2))
            }
        }
        path.closeSubpath()
        return path
    }

    /// Used only if the running OS exports an unrecognized continuous-path topology.
    private func circularPath(in rect: CGRect) -> Path {
        let limit = min(rect.width, rect.height) / 2
        let tl = min(max(0, radii.topLeft), limit)
        let tr = min(max(0, radii.topRight), limit)
        let bl = min(max(0, radii.bottomLeft), limit)
        let br = min(max(0, radii.bottomRight), limit)
        let scale = min(1, rect.width / max(1, tl + tr), rect.width / max(1, bl + br),
                        rect.height / max(1, tl + bl), rect.height / max(1, tr + br))
        let topLeft = tl * scale, topRight = tr * scale
        let bottomLeft = bl * scale, bottomRight = br * scale
        let k: CGFloat = 0.5522847498307936
        let minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY

        var path = Path()
        path.move(to: CGPoint(x: minX + topLeft, y: minY))
        path.addLine(to: CGPoint(x: maxX - topRight, y: minY))
        path.addCurve(to: CGPoint(x: maxX, y: minY + topRight),
                      control1: CGPoint(x: maxX - topRight + k * topRight, y: minY),
                      control2: CGPoint(x: maxX, y: minY + topRight - k * topRight))
        path.addLine(to: CGPoint(x: maxX, y: maxY - bottomRight))
        path.addCurve(to: CGPoint(x: maxX - bottomRight, y: maxY),
                      control1: CGPoint(x: maxX, y: maxY - bottomRight + k * bottomRight),
                      control2: CGPoint(x: maxX - bottomRight + k * bottomRight, y: maxY))
        path.addLine(to: CGPoint(x: minX + bottomLeft, y: maxY))
        path.addCurve(to: CGPoint(x: minX, y: maxY - bottomLeft),
                      control1: CGPoint(x: minX + bottomLeft - k * bottomLeft, y: maxY),
                      control2: CGPoint(x: minX, y: maxY - bottomLeft + k * bottomLeft))
        path.addLine(to: CGPoint(x: minX, y: minY + topLeft))
        path.addCurve(to: CGPoint(x: minX + topLeft, y: minY),
                      control1: CGPoint(x: minX, y: minY + topLeft - k * topLeft),
                      control2: CGPoint(x: minX + topLeft - k * topLeft, y: minY))
        path.closeSubpath()
        return path
    }
}

/// Reports the card's AppKit screen frame, avoiding SwiftUI/AppKit coordinate-space ambiguity.
/// Window moves and screen changes are observed because they need not trigger a SwiftUI layout.
struct PageCardGeometryReader: NSViewRepresentable {
    /// Read by the SwiftUI body that owns the reader, so toggling the preference updates open cards.
    let proledBottomCorners: Bool
    let onChange: (PageCardRadii) -> Void

    func makeNSView(context: Context) -> GeometryView {
        GeometryView(proledBottomCorners: proledBottomCorners, onChange: onChange)
    }

    func updateNSView(_ view: GeometryView, context: Context) {
        view.proledBottomCorners = proledBottomCorners
        view.onChange = onChange
        view.report()
    }

    @MainActor final class GeometryView: NSView {
        var proledBottomCorners: Bool
        var onChange: (PageCardRadii) -> Void
        private var lastRadii: PageCardRadii?

        init(proledBottomCorners: Bool, onChange: @escaping (PageCardRadii) -> Void) {
            self.proledBottomCorners = proledBottomCorners
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        deinit { NotificationCenter.default.removeObserver(self) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(report),
                                                       name: NSWindow.didMoveNotification, object: window)
                NotificationCenter.default.addObserver(self, selector: #selector(report),
                                                       name: NSWindow.didChangeScreenNotification, object: window)
            }
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            report()
        }

        @objc func report() {
            let radii: PageCardRadii
            if let window, let screen = window.screen {
                let frame = window.convertToScreen(convert(bounds, to: nil))
                let enabled = proledBottomCorners && PROLEDDisplay.supportsBottomCorners(on: screen)
                radii = PageCardRadii.proLED(frame: frame, screenFrame: screen.frame,
                                             baseRadius: PageCard.radius, enabled: enabled)
            } else {
                radii = .flat(PageCard.radius)
            }
            guard radii != lastRadii else { return }
            lastRadii = radii
            // AppKit can report during layout; hop once before changing SwiftUI state.
            Task { @MainActor [weak self] in
                guard let self, self.lastRadii == radii else { return }
                self.onChange(radii)
            }
        }
    }
}
