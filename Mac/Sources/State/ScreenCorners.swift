import AppKit
import Observation

/// Which of a window's bottom corners sit in the bottom corners of a built-in PROLED screen, whose glass is
/// rounder there. The page card beside such a corner takes a larger radius (`PageCard.screenRadius`).
///
/// It's looked at only when a window has stopped moving or resizing, changes screen, zooms, or goes in or out of
/// full screen, and says so only when the answer changes. On any other Mac nothing is watched at all.
@MainActor @Observable
final class ScreenCorners {
    private(set) var left = false
    private(set) var right = false

    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var isWaiting = false

    func follow(_ window: NSWindow) {
        guard PROLEDDisplay.hasPROLEDHardware, self.window !== window else { return }
        stop()
        self.window = window
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, from object: Any?, _ then: @escaping @MainActor (ScreenCorners) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { then(self) } }
            })
        }
        for name in [NSWindow.didEndLiveResizeNotification, NSWindow.didChangeScreenNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            on(name, from: window) { $0.check() }
        }
        on(NSApplication.didChangeScreenParametersNotification, from: nil) { $0.check() }
        // These two also arrive all the way through a drag or a zoom, and AppKit doesn't say when a move has ended.
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            on(name, from: window) { $0.checkOnceStill() }
        }
        // Not at once: this is called while SwiftUI is updating the window.
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.check() } }
    }

    private func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }

    isolated deinit { stop() }

    /// One check after the last of a run of moves. While the mouse button is down the window may still be going.
    private func checkOnceStill() {
        guard !isWaiting else { return }
        isWaiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isWaiting = false
                if NSEvent.pressedMouseButtons & 1 != 0 { self.checkOnceStill() } else { self.check() }
            }
        }
    }

    private func check() {
        var now = (left: false, right: false)
        if let window, let screen = window.screen, PROLEDDisplay.isPROLED(screen) {
            now = Self.corners(of: window.frame, on: screen.frame)
        }
        if left != now.left { left = now.left }
        if right != now.right { right = now.right }
    }

    /// Within the page card's usual inset counts as in the corner.
    nonisolated static func corners(of window: CGRect, on screen: CGRect, within inset: CGFloat = PageCard.inset) -> (left: Bool, right: Bool) {
        guard abs(window.minY - screen.minY) <= inset else { return (false, false) }
        return (abs(window.minX - screen.minX) <= inset, abs(window.maxX - screen.maxX) <= inset)
    }
}

extension Browser {
    /// A card's corners. Only one in a corner of the window can be in a corner of the screen: with the sidebar
    /// docked, the page's leading corner isn't.
    func cardRadii(atLeadingEdge leading: Bool, atTrailingEdge trailing: Bool) -> PageCardRadii {
        var radii = PageCardRadii.flat(PageCard.radius)
        guard proledBottomCorners else { return radii }
        let rtl = ReadingDirection.isRightToLeft
        if leading, rtl ? screenCorners.right : screenCorners.left { radii.bottomLeading = PageCard.screenRadius }
        if trailing, rtl ? screenCorners.left : screenCorners.right { radii.bottomTrailing = PageCard.screenRadius }
        return radii
    }

    /// The corners of a page in the page column, or of one pane of a split.
    func pageRadii(isFirst: Bool = true, isLast: Bool = true) -> PageCardRadii {
        let docked = isSidebarDocked && !displayedShowsTopTabBar
        return cardRadii(atLeadingEdge: isFirst && !docked, atTrailingEdge: isLast && panel == nil)
    }
}
