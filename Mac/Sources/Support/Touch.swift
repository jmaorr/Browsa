import SwiftUI
import AppKit

// Touch on a Mac with a touch display, or on an iPad used as one with Sidecar. macOS 27 and later; on macOS 26
// nothing here is ever attached, so nothing in the app changes.
//
// Fingers don't arrive as events: no event monitor, tracking area or hover ever hears of them, only gesture
// recognizers do. So each window has two, both for touch alone. One only watches: it tells the parts of the window
// that otherwise learn of a click from an event monitor, and spots swipes between Spaces, which nothing under the
// finger can then take away. The other handles one-finger pans from the window's edges and on the dividers.

#if DEBUG
/// What fingers did since launch, for working out why a gesture missed: `touch.log` in the app's caches. Test builds only.
private let touchLog: FileHandle? = {
    guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
        .appending(path: Bundle.main.bundleIdentifier ?? "Browsa") else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "touch.log")
    try? Data().write(to: file)
    return try? FileHandle(forWritingTo: file)
}()
#endif

private func trace(_ line: @autoclosure () -> String) {
    #if DEBUG
    let time = Date.now.formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
    try? touchLog?.write(contentsOf: Data("\(time) \(line())\n".utf8))
    #endif
}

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
    /// How far the pointer has gone since it last stood still.
    @ObservationIgnored private var pointerTravel: (from: Date, last: Date, steps: Int, distance: CGFloat)?
    @ObservationIgnored private var swipe: Swipe?
    /// A finger rested on something and picked it up, so where it goes next is no swipe.
    @ObservationIgnored fileprivate var isHolding = false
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
        isHolding = false
        swipe = nil
        if let found = panTarget(in: window, at: point) {
            trace("down \(Int(point.x)),\(Int(point.y)) \(found.kind)")
            if found.kind == .swipe { swipe = Swipe(target: found.target, start: point) }
        } else {
            trace("down \(Int(point.x)),\(Int(point.y)) nothing to pan")
        }
        onTouch?(window, point)
        for case let watcher as any TouchWatcher in watchers.allObjects
        where watcher.window === window && !watcher.isHiddenOrHasHiddenAncestor {
            watcher.touchBegan(at: point)
        }
    }

    /// Which touch last swiped, or turned out to be something else. Two things watch for swipes and only one may act.
    @ObservationIgnored private var settledTouch = 0
    @ObservationIgnored private(set) var swipedAt = Date.distantPast

    /// Whether this touch may swipe. Once a touch.
    func takeSwipe() -> Bool {
        guard settledTouch != count, !isHolding else { return false }
        settledTouch = count
        swipedAt = .now
        return true
    }

    /// Scrolling just swiped, which may have been this touch passed on by the system.
    func scrollSwiped() { settledTouch = count }

    /// The first finger is at `point`. A swipe is judged over all of its way, so it can start slowly or at a slant.
    fileprivate func moved(to point: NSPoint) {
        guard let swipe, !swipe.isOver else { return }
        let dx = point.x - swipe.start.x, dy = point.y - swipe.start.y
        if isHolding {
            swipe.isOver = true
            settledTouch = count
            trace("no swipe: picked something up")
        } else if abs(dy) > Swipe.drift, abs(dy) > abs(dx) {
            swipe.isOver = true
            settledTouch = count
            trace("no swipe: up or down \(Int(dx)),\(Int(dy))")
        } else if abs(dx) > abs(dy) * 1.5 {
            if abs(dx) > Swipe.drift { trace("swipe \(Int(dx)),\(Int(dy))") }
            swipe.target?.touchPanMoved(by: dx)
        }
    }

    /// The fingers are off again. Only now do hidden controls show, so the touch that brings a close button out can't
    /// also press it.
    fileprivate func ended() {
        isDown = false
        lastTouch = .now
        pointerTravel = nil
        isHolding = false
        swipe?.target?.touchPanEnded(cancelled: false)
        swipe = nil
        trace("up")
        guard !isActive else { return }
        withAnimation(Motion.snappy) { isActive = true }
        pointerMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { event in
            let distance = hypot(event.deltaX, event.deltaY)
            MainActor.assumeIsolated { TouchInput.shared.pointerMoved(by: distance) }
            return event
        }
    }

    /// The system moves the pointer about after a touch too, in a jump or a twitch. A hand on the mouse or trackpad
    /// moves it a little at a time, for a while.
    private func pointerMoved(by distance: CGFloat) {
        let now = Date.now
        guard distance > 0, !isDown, now.timeIntervalSince(lastTouch) > 0.5 else { return }
        guard distance < 80 else {
            trace("pointer jumped \(Int(distance))")
            pointerTravel = nil
            return
        }
        var travel = pointerTravel ?? (now, now, 0, 0)
        if now.timeIntervalSince(travel.last) > 0.25 { travel = (now, now, 0, 0) }
        travel.last = now
        travel.steps += 1
        travel.distance += distance
        pointerTravel = travel
        guard travel.steps >= 4, travel.distance > 20, now.timeIntervalSince(travel.from) > 0.05 else { return }
        trace("pointer took over: \(travel.steps) steps, \(Int(travel.distance)) points")
        pointerTravel = nil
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
    func spikeTouch(in window: NSWindow, at point: NSPoint, dx: CGFloat = 0, dy: CGFloat = 0) -> String {
        began(in: window, at: point)
        defer { ended() }
        guard dx != 0 else { return "touched" }
        guard let (target, kind) = panTarget(in: window, at: point) else { return "nothing to pan" }
        if kind == .swipe {
            for step in 1...10 { moved(to: NSPoint(x: point.x + dx * CGFloat(step) / 10, y: point.y + dy * CGFloat(step) / 10)) }
            return "\(kind) \(type(of: target))"
        }
        for step in 1...10 { target.touchPanMoved(by: dx * CGFloat(step) / 10) }
        target.touchPanEnded(cancelled: false)
        return "\(kind) \(type(of: target))"
    }
    #endif
}

