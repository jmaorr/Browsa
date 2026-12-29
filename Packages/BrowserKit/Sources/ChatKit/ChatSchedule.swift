import Foundation

/// When a scheduled task runs.
public enum ChatSchedule: Codable, Sendable, Equatable {
    case once(Date)
    case daily(hour: Int, minute: Int)
    /// Weekdays as Calendar counts them: 1 is Sunday.
    case weekly(days: Set<Int>, hour: Int, minute: Int)

    /// The first time after `date`, or nil when it won't run again.
    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once(let d): return d > date ? d : nil
        case .daily(let h, let m):
            return calendar.nextDate(after: date, matching: DateComponents(hour: h, minute: m, second: 0), matchingPolicy: .nextTime)
        case .weekly(let days, let h, let m):
            return days.compactMap {
                calendar.nextDate(after: date, matching: DateComponents(hour: h, minute: m, second: 0, weekday: $0), matchingPolicy: .nextTime)
            }.min()
        }
    }

    /// Whether a run is due. One that was missed (the Mac was asleep, Browsa wasn't open) runs once when it
    /// can, not once for each time missed.
    public func isDue(at now: Date, last: Date, calendar: Calendar = .current) -> Bool {
        next(after: last, calendar: calendar).map { $0 <= now } ?? false
    }
}
