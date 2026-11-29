import Foundation

/// Decides when the app runs `RetentionJob` again: at launch, then once
/// every `interval`.
///
/// It compares wall clock times instead of counting timer ticks. After the
/// Mac sleeps for two days, the next check finds the job due once, runs it
/// once, and is not due again for another `interval`. Ticks that were missed
/// during sleep never pile up into a burst.
public struct RetentionSchedule: Equatable, Sendable {
    /// Six hours: often enough that nothing stays much past its day, and
    /// rare enough that the job costs nothing you would notice.
    public static let standardInterval: TimeInterval = 6 * 60 * 60

    public var interval: TimeInterval
    public private(set) var lastRun: Date?

    public init(interval: TimeInterval = RetentionSchedule.standardInterval) {
        self.interval = interval
    }

    /// True at launch, once `interval` has passed since the last run, and
    /// when the clock moved backwards past the last run.
    public func isDue(now: Date) -> Bool {
        guard let lastRun else { return true }
        return now < lastRun || now.timeIntervalSince(lastRun) >= interval
    }

    public mutating func markRun(at date: Date) {
        lastRun = date
    }
}
