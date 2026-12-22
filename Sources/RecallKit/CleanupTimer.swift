import Foundation

public struct CleanupTimer: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public var cleans: Bool
        var wasWaiting: Bool
    }

    static let secondCheck: TimeInterval = 10 * 60
    static let checks: TimeInterval = 60 * 60
    static let checksWhileWaiting: TimeInterval = 60

    public private(set) var cleanups = RetentionSchedule()
    public private(set) var jump: DateJump?
    private var checks = RetentionSchedule(interval: CleanupTimer.secondCheck)
    private var isFirst = true

    public init() {}

    public mutating func start(now: Date) -> Turn? {
        let cleans = cleanups.isDue(now: now)
        guard cleans || checks.isDue(now: now) else { return nil }
        if cleans { cleanups.markRun(at: now) }
        checks.markRun(at: now)
        let next = isFirst ? Self.secondCheck : Self.checks
        checks.interval = jump == nil ? next : Self.checksWhileWaiting
        isFirst = false
        return Turn(cleans: cleans, wasWaiting: jump != nil)
    }

    public mutating func mayClean(_ turn: Turn, after found: DateJump?, now: Date) -> Bool {
        jump = found
        if found != nil { checks.interval = Self.checksWhileWaiting }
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
