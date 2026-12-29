import Foundation
import CoreGraphics

/// The arithmetic behind page captures (View › Capture), kept apart from WebKit and the views so it can be tested:
/// how a long page is cut into screenfuls, how a dragged selection becomes a rectangle, and what the file is called.
public enum CaptureGeometry {
    /// The tallest picture a full-page capture makes, in pixels. A longer page is cut off here and the person is told.
    /// Past this a picture is slow to draw and too big for some apps to open.
    public static let maxFullPagePixelHeight = 20_000

    /// A drag shorter than this on either side (in points) is taken as a slip of the hand, not a selection.
    public static let minimumSelectionSide: CGFloat = 6

    // MARK: Full page

    /// One screenful of a full-page capture.
    public struct Tile: Equatable, Sendable {
        /// How far down the page to scroll before taking this picture.
        public var scrollY: CGFloat
        /// The strip of the visible page to keep: its top edge, measured from the top of what's showing.
        /// Zero except on the last tile, where the page can't scroll a whole screen further.
        public var cropY: CGFloat
        /// The strip's height.
        public var height: CGFloat
        /// Where the strip goes in the finished picture, measured from its top.
        public var destinationY: CGFloat

        public init(scrollY: CGFloat, cropY: CGFloat, height: CGFloat, destinationY: CGFloat) {
            self.scrollY = scrollY
            self.cropY = cropY
            self.height = height
            self.destinationY = destinationY
        }
    }

    /// The screenfuls that make up one long picture of a page.
    public struct TilePlan: Equatable, Sendable {
        public var tiles: [Tile]
        /// The finished picture's height, in the same units as the page's height.
        public var totalHeight: CGFloat
        /// True when the page was longer than the cap allows and the picture stops short of its end.
        public var isTruncated: Bool
    }

    /// Cuts a page into screenfuls from the top down. Heights are in the page's own units (CSS pixels);
    /// `pixelsPerUnit` turns them into pixels of the finished picture, and `maxPixelHeight` caps it.
    /// The last screenful usually can't scroll a full screen further, so it scrolls as far as the page
    /// goes and keeps only the strip that hasn't been captured yet.
    public static func tilePlan(contentHeight: CGFloat, viewportHeight: CGFloat, pixelsPerUnit: CGFloat,
                                maxPixelHeight: Int = maxFullPagePixelHeight) -> TilePlan {
        guard viewportHeight >= 1, contentHeight > 0, pixelsPerUnit > 0, maxPixelHeight > 0 else {
            return TilePlan(tiles: [], totalHeight: 0, isTruncated: false)
        }
        // A page shorter than the window still fills it.
        let pageHeight = max(contentHeight, viewportHeight)
        return tilePlan(from: 0, to: pageHeight, pageHeight: pageHeight, viewportHeight: viewportHeight,
                        pixelsPerUnit: pixelsPerUnit, maxPixelHeight: maxPixelHeight)
    }

    /// The same for one stretch of a page, `top` to `bottom`: only the screenfuls that show it. The picture starts
    /// at `top`, so `destinationY` counts from there.
    public static func tilePlan(from top: CGFloat, to bottom: CGFloat, pageHeight: CGFloat, viewportHeight: CGFloat,
                                pixelsPerUnit: CGFloat, maxPixelHeight: Int = maxFullPagePixelHeight) -> TilePlan {
        let pageHeight = max(pageHeight, viewportHeight)
        let top = min(max(top, 0), pageHeight), wanted = min(bottom, pageHeight) - top
        guard viewportHeight >= 1, wanted > 0, pixelsPerUnit > 0, maxPixelHeight > 0 else {
            return TilePlan(tiles: [], totalHeight: 0, isTruncated: false)
        }
        let cap = (CGFloat(maxPixelHeight) / pixelsPerUnit).rounded(.down)
        let total = min(wanted, max(cap, 1))
        let furthestScroll = pageHeight - viewportHeight
        var tiles: [Tile] = []
        var y: CGFloat = 0
        while y < total {
            let scroll = min(top + y, furthestScroll)
            let height = min(viewportHeight, total - y)
            tiles.append(Tile(scrollY: scroll, cropY: top + y - scroll, height: height, destinationY: y))
            y += height
        }
        return TilePlan(tiles: tiles, totalHeight: total, isTruncated: total < wanted)
    }

    // MARK: Selections

    /// The rectangle between where a drag started and where it is now, whichever way it was dragged,
    /// kept inside `bounds`. Nil when it's too small to be meant (`minimumSelectionSide`).
    public static func selection(from start: CGPoint, to end: CGPoint, in bounds: CGRect,
                                 minimumSide: CGFloat = minimumSelectionSide) -> CGRect? {
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
            .intersection(bounds)
        guard !rect.isNull, rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
        return rect
    }

    /// A rectangle in points as whole pixels at `scale` (2 on a Retina display). Edges are rounded
    /// outwards to the nearest pixel, so nothing that was inside the rectangle is lost.
    public static func pixelRect(_ rect: CGRect, scale: CGFloat) -> CGRect {
        let minX = (rect.minX * scale).rounded(.down), minY = (rect.minY * scale).rounded(.down)
        let maxX = (rect.maxX * scale).rounded(.up), maxY = (rect.maxY * scale).rounded(.up)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// How many picture pixels one "point" of markup is. Line widths and text sizes are multiplied by this,
    /// so an arrow looks the same weight on a Retina capture as on a plain one, and stays visible on a very
    /// wide picture that's shown shrunk to fit.
    public static func markupUnit(pixelWidth: Int, scale: CGFloat) -> CGFloat {
        max(1, scale, CGFloat(pixelWidth) / 1000)
    }

    // MARK: File names

    /// "Browsa Screenshot 2026-12-03 at 14.05.09.png", or with " 2", " 3"… before the extension when
    /// `isTaken` says that name is in use.
    public static func filename(at date: Date, fileExtension: String, timeZone: TimeZone = .current,
                                isTaken: (String) -> Bool = { _ in false }) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
        let stamp = "\(c.year ?? 0)-\(two(c.month))-\(two(c.day)) at \(two(c.hour)).\(two(c.minute)).\(two(c.second))"
        var name = "Browsa Screenshot \(stamp).\(fileExtension)"
        var n = 2
        while isTaken(name) {
            name = "Browsa Screenshot \(stamp) \(n).\(fileExtension)"
            n += 1
        }
        return name
    }
}
