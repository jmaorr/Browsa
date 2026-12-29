import AppKit
import BrowserCore
import SwiftUI

/// What you draw with on an easel.
enum EaselPen: String, CaseIterable {
    case pen, marker, eraser

    var symbol: String { switch self { case .pen: "pencil"; case .marker: "highlighter"; case .eraser: "eraser" } }
    var name: LocalizedStringKey { switch self { case .pen: "Pen"; case .marker: "Marker"; case .eraser: "Eraser" } }
    /// Thin to thick. The pen's and the marker's are on the canvas; the eraser's are on the screen, so zooming in erases finer.
    var widths: [Double] { switch self { case .pen: [1.5, 3, 6, 12]; case .marker: [8, 16, 24, 40]; case .eraser: [10, 22, 44, 80] } }

    static func widths(of drawing: EaselItem) -> [Double] { (drawing.isMarker ? EaselPen.marker : .pen).widths }

    /// You read through a marker.
    static let markerOpacity = 0.4
    /// A marker's tip is flat, a pen's round.
    static func style(_ width: Double, marker: Bool) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: marker ? .square : .round, lineJoin: .round)
    }
}

extension EaselItem {
    /// Of a drawing.
    var lineWidth: Double { line ?? 3 }
    var isMarker: Bool { marker ?? false }

    /// A drawing through these points of the canvas.
    init?(drawing stroke: [CGPoint], color: Int, line: Double, marker: Bool) {
        let xs = stroke.map(\.x), ys = stroke.map(\.y)
        guard stroke.count > 1, let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return nil }
        let w = max(x1 - x0, 4), h = max(y1 - y0, 4)
        self.init(kind: .drawing, x: x0, y: y0, w: w, h: h, color: color, points: stroke.map { [($0.x - x0) / w, ($0.y - y0) / h] },
                  line: line, marker: marker ? true : nil)
    }

    /// Its points on the canvas.
    var stroke: [CGPoint] {
        let c = cos(turned * .pi / 180), s = sin(turned * .pi / 180), mx = x + w / 2, my = y + h / 2
        return points.filter { $0.count == 2 }.map {
            let dx = ($0[0] - 0.5) * w, dy = ($0[1] - 0.5) * h
            return CGPoint(x: mx + dx * c - dy * s, y: my + dx * s + dy * c)
        }
    }
}

extension Easel {
    /// Takes away what an eraser moving from `a` to `b` touches of the drawings. Undo is up to whoever moves it, so one
    /// sweep is one step.
    func erase(from a: CGPoint, to b: CGPoint, radius: Double) {
        var items: [EaselItem] = [], gone: Set<UUID> = []
        for item in file.items {
            guard item.kind == .drawing, item.box.insetBy(dx: -radius - item.lineWidth, dy: -radius - item.lineWidth)
                .intersects(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(abs(a.x - b.x), 1), height: max(abs(a.y - b.y), 1))),
                let left = StrokeCut.pieces(of: item.stroke, erasing: a, to: b, radius: radius + item.lineWidth / 2)
            else { items.append(item); continue }
            // One in a column goes as a whole: its pieces would be stacked under each other.
            var pieces = item.column == nil ? left.compactMap { EaselItem(drawing: $0, color: item.color, line: item.lineWidth, marker: item.isMarker) } : []
            // The first piece is still the same drawing, so lines to it stay.
            if pieces.isEmpty { gone.insert(item.id) } else { pieces[0].id = item.id }
            items += pieces
        }
        guard items != file.items else { return }
        file.items = items.filter { $0.from.map(gone.contains) != true && $0.to.map(gone.contains) != true }
        if let s = selection, gone.contains(s) { selection = nil }
        picked.subtract(gone)
    }
}

/// The pointer while drawing: the pen or marker with its colour and thickness at the tip, or the eraser at its size.
@MainActor
enum EaselCursor {
    private static var kept: [String: (NSImage, UnitPoint)] = [:]

    static func style(_ pen: EaselPen, color: Int, width: CGFloat) -> PointerStyle {
        let (image, spot) = image(pen, color: color, width: width)
        return .image(Image(nsImage: image), hotSpot: spot)
    }

