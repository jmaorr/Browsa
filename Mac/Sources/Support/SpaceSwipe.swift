import SwiftUI
import AppKit

/// Two-finger horizontal swipes in a marked area invoke its action.
///
/// A local scroll-wheel monitor, so vertical scrolling is untouched. The probe view marks where the
/// gesture belongs; swipes elsewhere (over the page) are left to the page.
struct SpaceSwipeArea: NSViewRepresentable {
    /// -1 for the previous item, +1 for the next.
    let onSwipe: @MainActor (Int) -> Void
    /// A strip at the screen's right edge owned by another gesture, left untouched.
    let excludedScreenRightEdge: CGFloat

    init(excludedScreenRightEdge: CGFloat = 0, onSwipe: @escaping @MainActor (Int) -> Void) {
        self.excludedScreenRightEdge = excludedScreenRightEdge
        self.onSwipe = onSwipe
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onSwipe = onSwipe
        v.excludedScreenRightEdge = excludedScreenRightEdge
        return v
    }

    func updateNSView(_ v: Probe, context: Context) {
        v.onSwipe = onSwipe
        v.excludedScreenRightEdge = excludedScreenRightEdge
    }

    final class Probe: NSView {
        var onSwipe: (@MainActor (Int) -> Void)?
        var excludedScreenRightEdge: CGFloat = 0
        private var monitor: Any?
        private var dx: CGFloat = 0
        private var dy: CGFloat = 0
        private var fired = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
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
            guard !fired, abs(dx) > 50, abs(dx) > abs(dy) * 2 else { return abs(dx) > abs(dy) * 2 && abs(dx) > 8 }
            fired = true
            // Fingers moving left bring in the space to the right.
            onSwipe?(dx < 0 ? 1 : -1)
            return true
        }
    }
}
