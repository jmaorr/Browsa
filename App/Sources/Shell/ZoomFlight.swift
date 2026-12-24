import SwiftUI
import UIKit

/// The tab gallery's zoom: one picture of a page flying between the page and its card, like
/// Safari's. It's a plain image view, given its places in window coordinates, so SwiftUI's safe areas
/// and the system's bars can't nudge it, and it's the only thing that moves. It flies in a
/// `FlightDeck`, over the gallery and under the bar, whose buttons stay put through the zoom.
/// The spring is `Motion.zoom`'s, so SwiftUI changes made alongside stay in step.
@MainActor final class ZoomFlight {
    /// Where the picture flies.
    fileprivate(set) weak var deck: UIView?
    /// The picture, in a frame that cuts it to the shape it has at each moment.
    private var view: UIView?
    private var image: UIImageView?
    private var animator: UIViewPropertyAnimator?

    /// A tile or a row isn't a picture of the page, as a card is, so the picture turns into it on the way.
    enum Fade { case none, away, intoView }

    /// Counts pictures, so a late fade-out can't take away a newer picture.
    private(set) var generation = 0

    /// The corners of a page at full size. One that fills the screen has the screen's own, so what shrinks
    /// is the shape you were looking at, not a square-cornered picture cut out from behind the glass.
    func pageCornerRadius(for page: CGRect) -> CGFloat {
        guard let deck, let window = deck.window, page.insetBy(dx: -1, dy: -1).contains(window.bounds) else { return 0 }
        return deck.effectiveRadius(corner: .topLeft)
    }

    /// A full-resolution picture of `view` as it is on screen.
    static func snapshot(of view: UIView) -> UIImage? {
        guard view.window != nil, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
    }

    /// The page's own background in a picture of it: the colour at its left edge, halfway down,
    /// clear of headers and the status bar.
    static func edgeColor(of picture: UIImage) -> CGColor? {
        guard let cg = picture.cgImage, cg.width > 4, cg.height > 4,
              let strip = cg.cropping(to: CGRect(x: 1, y: cg.height / 2, width: 2, height: 2)) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return CGColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255, blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }

    /// `picture` filling `size`, from its top down. A card has the page's shape, so nothing is cut off. A
    /// tile or a row is far shallower, and keeps the top of the page.
    private static func fill(_ size: CGSize, with picture: CGSize) -> CGRect {
        guard picture.width > 0, picture.height > 0 else { return CGRect(origin: .zero, size: size) }
        let scale = max(size.width / picture.width, size.height / picture.height)
        let width = picture.width * scale
        return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: picture.height * scale)
    }

    /// Puts `picture` on the deck at `frame`, replacing any picture already there. One that will fade into
    /// view starts out unseen.
    func start(_ picture: UIImage, at frame: CGRect, cornerRadius: CGFloat, fade: Fade = .none) {
        land()
        guard let deck else { return }
        generation += 1
        let v = UIView()
        v.clipsToBounds = true
        v.alpha = fade == .intoView ? 0 : 1
        v.layer.cornerCurve = .continuous
        v.layer.cornerRadius = cornerRadius
        v.isUserInteractionEnabled = false
        v.frame = deck.convert(frame, from: nil)
        let i = UIImageView(image: picture)
        i.contentMode = .scaleToFill
        i.frame = Self.fill(v.bounds.size, with: picture.size)
        v.addSubview(i)
        deck.addSubview(v)
        view = v
        image = i
    }

    /// Flies the picture to `frame`. `alongside` runs at take-off, for SwiftUI changes that
    /// should move with it; `landed` runs once it's there.
    func fly(to frame: CGRect, cornerRadius: CGFloat, fade: Fade = .none, alongside: () -> Void,
             landed: @escaping () -> Void) {
        guard let v = view, let i = image, let deck else { alongside(); landed(); return }
        let place = deck.convert(frame, from: nil)
        let timing: UITimingCurveProvider = UIAccessibility.isReduceMotionEnabled
            ? UICubicTimingParameters(animationCurve: .easeInOut)
            : UISpringTimingParameters(mass: 1, stiffness: Motion.zoomStiffness, damping: Motion.zoomDamping, initialVelocity: .zero)
        let a = UIViewPropertyAnimator(duration: 0.2, timingParameters: timing)
        a.addAnimations {
            v.frame = place
            v.layer.cornerRadius = cornerRadius
            i.frame = Self.fill(place.size, with: i.image?.size ?? place.size)
        }
        a.addCompletion { [weak self] _ in
            self?.animator = nil
            landed()
        }
        animator = a
        alongside()
        a.startAnimation()
        switch fade {
        case .none: break
        // Once most of the way there, so what you see shrink is still the page.
        case .away: UIView.animate(withDuration: 0.14, delay: 0.08) { v.alpha = 0 }
        case .intoView: UIView.animate(withDuration: 0.1) { v.alpha = 1 }
        }
    }

    /// Fades the picture away, once what it stood in for is on screen underneath.
    func fadeOut(generation: Int) {
        guard generation == self.generation, let v = view else { return }
        view = nil
        image = nil
        UIView.animate(withDuration: 0.12, animations: { v.alpha = 0 }, completion: { _ in v.removeFromSuperview() })
    }

    /// Takes the picture away at once.
    func land() {
        animator?.stopAnimation(true)
        animator = nil
        view?.removeFromSuperview()
        view = nil
        image = nil
    }
}

/// The clear layer the flying picture is on. Touches go straight through it.
struct FlightDeck: UIViewRepresentable {
    let flight: ZoomFlight

    func makeUIView(context: Context) -> UIView {
        let deck = UIView()
        deck.isUserInteractionEnabled = false
        deck.isAccessibilityElement = false
        // Only read, for the corners of the screen or window it fills.
        deck.cornerConfiguration = .corners(radius: .containerConcentric())
        flight.deck = deck
        return deck
    }

    func updateUIView(_ deck: UIView, context: Context) { flight.deck = deck }
}

/// Waits for the next display frame, so a check can be repeated once per frame drawn rather than
/// after a guessed number of milliseconds.
@MainActor enum DisplayFrame {
    static func next() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let tick = OneTick(done)
            let link = CADisplayLink(target: tick, selector: #selector(OneTick.fire))
            tick.link = link
            link.add(to: .main, forMode: .common)
        }
    }

    private final class OneTick: NSObject {
        let done: CheckedContinuation<Void, Never>
        var link: CADisplayLink?
        init(_ done: CheckedContinuation<Void, Never>) { self.done = done }
        @objc func fire() {
            link?.invalidate()
            link = nil
            done.resume()
        }
    }
}