    /// The picture, and which point of it draws.
    static func image(_ pen: EaselPen, color: Int, width: CGFloat) -> (NSImage, UnitPoint) {
        // Zoomed far in, a line is wider than a pointer should be.
        let width = min(max(width, 3), 96).rounded()
        let key = "\(pen.rawValue) \(color) \(width)"
        if let k = kept[key] { return k }
        let made = pen == .eraser ? ring(width) : tip(pen, NSColor(EaselColor.of(color)), width)
        if kept.count > 60 { kept = [:] }
        kept[key] = made
        return made
    }

    private static func ring(_ width: CGFloat) -> (NSImage, UnitPoint) {
        let image = NSImage(size: NSSize(width: width + 4, height: width + 4), flipped: false) { r in
            // White inside black, so it shows on any paper.
            let circle = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
            NSColor.white.withAlphaComponent(0.25).setFill(); circle.fill()
            NSColor.black.withAlphaComponent(0.75).setStroke(); circle.lineWidth = 3; circle.stroke()
            NSColor.white.setStroke(); circle.lineWidth = 1.25; circle.stroke()
            return true
        }
        return (image, .center)
    }

    private static func tip(_ pen: EaselPen, _ color: NSColor, _ width: CGFloat) -> (NSImage, UnitPoint) {
        // Drawn upright with its tip at zero, then leant over to the right.
        let marker = pen == .marker, half: CGFloat = marker ? 5.5 : 3.75, shoulder: CGFloat = marker ? 11 : 9, end: CGFloat = marker ? 27 : 28
        let nibTop: CGFloat = marker ? 5 : 3.6, nibHalf: CGFloat = marker ? 2.75 : 1.5
        let whole = NSBezierPath()
        whole.move(to: NSPoint(x: marker ? -nibHalf : 0, y: 0))
        if marker { whole.line(to: NSPoint(x: nibHalf, y: 1.8)) }
        whole.line(to: NSPoint(x: nibHalf, y: nibTop))
        whole.line(to: NSPoint(x: half, y: shoulder))
        whole.line(to: NSPoint(x: half, y: end - 2)); whole.curve(to: NSPoint(x: half - 2, y: end), controlPoint1: NSPoint(x: half, y: end), controlPoint2: NSPoint(x: half, y: end))
        whole.line(to: NSPoint(x: 2 - half, y: end)); whole.curve(to: NSPoint(x: -half, y: end - 2), controlPoint1: NSPoint(x: -half, y: end), controlPoint2: NSPoint(x: -half, y: end))
        whole.line(to: NSPoint(x: -half, y: shoulder))
        whole.line(to: NSPoint(x: -nibHalf, y: nibTop))
        whole.close()
        whole.lineJoinStyle = .round

        let nib = width / 2 + 2, reach = (end + half) * sin(.pi / 4) + 3
        let left = max(nib, 5), side = left + max(nib, reach)
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let dot = NSBezierPath(ovalIn: NSRect(x: left - width / 2, y: left - width / 2, width: width, height: width))
            color.withAlphaComponent(marker ? 0.5 : 1).setFill(); dot.fill()
            NSColor.black.withAlphaComponent(0.35).setStroke(); dot.lineWidth = 0.75; dot.stroke()
            let lean = NSAffineTransform()
            lean.translateX(by: left, yBy: left); lean.rotate(byDegrees: -45); lean.concat()
            NSColor.white.setStroke(); whole.lineWidth = 4; whole.stroke()
            NSColor.white.setFill(); whole.fill()
            NSGraphicsContext.saveGraphicsState()
            whole.addClip()
            color.setFill()
            NSRect(x: -half, y: 0, width: half * 2, height: nibTop).fill()
            // A band in its colour, so you can tell which one you hold.
            NSRect(x: -half, y: end - 9, width: half * 2, height: marker ? 5 : 3).fill()
            NSGraphicsContext.restoreGraphicsState()
            NSColor(white: 0.1, alpha: 1).setStroke(); whole.lineWidth = 1.25; whole.stroke()
            return true
        }
        return (image, UnitPoint(x: left / side, y: 1 - left / side))
    }
}

/// A thickness in the bar, as a dot.
struct BarThickness: View {
    let index: Int
    let isPicked: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            Circle().fill(Color.primary).frame(width: [4, 7, 10, 14][index], height: [4, 7, 10, 14][index])
                .frame(width: 28, height: 28)
                .modifier(BarHover(isOn: isPicked))
        }
        .buttonStyle(.plain).help("Thickness \(index + 1)")
        .accessibilityLabel(Text("Thickness \(index + 1)")).accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}
