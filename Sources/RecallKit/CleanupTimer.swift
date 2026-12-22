import Foundation

public struct CleanupTimer: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public var cleans: Bool
        var wasWaiting: Bool
    }

    static let checks: TimeInterval = 60 * 60
    static let checksWhileWaiting: TimeInterval = 60

    public private(set) var cleanups = RetentionSchedule()
    public private(set) var jump: DateJump?
    private var checks = RetentionSchedule(interval: CleanupTimer.checks)

    public init() {}

    public mutating func start(now: Date) -> Turn? {
        checks.interval = jump == nil ? Self.checks : Self.checksWhileWaiting
        let cleans = cleanups.isDue(now: now)
        guard cleans || checks.isDue(now: now) else { return nil }
        if cleans { cleanups.markRun(at: now) }
        checks.markRun(at: now)
        return Turn(cleans: cleans, wasWaiting: jump != nil)
    }

    public mutating func mayClean(_ turn: Turn, after found: DateJump?, now: Date) -> Bool {
        jump = found
        guard found == nil, turn.cleans || turn.wasWaiting else { return false }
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
