import SwiftUI
import AppKit
import WebKit

/// Horizontal swipes in a marked area invoke its action: two fingers on the trackpad, or one on the screen.
///
/// A local scroll-wheel monitor, so vertical scrolling is untouched. The probe view marks where the
/// gesture belongs; swipes elsewhere (over the page) are left to the page.
struct SpaceSwipeArea: NSViewRepresentable {
    /// -1 for the previous item, +1 for the next.
    let onSwipe: @MainActor (Int) -> Void
    /// A strip at the screen's right edge owned by another gesture, left untouched.
    let excludedScreenRightEdge: CGFloat
    /// Off for the bars along the top of the window, where one finger moves the window, as in any title bar.
    let takesTouch: Bool

    init(excludedScreenRightEdge: CGFloat = 0, takesTouch: Bool = true, onSwipe: @escaping @MainActor (Int) -> Void) {
        self.excludedScreenRightEdge = excludedScreenRightEdge
        self.takesTouch = takesTouch
        self.onSwipe = onSwipe
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onSwipe = onSwipe
        v.excludedScreenRightEdge = excludedScreenRightEdge
        v.takesTouch = takesTouch
        return v
    }

    func updateNSView(_ v: Probe, context: Context) {
        v.onSwipe = onSwipe
        v.excludedScreenRightEdge = excludedScreenRightEdge
        v.takesTouch = takesTouch
    }

    final class Probe: NSView, TouchPanTarget {
        var onSwipe: (@MainActor (Int) -> Void)?
        var excludedScreenRightEdge: CGFloat = 0
        var takesTouch = true
        private var touchFired = false
        /// A swipe on the screen can also reach the window as scrolling. It's one swipe, so it switches once.
        private var touchSwitchedAt = Date.distantPast
        private var scrollSwitchedAt = Date.distantPast
        private static func isRecent(_ date: Date) -> Bool { Date.now.timeIntervalSince(date) < 0.5 }
        /// How far fingers go for a swipe.
        private static let threshold: CGFloat = 50
        private static let touchThreshold: CGFloat = 40
        private var monitor: Any?
        private var dx: CGFloat = 0
        private var dy: CGFloat = 0
        private var fired = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            TouchInput.shared.add(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        /// Returns true when the event was used for a space switch.
        ///
        /// One space per gesture: `fired` holds from the switch until the fingers next touch down.
        /// It used to reset when the fingers lifted, and the momentum events that follow a flick
        /// (no phase of their own) then added up to another switch, and another.
        private func handle(_ event: NSEvent) -> Bool {
            guard event.window === window, event.hasPreciseScrollingDeltas else { return false }
            // Every new gesture starts fresh, wherever it begins. This reset used to sit after the
            // sidebar check, so after a space switch `fired` stayed set until the next gesture over the
            // sidebar, and every page scroll's momentum in the meantime was swallowed: sticky scrolling.
            if event.phase == .began { dx = 0; dy = 0; fired = false }
            // The glide after the fingers lift: never a new switch. Swallowed if this gesture switched,
            // so the list doesn't scroll sideways with it.
            if !event.momentumPhase.isEmpty { return fired }
            let p = convert(event.locationInWindow, from: nil)
            guard bounds.contains(p) else { return false }
            if excludedScreenRightEdge > 0, let window, let screen = window.screen {
                let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
                let edge = ReadingDirection.isRightToLeft ? screenPoint.x - screen.frame.minX : screen.frame.maxX - screenPoint.x
                if edge <= excludedScreenRightEdge { return false }
            }
            dx += event.scrollingDeltaX * ReadingDirection.sign
            dy += event.scrollingDeltaY
            if event.phase == .ended || event.phase == .cancelled { dx = 0; dy = 0; return false }
            guard !fired, abs(dx) > Self.threshold, abs(dx) > abs(dy) * 2 else { return abs(dx) > abs(dy) * 2 && abs(dx) > 8 }
            fired = true
            guard !touchFired, !Self.isRecent(touchSwitchedAt) else { return true }
            scrollSwitchedAt = .now
            // Fingers moving left bring in the space to the right.
            onSwipe?(dx < 0 ? 1 : -1)
            return true
        }

        // MARK: Touch

        func touchPan(startingAt point: NSPoint) -> TouchPanKind? {
            // The strip along the top of the sidebar moves the window, as the bars do.
            guard takesTouch, let window, window.frame.height - point.y > 40,
                  bounds.contains(convert(point, from: nil)), !Self.hasOwnSideways(at: point, in: window) else { return nil }
            return .swipe
        }

        /// One switch each time a finger goes down, as with the trackpad.
        func touchPanMoved(by dx: CGFloat) {
            guard !touchFired, abs(dx) > Self.touchThreshold else { return }
            touchFired = true
            guard !Self.isRecent(scrollSwitchedAt) else { return }
            touchSwitchedAt = .now
            onSwipe?(dx * ReadingDirection.sign < 0 ? 1 : -1)
        }

        func touchPanEnded(cancelled: Bool) { touchFired = false }

        /// Something here is itself moved sideways: a slider, text being selected, a page, or a list that scrolls that way.
        private static func hasOwnSideways(at point: NSPoint, in window: NSWindow?) -> Bool {
            guard let content = window?.contentView else { return false }
            var view = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            while let v = view {
                if v is NSSlider || v is NSTextView || v is WKWebView { return true }
                if let scroll = v as? NSScrollView, let document = scroll.documentView,
                   document.frame.width > scroll.contentView.bounds.width + 1 { return true }
                view = v.superview
            }
            return false
        }
    }
}
