import SwiftUI
import AppKit

// Touch on a Mac with a touch display, or on an iPad used as one with Sidecar. macOS 27 and later; on macOS 26
// nothing here is ever attached, so nothing in the app changes.
//
// Fingers don't arrive as events: no event monitor, tracking area or hover ever hears of them, only gesture
// recognizers do. So each window has two, both for touch alone. One only watches, and tells the parts of the
// window that otherwise learn of a click from an event monitor. The other handles one-finger pans that belong to
// an area of the window rather than to a control: swiping between Spaces, the window's edges, and the dividers.

/// Whether the person is using their fingers, and what the fingers are doing.
@MainActor @Observable
final class TouchInput {
    static let shared = TouchInput()

    /// A finger resting this long picks a thing up. One that moves sooner is scrolling or swiping.
    nonisolated static let hold: TimeInterval = 0.3

    /// The last thing used was a finger, not the pointer. Controls that wait for the pointer to come over them have
    /// to show themselves some other way until it's back.
    private(set) var isActive = false

    /// A finger is on the window.
    @ObservationIgnored private(set) var isDown = false
    /// How many times the window has been touched, to tell one touch from the next.
    @ObservationIgnored private(set) var count = 0
    /// Told of every touch, with the window and the place in it.
    @ObservationIgnored var onTouch: ((NSWindow, NSPoint) -> Void)?

    @ObservationIgnored private var lastTouch = Date.distantPast
    @ObservationIgnored private var pointerMonitor: Any?
    @ObservationIgnored private let watchers = NSHashTable<NSView>.weakObjects()
    @ObservationIgnored private let panTargets = NSHashTable<NSView>.weakObjects()

    /// Including the first touch, which only counts for `isActive` once it's over.
    var isInUse: Bool { isDown || isActive }

    func add(_ watcher: any TouchWatcher) { watchers.add(watcher) }
    func add(_ target: any TouchPanTarget) { panTargets.add(target) }

    /// Listens for touches on a window. Safe to call again.
    static func watch(_ window: NSWindow) {
        guard #available(macOS 27, *), let content = window.contentView,
              !content.gestureRecognizers.contains(where: { $0 is TouchObserver }) else { return }
        content.addGestureRecognizer(TouchObserver())
        content.addGestureRecognizer(WindowTouchPan())
    }

    fileprivate func began(in window: NSWindow, at point: NSPoint) {
        isDown = true
        count += 1
        lastTouch = .now
        onTouch?(window, point)
        for case let watcher as any TouchWatcher in watchers.allObjects
        where watcher.window === window && !watcher.isHiddenOrHasHiddenAncestor {
            watcher.touchBegan(at: point)
        }
    }

    /// The fingers are off again. Only now do hidden controls show, so the touch that brings a close button out can't
    /// also press it.
    fileprivate func ended() {
        isDown = false
        lastTouch = .now
        guard !isActive else { return }
        withAnimation(Motion.snappy) { isActive = true }
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            let moved = event.deltaX != 0 || event.deltaY != 0
            MainActor.assumeIsolated { if moved { TouchInput.shared.pointerMoved() } }
            return event
        }
    }

    private func pointerMoved() {
        // Not a pointer put where the finger was.
        guard !isDown, Date.now.timeIntervalSince(lastTouch) > 0.3 else { return }
        if let pointerMonitor { NSEvent.removeMonitor(pointerMonitor) }
        pointerMonitor = nil
        withAnimation(Motion.snappy) { isActive = false }
    }

    /// What a finger put down at `point` could pan: the most particular of those that want it.
    fileprivate func panTarget(in window: NSWindow, at point: NSPoint) -> (target: any TouchPanTarget, kind: TouchPanKind)? {
        var best: (target: any TouchPanTarget, kind: TouchPanKind)?
        for case let target as any TouchPanTarget in panTargets.allObjects
        where target.window === window && !target.isHiddenOrHasHiddenAncestor {
            guard let kind = target.touchPan(startingAt: point) else { continue }
            if best == nil || kind.rawValue > best!.kind.rawValue { best = (target, kind) }
        }
        return best
    }

    #if SPIKE
    /// SpikeBrowsa: a touch that doesn't move, or one that pans by `dx`. Nothing can post a real one. It goes past
    /// the recognizers, straight to what they call.
    func spikeTouch(in window: NSWindow, at point: NSPoint, dx: CGFloat = 0) -> String {
        began(in: window, at: point)
        defer { ended() }
        guard dx != 0 else { return "touched" }
        guard let (target, kind) = panTarget(in: window, at: point) else { return "nothing to pan" }
        for step in 1...10 { target.touchPanMoved(by: dx * CGFloat(step) / 10) }
        target.touchPanEnded(cancelled: false)
        return "\(kind) \(type(of: target))"
    }
    #endif
}

