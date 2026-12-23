import Foundation
import Observation

/// Why the layout is being asked about, which only changes the words and whether it can be put off.
public enum LayoutWelcomeOccasion: String, Identifiable, Sendable {
    /// The first thing a new person sees.
    case firstLaunch
    /// Someone who already uses Browsa, after the update that brought the choice.
    case newFeature
    /// Opened from Settings.
    case settings

    public var id: String { rawValue }
}

/// Who is asked how Browsa should use the iPhone Duo's screen, and when.
///
/// - **Someone new** is asked before anything else: the question is the first thing on screen.
/// - **Someone who already uses Browsa** is asked once, the next time they open it themselves. Not when a link
///   opened it, because then they're on their way to a page.
/// - Whoever leaves without answering is asked again. Nobody is asked twice after answering, or without a Duo.
@MainActor @Observable public final class LayoutWelcomeReveal {
    private static let seenKey = "duoLayoutWelcomeSeen"
    private static let newKey = "startedFresh"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var openedByLink = false
    @ObservationIgnored private var isInFront = true

    /// This is an iPhone Duo.
    public private(set) var isDuo = false
    /// The question is up in place of the browser.
    public private(set) var comesFirst = false
    /// Goes up each time Browsa is brought back to the front.
    public private(set) var visit = 0

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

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
    public func launched(hasSavedTabs: Bool, isDuo: Bool) {
        isReady = true
        self.isDuo = isDuo
        if defaults.object(forKey: Self.newKey) == nil { isNew = !hasSavedTabs }
        comesFirst = isDuo && isNew && !hasSeen
    }

    /// The system's vertical bar is only on a Duo, so this is one, even if it's a model we don't know.
    public func sawVerticalBar() { if !isDuo { isDuo = true } }

    public func openedLink() { openedByLink = true }

    public func wentToBackground() {
        isInFront = false
        openedByLink = false
        // Used on another iPhone, so no longer new if it's later restored to a Duo.
        if isReady, !isDuo { isNew = false }
    }

    public func cameToFront() {
        guard !isInFront else { return }
        isInFront = true
        visit += 1
    }

    /// What to ask over the browser now, if anything.
    public var due: LayoutWelcomeOccasion? {
        guard isReady, isDuo, isInFront, !hasSeen, !comesFirst, !openedByLink else { return nil }
        return isNew ? .firstLaunch : .newFeature
    }

    public func answered() {
        hasSeen = true
        comesFirst = false
    }
}
