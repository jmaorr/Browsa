import AppKit
import SwiftUI
import BrowserCore
import BrowserEngine

/// View › Capture: a picture of part of the page, of the page as it's showing, or of the whole page from top
/// to bottom. Every capture opens in the capture editor (`CaptureEditors`), where it can be marked up and then
/// copied or saved. Nothing is written to disk here.
extension Browser {
    /// The page a capture is of: Reader when it's showing, else the tab's own page. Nil where there's no web
    /// page to photograph (no tab, Welcome, the Library).
    private var capturePage: (any EnginePage)? {
        guard let tab = currentTab, tab.url != nil, !Welcome.isWelcome(tab.url), !BuiltInPage.isOne(tab.url) else { return nil }
        if isReaderShowing, let reader { return reader.page }
        return controller(for: tab).page
    }

    /// Dims the page so an area can be dragged out (`CaptureAreaOverlay`). Asking again, or Escape, calls it off.
    func captureArea() {
        guard capturePage != nil else {
            showToast(String(localized: "There's no page to capture here"))
            return
        }
        commandBar = nil
        if isSelectingCaptureArea, captureSelection == .area { isSelectingCaptureArea = false; return }
        captureSelection = .area
        isSelectingCaptureArea = true
    }

    /// Highlights the page element under the pointer (a card, a section, a button: whatever block the
    /// page's own code draws there); scrolling or the arrow keys widen it to the block around it or
    /// narrow it back, and a click captures it. Asking again, or Escape, calls it off.
    func captureElement() {
        guard capturePage != nil else {
            showToast(String(localized: "There's no page to capture here"))
            return
        }
        commandBar = nil
        if isSelectingCaptureArea, captureSelection == .element { isSelectingCaptureArea = false; return }
        captureSelection = .element
        isSelectingCaptureArea = true
    }

    /// The element `level` blocks out from the one under `point` (overlay coordinates), as its frame in
    /// the overlay's coordinates and a short name for it, or nil where there's nothing to pick.
    func captureElement(at point: CGPoint, level: Int, in overlay: NSView) async -> (CGRect, String, Int)? {
        guard let page = capturePage else { return nil }
        let zoom = max(page.zoom, 0.1)
        let p = page.view.convert(point, from: overlay)
        let flipped = page.view.isFlipped ? p.y : page.view.bounds.height - p.y
        let js = CaptureElementPicker.script + "\nreturn pick(\(p.x / zoom), \(flipped / zoom), \(level));"
        guard let value = try? await page.evaluate(js, inWorld: "browsa.capture") as? [String: Any],
              let x = value["x"] as? Double, let y = value["y"] as? Double,
              let w = value["w"] as? Double, let h = value["h"] as? Double, w > 1, h > 1 else { return nil }
        let used = value["level"] as? Int ?? level
        let topLeft = CGPoint(x: x * zoom, y: page.view.isFlipped ? y * zoom : page.view.bounds.height - (y + h) * zoom)
        let inPage = CGRect(origin: topLeft, size: CGSize(width: w * zoom, height: h * zoom))
        let rect = overlay.convert(inPage, from: page.view)
        return (rect, value["label"] as? String ?? "", used)
    }

    /// The picked element on its own: whatever covers it (a sticky header, a floating bar) is hidden while
    /// the picture is taken, and its rounded corners are cut out, so the PNG holds the element and nothing else.
    /// One that runs past the window is photographed a screenful at a time, unless it sits in a part of the page
    /// that scrolls or stays put on its own: then it's the part that shows.
    func finishCaptureElement(_ rect: CGRect, in overlay: NSView) {
        isSelectingCaptureArea = false
        guard let page = capturePage else { return }
        let bounds = page.view.bounds
        let whole = page.view.convert(rect, from: overlay)
        let pageRect = whole.intersection(bounds)
        guard !pageRect.isNull else { return }
        capture(pointWidth: pageRect.width) { [weak self] in
            let prepared = try? await page.evaluate(CaptureElementPicker.script + "\nreturn await isolate();", inWorld: "browsa.capture") as? [String: Any]
            var image: CGImage?, isWhole = whole.height <= pageRect.height + 1
            if !isWhole, let top = prepared?["top"] as? Double, let height = prepared?["height"] as? Double, height > 0,
               let long = await page.fullPageSnapshot(part: top...(top + height), maxPixelHeight: CaptureGeometry.maxFullPagePixelHeight) {
                let scale = CGFloat(long.image.width) / max(bounds.width, 1)
                image = long.image.cropping(to: CGRect(x: (pageRect.minX * scale).rounded(), y: 0,
                                                       width: (pageRect.width * scale).rounded(), height: CGFloat(long.image.height)))
                isWhole = !long.isTruncated
                if long.isTruncated { self?.showToast(String(localized: "This is very long, so the capture stops part of the way down")) }
            }
            if image == nil { image = await page.snapshot(rect: pageRect) }
            _ = try? await page.evaluate(CaptureElementPicker.script + "\nreturn restore();", inWorld: "browsa.capture")
            guard let image else { return nil }
            // A side the window or the length limit cut has no corners of its own.
            let radii = isWhole ? (prepared?["radii"] as? [Double])?.map { CGFloat($0) } ?? [] : []
            let scale = CGFloat(image.width) / max(pageRect.width, 1) * max(page.zoom, 0.1)
            return CaptureElementPicker.cutOut(image, radii: radii.map { $0 * scale })
        }
    }

