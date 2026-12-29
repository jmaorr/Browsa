import AppKit
import WebKit
import BrowserCore
import BrowserEngine

/// Full-page capture: WebKit can only photograph what's showing, so the page is scrolled a screenful at a
/// time, each screenful is photographed, and the strips are joined into one tall picture.
/// `CaptureGeometry.tilePlan` (BrowserCore) decides where the strips fall; this file does the scrolling.
extension WebKitPage {
    /// The isolated script world the capture's own scripts run in, out of the page's reach.
    private static let captureWorld = "browsa.capture"

    public func fullPageSnapshot(part: ClosedRange<Double>?, maxPixelHeight: Int) async -> FullPageSnapshot? {
        guard let window = webView.window, webView.bounds.width >= 1, webView.bounds.height >= 1 else { return nil }
        // Whatever happens below, the page gets its scroll position and its styles back.
        guard let metrics = try? await evaluate(Self.prepareScript, inWorld: Self.captureWorld) as? [String: Any],
              let contentHeight = (metrics["height"] as? NSNumber)?.doubleValue,
              let viewportHeight = (metrics["viewport"] as? NSNumber)?.doubleValue, viewportHeight >= 1 else {
            _ = try? await evaluate(Self.restoreScript(x: nil, y: nil), inWorld: Self.captureWorld)
            return nil
        }
        let startX = (metrics["x"] as? NSNumber)?.doubleValue ?? 0, startY = (metrics["y"] as? NSNumber)?.doubleValue ?? 0
        let image = await stitchedTiles(part: part, contentHeight: contentHeight, viewportHeight: viewportHeight,
                                        backingScale: window.backingScaleFactor, maxPixelHeight: maxPixelHeight)
        _ = try? await evaluate(Self.restoreScript(x: startX, y: startY), inWorld: Self.captureWorld)
        return image
    }

    private func stitchedTiles(part: ClosedRange<Double>?, contentHeight: Double, viewportHeight: Double, backingScale: CGFloat,
                               maxPixelHeight: Int) async -> FullPageSnapshot? {
        let bounds = webView.bounds
        // The page measures itself in CSS pixels, which page zoom makes bigger or smaller than the view's points.
        let pointsPerCSSPixel = bounds.height / viewportHeight
        let pixelsPerCSSPixel = pointsPerCSSPixel * backingScale
        let start = max(part?.lowerBound ?? 0, 0)
        let plan = if let part {
            CaptureGeometry.tilePlan(from: start, to: part.upperBound, pageHeight: contentHeight, viewportHeight: viewportHeight,
                                     pixelsPerUnit: pixelsPerCSSPixel, maxPixelHeight: maxPixelHeight)
        } else {
            CaptureGeometry.tilePlan(contentHeight: contentHeight, viewportHeight: viewportHeight,
                                     pixelsPerUnit: pixelsPerCSSPixel, maxPixelHeight: maxPixelHeight)
        }
        let width = Int((bounds.width * backingScale).rounded()), height = Int((plan.totalHeight * pixelsPerCSSPixel).rounded())
        guard !plan.tiles.isEmpty, width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        for (index, tile) in plan.tiles.enumerated() {
            // Bars that stay put while the page scrolls (a fixed header, a chat bubble) would be in every strip,
            // so they're hidden once the first one, where they belong, has been taken. They're no part of a stretch.
            let script = Self.scrollScript(to: tile.scrollY, hidesFixed: part != nil || index > 0)
            guard let landed = (try? await evaluate(script, inWorld: Self.captureWorld) as? NSNumber)?.doubleValue else { return nil }
            // Pictures that load as they scroll into view get a moment to arrive.
            try? await Task.sleep(for: .milliseconds(150))
            // The page may not have scrolled exactly where it was asked to (it rounds, or it got shorter),
            // so the strip is found from where it really is.
            let cropY = min(max(start + tile.destinationY - landed, 0), viewportHeight - tile.height)
            let rect = CGRect(x: 0, y: cropY * pointsPerCSSPixel, width: bounds.width, height: tile.height * pointsPerCSSPixel)
            guard let strip = await snapshot(rect: rect) else { return nil }
            let top = (tile.destinationY * pixelsPerCSSPixel).rounded()
            let bottom = min(((tile.destinationY + tile.height) * pixelsPerCSSPixel).rounded(), CGFloat(height))
            // Core Graphics counts up from the bottom of the picture.
            context.draw(strip, in: CGRect(x: 0, y: CGFloat(height) - bottom, width: CGFloat(width), height: bottom - top))
        }
        guard let image = context.makeImage() else { return nil }
        return FullPageSnapshot(image: image, isTruncated: plan.isTruncated)
    }

    /// Gets the page ready and measures it. Adds a stylesheet that turns off smooth scrolling and scroll snapping
    /// (each scroll must land at once, exactly), hides the scrollbar, and gives the two marker attributes their
    /// meaning: "hide" for fixed bars, "unstick" for sticky ones. Returns the page's height, the window's, and
    /// where the page is scrolled to now.
    private static let prepareScript = """
        const style = document.createElement('style');
        style.id = 'browsa-capture-style';
        style.textContent = `
          *, *::before, *::after { scroll-behavior: auto !important; }
          html, body { scroll-snap-type: none !important; }
          html::-webkit-scrollbar, body::-webkit-scrollbar { display: none !important; }
          [data-browsa-capture-unstick] { position: relative !important; inset: auto !important; }
          [data-browsa-capture-hide] { visibility: hidden !important; }
        `;
        (document.head || document.documentElement).appendChild(style);
        const x = window.scrollX, y = window.scrollY;
        // Reading the height makes the page lay itself out again without its scrollbar.
        const height = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0);
        return { height, viewport: window.innerHeight, x, y };
        """

    /// Scrolls to one screenful and waits for the page to draw it. Returns where the page really ended up.
    ///
    /// Sticky elements (a table's header row, a section title) are put back in their natural place for every
    /// strip, so each shows once, where it sits in the page, instead of following the scroll into every strip.
    /// Fixed elements have no place in the page, so after the first strip they're hidden.
    private static func scrollScript(to y: Double, hidesFixed: Bool) -> String {
        """
        for (const el of document.querySelectorAll('*')) {
          const position = getComputedStyle(el).position;
          if (position === 'sticky') el.setAttribute('data-browsa-capture-unstick', '');
          else if (\(hidesFixed) && position === 'fixed') el.setAttribute('data-browsa-capture-hide', '');
        }
        window.scrollTo(window.scrollX, \(y));
        // Two frames, so the scroll has been laid out and painted. The timer is for a page that isn't being
        // drawn (its window is hidden), where frames never come.
        await Promise.race([
          new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done))),
          new Promise(done => setTimeout(done, 400)),
        ]);
        return window.scrollY;
        """
    }

    /// Undoes everything `prepareScript` and `scrollScript` did, and scrolls back if it's known where to.
    private static func restoreScript(x: Double?, y: Double?) -> String {
        """
        document.getElementById('browsa-capture-style')?.remove();
        for (const name of ['data-browsa-capture-unstick', 'data-browsa-capture-hide']) {
          for (const el of document.querySelectorAll('[' + name + ']')) el.removeAttribute(name);
        }
        \(x.flatMap { x in y.map { "window.scrollTo(\(x), \($0));" } } ?? "")
        return true;
        """
    }
}