/// A view that wants to know about touches anywhere in its window, as it does about clicks from an event monitor.
@MainActor protocol TouchWatcher: NSView {
    /// `point` is in the window's coordinates.
    func touchBegan(at point: NSPoint)
}

/// How a pan started by one finger is told apart from scrolling. Later ones win where areas overlap.
enum TouchPanKind: Int {
    /// Quick and sideways, over an area that has things to tap, hold and scroll.
    case swipe
    /// Sideways from an edge of the window.
    case edge
    /// Sideways on a divider.
    case divider
}

/// A view with an area that can be panned sideways with one finger.
@MainActor protocol TouchPanTarget: NSView {
    /// What a finger put down here would start, if anything. `point` is in the window's coordinates.
    func touchPan(startingAt point: NSPoint) -> TouchPanKind?
    /// How far the finger is from where it went down. Positive is to the right.
    func touchPanMoved(by dx: CGFloat)
    func touchPanEnded(cancelled: Bool)
}

/// Sees every touch in the window and takes none of them.
@available(macOS 27, *)
private final class TouchObserver: NSGestureRecognizer, NSGestureRecognizerDelegate {
    private var start: NSPoint?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = .direct
        delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks and the trackpad are none of its business, and one left undecided would hold up the window's other gestures.
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        event.type == .directTouch || (event.type == .gesture && event.allTouches().contains { $0.type == .direct })
    }

    override func canPrevent(_ other: NSGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: NSGestureRecognizer) -> Bool { false }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        guard let view, let window = view.window, let touch = event.touches(matching: .began, in: view).first else { return }
        let point = view.convert(touch.location(in: view), to: nil)
        if start == nil { start = point }
        TouchInput.shared.began(in: window, at: point)
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        guard let view, let start, let touch = event.touches(matching: .moved, in: view).first else { return }
        if abs(view.convert(touch.location(in: view), to: nil).y - start.y) > 6 { UserScroll.noteTouch() }
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        finishIfLifted(event)
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        finishIfLifted(event)
    }

    /// It never recognizes anything, so "failed" is how it says it's done.
    private func finishIfLifted(_ event: NSEvent) {
        guard let view, event.touches(matching: .touching, in: view).isEmpty else { return }
        state = .failed
    }

    /// However it finished, the system giving up on it included.
    override func reset() {
        super.reset()
        guard start != nil else { return }
        start = nil
        TouchInput.shared.ended()
    }
}

/// One-finger pans that belong to an area of the window (see `TouchPanTarget`).
@available(macOS 27, *)
private final class WindowTouchPan: NSPanGestureRecognizer, NSGestureRecognizerDelegate {
    private weak var panned: (any TouchPanTarget)?
    private var kind = TouchPanKind.swipe
    private var touchedAt = Date.distantPast
    private var giveUp: Task<Void, Never>?

    /// How long a finger can rest at an edge or on a divider before it's taken to be holding what's there. Shorter than
    /// `TouchInput.hold`, so a tab near the sidebar's edge can still be picked up.
    private static let patience: TimeInterval = 0.2

    init() {
        super.init(target: nil, action: nil)
        // Never the mouse or trackpad.
        buttonMask = 0
        allowedTouchTypes = .direct
        maximumNumberOfTouches = 1
        delegate = self
        target = self
        action = #selector(panChanged)
    }

