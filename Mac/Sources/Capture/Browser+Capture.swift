import AppKit
import SwiftUI
import BrowserCore
import BrowserEngine

/// View › Capture: a picture of part of the page, of the page as it's showing, or of the whole page from top
/// to bottom. Every capture opens in the capture editor (`CaptureEditors`), where it can be marked up and then
/// copied, saved or shared. Nothing is written to disk here.
extension Browser {
    /// The page a capture is of: Reader when it's showing, else the tab's own page. Nil where there's no web
    /// page to photograph (no tab, Welcome, the Library).
    private var capturePage: (any EnginePage)? {
        guard let tab = currentTab, tab.url != nil, !Welcome.isWelcome(tab.url), !LibraryPage.isLibrary(tab.url) else { return nil }
        if isReaderShowing, let reader { return reader.page }
        return controller(for: tab).page
    }

    /// Dims the page so an area can be dragged out (`CaptureAreaOverlay`). Asking again, or Escape, calls it off.
    func captureArea() {
        guard capturePage != nil else {
            showToast("There's no page to capture here")
            return
        }
        commandBar = nil
        isSelectingCaptureArea.toggle()
    }

    /// The overlay's answer: `rect` is what was dragged out, in `overlay`'s coordinates.
    func finishCaptureArea(_ rect: CGRect, in overlay: NSView) {
        isSelectingCaptureArea = false
        guard let page = capturePage else { return }
        // The overlay sits over the page but isn't the page: the engine wants the rectangle in the page view's terms.
        let pageRect = page.view.convert(rect, from: overlay).intersection(page.view.bounds)
        guard !pageRect.isNull else { return }
        capture(pointWidth: pageRect.width) { await page.snapshot(rect: pageRect) }
    }

    func captureVisiblePage() {
        guard let page = capturePage else {
            showToast("There's no page to capture here")
            return
        }
        isSelectingCaptureArea = false
        capture(pointWidth: page.view.bounds.width) { await page.snapshot(rect: nil) }
    }

    func captureFullPage() {
        guard let page = capturePage else {
            showToast("There's no page to capture here")
            return
        }
        isSelectingCaptureArea = false
        showToast("Capturing the full page…")
        capture(pointWidth: page.view.bounds.width) { [weak self] in
            guard let result = await page.fullPageSnapshot(maxPixelHeight: CaptureGeometry.maxFullPagePixelHeight) else { return nil }
            if result.isTruncated {
                self?.showToast("This page is very long, so the capture stops part of the way down")
            }
            return result.image
        }
    }

    /// Takes the picture and opens it in the editor. `pointWidth` is how wide the captured part is on screen,
    /// which with the picture's width in pixels says how many pixels make a point (2 on a Retina display).
    private func capture(pointWidth: CGFloat, _ take: @escaping @MainActor () async -> CGImage?) {
        guard !isCapturing, let tab = currentTab else { return }
        isCapturing = true
        // A private tab's site isn't named in the downloads list.
        let sourceURL = tab.isPrivate ? nil : tab.url
        Task { @MainActor in
            defer { isCapturing = false }
            guard let image = await take() else {
                showToast("Couldn't capture this page")
                return
            }
            let scale = pointWidth > 0 ? max(1, CGFloat(image.width) / pointWidth) : 1
            CaptureEditors.shared.open(image, scale: scale, sourceURL: sourceURL, library: library, browser: self)
        }
    }
}

// MARK: - Choosing an area

/// The dimmed layer over the page while an area is chosen: a crosshair, drag to draw the rectangle, let go to
/// capture what's under it. The capture is of the page itself, so this layer is never in the picture.
struct CaptureAreaOverlay: NSViewRepresentable {
    @Environment(Browser.self) private var browser

    func makeNSView(context: Context) -> CaptureAreaView {
        let view = CaptureAreaView()
        let browser = browser
        view.onSelect = { [weak browser] rect, view in browser?.finishCaptureArea(rect, in: view) }
        view.onCancel = { [weak browser] in browser?.isSelectingCaptureArea = false }
        return view
    }

    func updateNSView(_ view: CaptureAreaView, context: Context) {}
}

final class CaptureAreaView: NSView {
    var onSelect: ((CGRect, NSView) -> Void)?
    var onCancel: (() -> Void)?
    private var start: CGPoint?
    private var current: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Capture area. Drag over the part of the page to capture. Press Escape to cancel.")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// What's been dragged out so far, or nil before a drag and while it's still too small to count.
    private var selection: CGRect? {
        guard let start, let current else { return nil }
        return CaptureGeometry.selection(from: start, to: current, in: bounds)
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved],
                                       owner: self))
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        let chosen = selection
        start = nil
        current = nil
        needsDisplay = true
        // A click or a tiny drag isn't a choice: the page stays dimmed for another go.
        if let chosen { onSelect?(chosen, self) }
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }
    override func cancelOperation(_ sender: Any?) { onCancel?() }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // Dim everything but the selection.
        context.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.addRect(bounds)
        if let selection { context.addRect(selection) }
        context.fillPath(using: .evenOdd)

        guard let selection else {
            if start == nil { drawLabel("Drag to capture an area  ·  Esc to cancel", centredAt: CGPoint(x: bounds.midX, y: 28)) }
            return
        }
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(1)
        context.stroke(selection.insetBy(dx: -0.5, dy: -0.5))
        // The size, just under the selection, or inside it when there's no room below.
        let below = selection.maxY + 18 < bounds.maxY
        drawLabel("\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))",
                  centredAt: CGPoint(x: selection.midX, y: below ? selection.maxY + 16 : selection.maxY - 16))
    }

    private func drawLabel(_ text: String, centredAt centre: CGPoint) {
        let string = NSAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ])
        let size = string.size()
        var pill = CGRect(x: centre.x - size.width / 2 - 8, y: centre.y - size.height / 2 - 3,
                          width: size.width + 16, height: size.height + 6)
        // Kept on the page when the selection is hard against an edge.
        pill.origin.x = min(max(pill.minX, bounds.minX + 4), max(bounds.maxX - pill.width - 4, bounds.minX + 4))
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        string.draw(at: CGPoint(x: pill.minX + 8, y: pill.minY + 3))
    }
}
