import Extensibility

/// What other features let Chat look at, once you say yes. Each feature sets its own, so Chat works without it.
@MainActor
enum ChatSources {
    /// Calendar events up to so many days ahead. Nil while Meetings is off.
    static var calendar: (() -> ((Int) -> JSONValue)?)?
}