    /// The overlay's answer: `rect` is what was dragged out, in `overlay`'s coordinates.
    func finishCaptureArea(_ rect: CGRect, in overlay: NSView) {
        if captureSelection == .element { return finishCaptureElement(rect, in: overlay) }
        isSelectingCaptureArea = false
        guard let page = capturePage else { return }
        // The overlay sits over the page but isn't the page: the engine wants the rectangle in the page view's terms.
        let pageRect = page.view.convert(rect, from: overlay).intersection(page.view.bounds)
        guard !pageRect.isNull else { return }
        capture(pointWidth: pageRect.width) { await page.snapshot(rect: pageRect) }
    }

    func captureVisiblePage() {
        guard let page = capturePage else {
            showToast(String(localized: "There's no page to capture here"))
            return
        }
        isSelectingCaptureArea = false
        capture(pointWidth: page.view.bounds.width) { await page.snapshot(rect: nil) }
    }

    func captureFullPage() {
        guard let page = capturePage else {
            showToast(String(localized: "There's no page to capture here"))
            return
        }
        isSelectingCaptureArea = false
        showToast(String(localized: "Capturing the full page…"))
        capture(pointWidth: page.view.bounds.width) { [weak self] in
            guard let result = await page.fullPageSnapshot(part: nil, maxPixelHeight: CaptureGeometry.maxFullPagePixelHeight) else { return nil }
            if result.isTruncated {
                self?.showToast(String(localized: "This page is very long, so the capture stops part of the way down"))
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
                showToast(String(localized: "Couldn't capture this page"))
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
        view.pickElement = { [weak browser] point, level, view in
            await browser?.captureElement(at: point, level: level, in: view)
        }
        view.picksElements = browser.captureSelection == .element
        return view
    }

    func updateNSView(_ view: CaptureAreaView, context: Context) {
        view.picksElements = browser.captureSelection == .element
    }
}

final class CaptureAreaView: NSView {
    var onSelect: ((CGRect, NSView) -> Void)?
    var onCancel: (() -> Void)?
    /// Choosing an element rather than dragging: the element under the pointer is highlighted.
    var picksElements = false {
        didSet {
            guard picksElements != oldValue else { return }
            hovered = nil
            needsDisplay = true
            window?.makeFirstResponder(self)
        }
    }
    var pickElement: ((CGPoint, Int, NSView) async -> (CGRect, String, Int)?)?
    /// The highlighted element: its frame here, its name, and how many blocks out from the innermost.
    private var hovered: (rect: CGRect, label: String, level: Int)?
    private var level = 0
    private var pointer: CGPoint?
    private var isPicking = false, picksAgain = false
    /// How far the fingers have scrolled towards the next block out or in.
    private var scrolled: CGFloat = 0
    private var start: CGPoint?
    private var current: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Capture area. Drag over the part of the page to capture. Press Escape to cancel."))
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
    override func mouseMoved(with event: NSEvent) {
        if picksElements {
            NSCursor.pointingHand.set()
            let point = convert(event.locationInWindow, from: nil)
            // A new spot starts from the innermost block again.
            if let hovered, !hovered.rect.contains(point) { level = 0 }
            pointer = point
            refreshPick()
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    /// Asks the page which element is under the pointer, `level` blocks out. One question at a time: the pointer
    /// moves far more often than a busy page can answer, so moves made meanwhile become one more question after it.
    private func refreshPick() {
        guard !isPicking else { picksAgain = true; return }
        guard let pointer, let pickElement else { return }
        isPicking = true
        let level = level
        Task { @MainActor [weak self] in
            guard let self else { return }
            let found = await pickElement(pointer, level, self)
            self.isPicking = false
            if self.picksElements {
                self.hovered = found.map { (rect: $0.0, label: $0.1, level: $0.2) }
                if let found, self.level == level { self.level = found.2 }
                self.needsDisplay = true
            }
            if self.picksAgain { self.picksAgain = false; self.refreshPick() }
        }
    }

    /// Scrolling up (or the up arrow) widens to the block around the highlighted one; down narrows back.
    override func scrollWheel(with event: NSEvent) {
        guard picksElements else { return super.scrollWheel(with: event) }
        let delta = event.scrollingDeltaY
        guard event.hasPreciseScrollingDeltas else {
            if delta != 0 { step(delta > 0 ? 1 : -1) }
            return
        }
        // A trackpad sends many small moves: one block for each stretch of them, and none for the glide after.
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { scrolled = 0 }
        scrolled += delta
        guard abs(scrolled) >= 36 else { return }
        step(scrolled > 0 ? 1 : -1)
        scrolled = 0
    }

    override func keyDown(with event: NSEvent) {
        guard picksElements else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 126: step(1)       // up arrow: wider
        case 125: step(-1)      // down arrow: narrower
        case 36, 76: if let hovered { onSelect?(hovered.rect, self) }   // Return
        default: super.keyDown(with: event)
        }
    }

    private func step(_ by: Int) {
        let next = max(0, level + by)
        guard next != level || by > 0 else { return }
        level = next
        refreshPick()
    }

    // MARK: Dragging

    override func mouseDown(with event: NSEvent) {
        if picksElements { return }
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if picksElements { return }
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if picksElements {
            if let hovered { onSelect?(hovered.rect, self) }
            return
        }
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
        if picksElements { return drawElement(in: context) }
        // Dim everything but the selection.
        context.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.addRect(bounds)
        if let selection { context.addRect(selection) }
        context.fillPath(using: .evenOdd)

        guard let selection else {
            if start == nil { drawLabel(String(localized: "Drag to capture an area  ·  Esc to cancel"), centredAt: CGPoint(x: bounds.midX, y: 28)) }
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

    /// Element mode: the page dimmed around the highlighted element, an accent outline and its name.
    private func drawElement(in context: CGContext) {
        context.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.addRect(bounds)
        if let hovered { context.addPath(CGPath(roundedRect: hovered.rect, cornerWidth: 4, cornerHeight: 4, transform: nil)) }
        context.fillPath(using: .evenOdd)
        guard let hovered else {
            drawLabel(String(localized: "Point at part of the page  ·  Esc to cancel"), centredAt: CGPoint(x: bounds.midX, y: 28))
            return
        }
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.setLineWidth(2)
        context.addPath(CGPath(roundedRect: hovered.rect.insetBy(dx: -1, dy: -1), cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.strokePath()
        let size = "\(Int(hovered.rect.width.rounded())) × \(Int(hovered.rect.height.rounded()))"
        let text = hovered.label.isEmpty ? size : "\(hovered.label)  ·  \(size)"
        let below = hovered.rect.maxY + 18 < bounds.maxY
        drawLabel(text, centredAt: CGPoint(x: hovered.rect.midX, y: below ? hovered.rect.maxY + 16 : max(hovered.rect.minY - 16, 14)))
        drawLabel(String(localized: "Click to capture  ·  Scroll or ↑↓ for a bigger or smaller block  ·  Esc to cancel"),
                  centredAt: CGPoint(x: bounds.midX, y: bounds.maxY - 22))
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

/// What the capture overlay is choosing.
enum CaptureSelection { case area, element }

/// Finds the block a capture of "this element" means. The innermost element under the point is often
/// a word, an icon or a wrapper as wide as the page; this walks out from it to the first element that
/// is a real block (at least 24 pt each way, not inline text), then `level` blocks further out, and
/// stops below the page itself. The frame is in CSS pixels from the viewport's top left.
enum CaptureElementPicker {
    static let script = """
    function pick(x, y, level) {
      let e = document.elementFromPoint(x, y);
      if (!e) return null;
      const vw = innerWidth, vh = innerHeight;
      const isBlock = el => {
        const r = el.getBoundingClientRect(), cs = getComputedStyle(el);
        if (r.width < 24 || r.height < 24) return false;
        if (cs.display === "inline" || cs.display === "contents") return false;
        return true;
      };
      const tooBig = el => el === document.body || el === document.documentElement;
      while (e && !isBlock(e) && !tooBig(e.parentElement || document.body)) e = e.parentElement;
      if (!e || tooBig(e)) return null;
      const chain = [e];
      for (let p = e.parentElement; p && !tooBig(p); p = p.parentElement) {
        const a = chain[chain.length - 1].getBoundingClientRect(), b = p.getBoundingClientRect();
        // A wrapper exactly the size of what it holds adds nothing: skip it.
        if (Math.abs(a.width - b.width) < 2 && Math.abs(a.height - b.height) < 2) continue;
        if (isBlock(p)) chain.push(p);
      }
      const i = Math.max(0, Math.min(level, chain.length - 1));
      const el = chain[i], r = el.getBoundingClientRect();
      window.__browsaPicked = el;
      let label = el.tagName.toLowerCase();
      if (el.id) label += "#" + el.id;
      else if (typeof el.className === "string" && el.className.trim()) label += "." + el.className.trim().split(/\\s+/)[0];
      return { x: r.left, y: r.top, w: r.width, h: r.height, label: label.slice(0, 40), level: i };
    }

    // Hides everything drawn over the picked element (found by sampling points across it), waits for
    // the page to redraw, and gives the element's corner radii in CSS pixels: top-left, top-right,
    // bottom-right, bottom-left.
    async function isolate() {
      const el = window.__browsaPicked;
      if (!el || !el.isConnected) return { radii: [] };
      const r = el.getBoundingClientRect();
      const hidden = new Set();
      const steps = 12;
      for (let ix = 0; ix <= steps; ix++) for (let iy = 0; iy <= steps; iy++) {
        const x = Math.min(innerWidth - 1, Math.max(0, r.left + 1 + (r.width - 2) * ix / steps));
        const y = Math.min(innerHeight - 1, Math.max(0, r.top + 1 + (r.height - 2) * iy / steps));
        for (const hit of document.elementsFromPoint(x, y)) {
          if (hit === el || el.contains(hit)) break;
          if (hit.contains(el)) break;
          hidden.add(hit);
        }
      }
      window.__browsaHidden = [...hidden].map(e => [e, e.style.getPropertyValue("visibility"), e.style.getPropertyPriority("visibility")]);
      for (const e of hidden) e.style.setProperty("visibility", "hidden", "important");
      await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)));
      const cs = getComputedStyle(el);
      const radius = v => {
        const n = parseFloat(v) || 0;
        return String(v).trim().split(" ")[0].endsWith("%") ? n / 100 * Math.min(r.width, r.height) : n;
      };
      const half = Math.min(r.width, r.height) / 2;
      // Where it is in the page, for one longer than the window. Not when it moves apart from the page: fixed, or in
      // something that scrolls or cuts off by itself.
      let ownPlace = true;
      for (let p = el; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
        const s = getComputedStyle(p);
        if (s.position === "fixed" || (p !== el && s.overflowY !== "visible" && p.scrollHeight > p.clientHeight + 1)) { ownPlace = false; break; }
      }
      const now = el.getBoundingClientRect();
      const place = ownPlace ? { top: now.top + scrollY, height: now.height } : {};
      return { ...place, radii: [cs.borderTopLeftRadius, cs.borderTopRightRadius, cs.borderBottomRightRadius, cs.borderBottomLeftRadius]
        .map(v => Math.min(radius(v), half)) };
    }

    function restore() {
      for (const [e, value, priority] of window.__browsaHidden || []) {
        if (value) e.style.setProperty("visibility", value, priority); else e.style.removeProperty("visibility");
      }
      window.__browsaHidden = [];
      return true;
    }
    """

    /// The picture with the element's rounded corners made transparent. `radii` are in pixels:
    /// top-left, top-right, bottom-right, bottom-left.
    static func cutOut(_ image: CGImage, radii: [CGFloat]) -> CGImage {
        guard radii.count == 4, radii.contains(where: { $0 > 0.5 }),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let (tl, tr, br, bl) = (radii[0], radii[1], radii[2], radii[3])
        // Core Graphics counts y from the bottom, so the top corners are at y = h.
        let path = CGMutablePath()
        path.move(to: CGPoint(x: tl, y: h))
        path.addLine(to: CGPoint(x: w - tr, y: h))
        path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w, y: h - tr), radius: tr)
        path.addLine(to: CGPoint(x: w, y: br))
        path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w - br, y: 0), radius: br)
        path.addLine(to: CGPoint(x: bl, y: 0))
        path.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: 0, y: bl), radius: bl)
        path.addLine(to: CGPoint(x: 0, y: h - tl))
        path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: tl, y: h), radius: tl)
        path.closeSubpath()
        context.addPath(path)
        context.clip()
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage() ?? image
    }
}
