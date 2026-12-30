import SwiftUI
import AppKit

/// Two-finger horizontal swipes at the screen's right edge open and close the right-hand panel
/// (Downloads, Notes, …): fingers moving left pull it open, fingers moving right push it shut.
///
/// The zone is only the last `edgeZone` points of the screen and below the window's top bars, so
/// swipes anywhere else keep their meaning — back/forward, space switching, page scrolling. The
/// monitor observes scroll-wheel events without consuming them unless a swipe is under way, the
/// same pattern as the space swipe in `SpaceSwipe.swift`.
///
/// On a touch display one finger does it, from the edges of the window rather than the screen, whose own edge is
/// macOS's. From the right it opens the panel. From the left it brings out a hidden sidebar, which has no other way
/// out without a pointer to push against that edge.
struct PanelEdgeSwipe: NSViewRepresentable {
    @Environment(Browser.self) private var browser

    /// How close to the screen's right edge the pointer must be, in points.
    static let edgeZone: CGFloat = 30
    /// The accumulated horizontal travel that counts as a swipe, in points.
    static let threshold: CGFloat = 50

    func makeNSView(context: Context) -> Probe {
        // Set the browser here as well as in update: updateNSView isn't guaranteed to run before
        // the first events arrive, and the probe ignores everything while its browser is nil.
        let probe = Probe()
        probe.browser = browser
        return probe
    }
    func updateNSView(_ probe: Probe, context: Context) { probe.browser = browser }

    final class Probe: NSView, TouchPanTarget, TouchWatcher {
        var browser: Browser?
        private var monitor: Any?
        private var dx: CGFloat = 0
        private var dy: CGFloat = 0
        private var fired = false
        private var lastEventAt: Date = .distantPast
        /// The side a finger started from, until the swipe has done its work.
        private var touchSide: Side?
        private enum Side { case leading, trailing }
        /// Narrower than the panel's: a page's own swipe back often starts near this edge.
        private static let sidebarEdge: CGFloat = 20

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            TouchInput.shared.add(self as any TouchPanTarget)
            TouchInput.shared.add(self as any TouchWatcher)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) ?? false } ? nil : event
            }
        }

        /// Returns true when the event belonged to the edge swipe and was consumed.
        private func handle(_ event: NSEvent) -> Bool {
            guard event.window === window, event.hasPreciseScrollingDeltas, let browser,
                  let window else { return false }
            // Every new gesture starts fresh: on the fingers' touchdown, and after a pause in the
            // events (a missed .began must not leave the latch stuck and swallow the next swipe).
            if event.phase == .began || Date().timeIntervalSince(lastEventAt) > 0.5 {
                dx = 0; dy = 0; fired = false
            }
            lastEventAt = .now
            // The glide after the fingers lift is never a new swipe.
            if !event.momentumPhase.isEmpty { return false }
            let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
            guard let screen = window.screen else { return false }
            // Only at the screen's right edge, and below the window's top bars, which keep their
            // own sideways swipe (space switching).
            guard (ReadingDirection.isRightToLeft ? screenPoint.x - screen.frame.minX : screen.frame.maxX - screenPoint.x) <= PanelEdgeSwipe.edgeZone,
                  window.frame.maxY - screenPoint.y > 50 else { return false }
            dx += event.scrollingDeltaX * ReadingDirection.sign
            dy += event.scrollingDeltaY
            if event.phase == .ended || event.phase == .cancelled { dx = 0; dy = 0; return false }
            let horizontal = abs(dx) > abs(dy) * 2
            guard !fired, horizontal, abs(dx) > PanelEdgeSwipe.threshold else {
                // A horizontal drag in the zone is the swipe forming: keep it from scrolling the
                // page sideways while it builds.
                return horizontal && abs(dx) > 8
            }
            fired = true
            // Fingers moving left read as a negative delta here, as in the space swipe: left pulls
            // the panel open, right pushes it shut.
            if dx < 0 {
                if browser.panel == nil { browser.togglePanel() }
            } else if browser.panel != nil {
                browser.togglePanel()
            }
            return true
        }

        // MARK: Touch

        func touchPan(startingAt point: NSPoint) -> TouchPanKind? {
            touchSide = nil
            guard let browser, let window, window.frame.height - point.y > 50 else { return nil }
            let x = ReadingDirection.x(point.x, in: window.frame.width)
            if browser.panel == nil, window.frame.width - x <= PanelEdgeSwipe.edgeZone { touchSide = .trailing }
            if x <= Self.sidebarEdge, !browser.isSidebarDocked, !browser.displayedShowsTopTabBar, !browser.isSidebarPeeking { touchSide = .leading }
            return touchSide == nil ? nil : .edge
        }

        func touchPanMoved(by dx: CGFloat) {
            let inwards = dx * ReadingDirection.sign * (touchSide == .leading ? 1 : -1)
            guard let browser, let side = touchSide, inwards > PanelEdgeSwipe.threshold else { return }
            touchSide = nil
            switch side {
            case .trailing:
                if browser.panel == nil { browser.togglePanel() }
            case .leading:
                browser.isSidebarOutByTouch = true
                withAnimation(Motion.peek) { browser.isSidebarPeeking = true }
            }
        }

        func touchPanEnded(cancelled: Bool) { touchSide = nil }

        func touchBegan(at point: NSPoint) {
            guard let browser, browser.isSidebarOutByTouch, let window,
                  ReadingDirection.x(point.x, in: window.frame.width) > browser.effectiveSidebarWidth + 12 else { return }
            browser.isSidebarOutByTouch = false
            withAnimation(Motion.peek) { browser.isSidebarPeeking = false }
        }
    }
}