/// A touch that may turn out to be a swipe.
@MainActor private final class Swipe {
    /// How far a finger wanders before its direction means something.
    static let drift: CGFloat = 24

    weak var target: (any TouchPanTarget)?
    let start: NSPoint
    /// It turned out to be something else.
    var isOver = false

    init(target: any TouchPanTarget, start: NSPoint) {
        self.target = target
        self.start = start
    }
}

/// A view that wants to know about touches anywhere in its window, as it does about clicks from an event monitor.
@MainActor protocol TouchWatcher: NSView {
    /// `point` is in the window's coordinates.
    func touchBegan(at point: NSPoint)
}

/// How a pan started by one finger is told apart from scrolling. Later ones win where areas overlap.
enum TouchPanKind: Int {
    /// Sideways, over an area that has things to tap, hold and scroll.
    case swipe
    /// Sideways from an edge of the window.
    case edge
    /// Sideways on a divider.
    case divider
}

/// A view with an area that can be panned sideways with a finger.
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
    /// The finger that went down first.
    private var finger: (any NSCopying & NSObjectProtocol)?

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
        // More fingers are part of the same touch.
        guard start == nil else { return }
        start = point
        finger = touch.identity
        TouchInput.shared.began(in: window, at: point)
    }

    override func touchesMoved(with event: NSEvent) {
        super.touchesMoved(with: event)
        guard let view, let start,
              let touch = event.touches(matching: .moved, in: view).first(where: { $0.identity.isEqual(finger) }) else { return }
        let point = view.convert(touch.location(in: view), to: nil)
        if abs(point.y - start.y) > 6 { UserScroll.noteTouch() }
        TouchInput.shared.moved(to: point)
    }

    override func touchesEnded(with event: NSEvent) {
        super.touchesEnded(with: event)
        finishIfLifted(event)
    }

    override func touchesCancelled(with event: NSEvent) {
        super.touchesCancelled(with: event)
        trace("taken away by \(rivals)")
        finishIfLifted(event)
    }

    /// The gestures under the finger that have started, for the notes.
    private var rivals: String {
        guard let content = view, let start else { return "?" }
        var under = content.hitTest(content.superview?.convert(start, from: nil) ?? start)
        var names: [String] = []
        while let v = under {
            names += v.gestureRecognizers.filter { $0 !== self && $0.state != .possible }
                .map { "\(type(of: $0)) \($0.name ?? "") state \($0.state.rawValue)" }
            under = v.superview
        }
        return names.isEmpty ? "nothing we can see" : names.joined(separator: ", ")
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
        finger = nil
        TouchInput.shared.ended()
    }
}

/// One-finger pans from the window's edges and on its dividers (see `TouchPanTarget`). Over a swipe area it only keeps
/// the list from scrolling under a sideways finger; the swipe itself is `TouchInput.moved(to:)`.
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
        case .swipe: return abs(moved.x) > abs(moved.y) * 1.5 && !TouchInput.shared.isHolding && Date.now.timeIntervalSince(touchedAt) < TouchInput.hold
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
        if state == .began { trace("pan took it: \(kind)") }
        guard kind != .swipe else { return }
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
            if now, TouchInput.shared.isDown { TouchInput.shared.isHolding = true }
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

// MARK: - Swiping

extension View {
    /// Goes with `SpaceSwipeArea`, for the empty space in it. A finger on something with gestures of its own is followed
    /// all the way, but on empty space the system soon takes the finger to scroll or press with, and the watching
    /// recognizer hears no more. A gesture here keeps it. `swiped` gets -1 for the previous item, +1 for the next.
    @ViewBuilder func touchSwipe(_ swiped: @escaping (Int) -> Void) -> some View {
        if #available(macOS 27, *) {
            contentShape(.rect)
                .simultaneousGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global, inputKinds: .directTouch)
                    .onChanged { value in
                        let dx = value.translation.width * ReadingDirection.sign, dy = value.translation.height
                        // The strip along the top moves the window.
                        guard value.startLocation.y > SpaceSwipeArea.titleStrip,
                              abs(dx) > SpaceSwipeArea.touchThreshold, abs(dx) > abs(dy) * 1.5, TouchInput.shared.takeSwipe() else { return }
                        trace("swipe by the area's own gesture \(Int(dx)),\(Int(dy))")
                        swiped(dx < 0 ? 1 : -1)
                    })
        } else {
            self
        }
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
