import Foundation
import Observation

/// Who is asked how Browsa should use the iPhone Duo's screen, and when.
///
/// - **Someone new** is asked before anything else: the question is the first thing on screen.
/// - **Someone who already uses Browsa** is asked once, the next time they open it themselves. Not when a link
///   opened it, because then they're on their way to a page.
/// - Whoever leaves without answering is asked again. Nobody is asked twice after answering, or without a Duo.
@MainActor @Observable final class LayoutWelcomeReveal {
    private static let seenKey = "trial.hasSeenWelcome"
    private static let newKey = "trial.startedFresh"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var isDuo = false
    @ObservationIgnored private var openedByLink = false
    @ObservationIgnored private var isInFront = true
    /// Replaying the new person's welcome, which only makes sense from a fresh launch.
    @ObservationIgnored private var waitsForLaunch = false

    /// The question is up in place of the browser.
    private(set) var comesFirst = false
    /// Goes up each time Browsa is brought back to the front.
    private(set) var visit = 0

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private var hasSeen: Bool {
        get { defaults.bool(forKey: Self.seenKey) }
        set { defaults.set(newValue, forKey: Self.seenKey) }
    }
    /// Hasn't used Browsa before, as far as this device knows.
    private var isNew: Bool {
        get { defaults.bool(forKey: Self.newKey) }
        set { defaults.set(newValue, forKey: Self.newKey) }
    }

    /// At launch, before anything is saved. The answer is kept from the first time, so someone new who leaves
    /// before choosing is still welcomed as new.
    func launched(hasSavedTabs: Bool, isDuo: Bool) {
        isReady = true
        self.isDuo = isDuo
        if defaults.object(forKey: Self.newKey) == nil { isNew = !hasSavedTabs }
        comesFirst = isDuo && isNew && !hasSeen
    }

    /// The system's vertical bar is only on a Duo, so this is one, even if it's a model we don't know.
    func sawVerticalBar() { isDuo = true }

    func openedLink() { openedByLink = true }

    func wentToBackground() {
        isInFront = false
        openedByLink = false
        // Used on another iPhone, so no longer new if it's later restored to a Duo.
        if isReady, !isDuo { isNew = false }
    }

    func cameToFront() {
        guard !isInFront else { return }
        isInFront = true
        visit += 1
    }

    /// What to ask over the browser now, if anything.
    var due: LayoutWelcomeOccasion? {
        guard isReady, isDuo, isInFront, !hasSeen, !comesFirst, !openedByLink, !waitsForLaunch else { return nil }
        return isNew ? .firstLaunch : .newFeature
    }

    func answered() {
        hasSeen = true
        comesFirst = false
    }

    /// For the trial: asks again as if for the first time.
    func replay(asNew: Bool) {
        hasSeen = false
        isNew = asNew
        waitsForLaunch = asNew
    }
}
