import Foundation

public struct CleanupTimer: Equatable, Sendable {
    static let checksWhileWaiting: TimeInterval = 60

    public private(set) var cleanups = RetentionSchedule()
    public private(set) var jump: DateJump?
    private var checks = RetentionSchedule(interval: CleanupTimer.checksWhileWaiting)

    public init() {}

    public mutating func start(now: Date) -> (starts: Bool, tidies: Bool) {
        let isDue = cleanups.isDue(now: now)
        guard isDue || jump != nil && checks.isDue(now: now) else { return (false, false) }
        if isDue { cleanups.markRun(at: now) }
        checks.markRun(at: now)
        return (true, isDue)
    }

    public mutating func mayClean(after found: DateJump?, now: Date) -> Bool {
        jump = found
        guard found == nil else { return false }
        cleanups.markRun(at: now)
        return true
    }

    public mutating func answered(_ accepted: Bool) {
        if accepted {
            jump = nil
            cleanups.runSoon()
        } else {
            checks.runSoon()
        }
    }

    public mutating func finished(_ report: RetentionReport, startedAt date: Date) {
        cleanups.finished(report, startedAt: date)
    }
}