    required init?(coder: NSCoder) { fatalError() }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldReceive touch: NSTouch) -> Bool {
        // A second finger doesn't change what the first one started.
        if panned != nil { return true }
        guard let view, let window = view.window,
              let found = TouchInput.shared.panTarget(in: window, at: view.convert(touch.location(in: view), to: nil)) else { return false }
        panned = found.target
        kind = found.kind
        touchedAt = .now
        // Everything else waits for this pan while it could still be one.
        if kind != .swipe {
            giveUp?.cancel()
            giveUp = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.patience))
                guard !Task.isCancelled, let self, state == .possible, panned != nil else { return }
                isEnabled = false
                isEnabled = true
            }
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        guard panned != nil else { return false }
        let moved = translation(in: view)
        switch kind {
        // A finger that rested first is picking something up.
        case .swipe: return abs(moved.x) > abs(moved.y) * 1.5 && Date.now.timeIntervalSince(touchedAt) < TouchInput.hold
        case .edge, .divider: return abs(moved.x) > abs(moved.y)
        }
    }

    /// Scrolling waits to see if this is a sideways pan, which is known as soon as the finger moves. At an edge or on
    /// a divider so does everything else, the page's own swipes included. In a swipe area only scrolling waits:
    /// holding a tab to pick it up has to be noticed while the finger is still.
    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldBeRequiredToFailBy other: NSGestureRecognizer) -> Bool {
        if other is TouchObserver { return false }
        guard kind == .swipe else { return true }
        let scroller = other.view as? NSScrollView ?? other.view?.enclosingScrollView
        return scroller?.scrollGestureForRelationships === other
    }

    @objc private func panChanged() {
        switch state {
        case .began, .changed: panned?.touchPanMoved(by: translation(in: view).x)
        case .ended: finish(cancelled: false)
        case .cancelled, .failed: finish(cancelled: true)
        default: break
        }
    }

    private func finish(cancelled: Bool) {
        panned?.touchPanEnded(cancelled: cancelled)
        panned = nil
    }

    override func reset() {
        super.reset()
        giveUp?.cancel()
        giveUp = nil
        panned = nil
        kind = .swipe
    }
}

// MARK: - Picking things up

/// Drags something: at once with the pointer, and with a finger once it has rested a moment, since a finger that moves
/// straight away is scrolling. Ends by calling `ended`, or `lost` when the system takes the drag away without a word.
struct PickUpGesture: ViewModifier {
    let coordinateSpace: String
    var isEnabled = true
    /// Where it was picked up, and where it is now.
    let changed: (_ start: CGPoint, _ now: CGPoint) -> Void
    let ended: () -> Void
    let lost: () -> Void
    @GestureState private var held = false
    /// A finger that rested has also moved. Until then it may be waiting for the menu.
    @State private var fingerMoved = false

    private static let distance: CGFloat = 4

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 27, *) {
                content
                    .gesture(drag(DragGesture(minimumDistance: Self.distance, coordinateSpace: .named(coordinateSpace),
                                              inputKinds: .all.subtracting(.directTouch))), isEnabled: isEnabled)
                    .gesture(holdThenDrag, isEnabled: isEnabled)
            } else {
                content
                    .gesture(drag(DragGesture(minimumDistance: Self.distance, coordinateSpace: .named(coordinateSpace))), isEnabled: isEnabled)
            }
        }
        .onChange(of: held) { _, now in
            guard !now else { return }
            fingerMoved = false
            lost()
        }
    }

    private func drag(_ gesture: DragGesture) -> some Gesture {
        gesture
            .updating($held) { _, held, _ in held = true }
            .onChanged { changed($0.startLocation, $0.location) }
            .onEnded { _ in ended() }
    }

    @available(macOS 27, *)
    private var holdThenDrag: some Gesture {
        LongPressGesture(minimumDuration: TouchInput.hold, maximumDistance: 10, inputKinds: .directTouch)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpace), inputKinds: .directTouch))
            .updating($held) { value, held, _ in
                if case .second(true, _) = value { held = true }
            }
            .onChanged { value in
                guard case .second(true, let drag?) = value else { return }
                if !fingerMoved {
                    guard hypot(drag.translation.width, drag.translation.height) >= Self.distance else { return }
                    fingerMoved = true
                }
                changed(drag.startLocation, drag.location)
            }
            .onEnded { _ in if fingerMoved { ended() } }
    }
}

// MARK: - Targets

/// A button's area reaches past what's drawn while fingers are in use. The button looks the same and takes the same room,
/// and the pointer still has to be on it.
///
/// It takes two halves because SwiftUI looks for a press only inside a button's own frame: the label grows, and the
/// button gives the room back.
private struct TouchPadding: ViewModifier {
    let x: CGFloat
    let y: CGFloat
    let isLabel: Bool

    func body(content: Content) -> some View {
        let sign: CGFloat = TouchInput.shared.isActive ? (isLabel ? 1 : -1) : 0
        let grown = content.padding(.horizontal, x * sign).padding(.vertical, y * sign)
        if isLabel { grown.contentShape(.rect) } else { grown }
    }
}

extension View {
    /// Goes on a button's label: how far past each side a finger can land. The button needs `touchRoom` with the same.
    func touchTarget(x: CGFloat, y: CGFloat) -> some View { modifier(TouchPadding(x: x, y: y, isLabel: true)) }
    /// Goes on the button whose label has `touchTarget`, so nothing around it moves.
    func touchRoom(x: CGFloat, y: CGFloat) -> some View { modifier(TouchPadding(x: x, y: y, isLabel: false)) }
}
