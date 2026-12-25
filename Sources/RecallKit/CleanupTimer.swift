import Foundation

public struct CleanupTimer: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public var cleans: Bool
        public var isEarly = false
        var wasWaiting: Bool
    }

    static let secondCheck: TimeInterval = 10 * 60
    static let checks: TimeInterval = 60 * 60
    static let checksWhileWaiting: TimeInterval = 60
    static let earlyInterval: TimeInterval = 60 * 60
    static let lowSpace: Int64 = 5_000_000_000

    public private(set) var cleanups = RetentionSchedule()
    public private(set) var jump: DateJump?
    private var checks = RetentionSchedule(interval: CleanupTimer.secondCheck)
    private var early = RetentionSchedule(interval: CleanupTimer.earlyInterval)
    private var regularLine: String?
    private var regularFailed = false
    private var isFirst = true

    public init() {}

    public mutating func start(now: Date, freeSpace: () -> Int64? = { nil }) -> Turn? {
        let cleans = cleanups.isDue(now: now)
        let isEarly =
            !cleans && jump == nil && early.isDue(now: now)
            && (0..<Self.lowSpace).contains(freeSpace() ?? -1)
        guard cleans || isEarly || checks.isDue(now: now) else { return nil }
        if cleans { cleanups.markRun(at: now) }
        if cleans || isEarly { early.markRun(at: now) }
        checks.markRun(at: now)
        let next = isFirst ? Self.secondCheck : Self.checks
        checks.interval = jump == nil ? next : Self.checksWhileWaiting
        isFirst = false
        return Turn(cleans: cleans, isEarly: isEarly, wasWaiting: jump != nil)
    }

    public mutating func job(
        _ job: RetentionJob,
        for turn: Turn,
        after found: DateJump?,
        now: Date
    ) -> RetentionJob? {
        guard mayClean(turn, after: found, now: now) else { return nil }
        var job = job
        job.isEarly = turn.isEarly
        return job
    }

    mutating func mayClean(_ turn: Turn, after found: DateJump?, now: Date) -> Bool {
        jump = found
        if found != nil { checks.interval = Self.checksWhileWaiting }
        guard found == nil, turn.cleans || turn.isEarly || turn.wasWaiting else { return false }
        early.markRun(at: now)
        if !turn.isEarly { cleanups.markRun(at: now) }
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

    public mutating func statusLine(for report: RetentionReport, after turn: Turn) -> String {
        guard turn.isEarly, !report.isHeld else {
            regularLine = report.isHeld ? nil : report.summary
            regularFailed = false
            return report.summary
        }
        if let regularLine, !regularFailed, report.fileErrors.isEmpty { return regularLine }
        return addingToRegular(report.summary)
    }

    public mutating func statusLine(for error: any Error, after turn: Turn) -> String {
        guard turn.isEarly else {
            let line = "failed: \(error)"
            regularLine = line
            regularFailed = true
            return line
        }
        return addingToRegular("Early cleanup failed: \(error)")
    }

    private func addingToRegular(_ line: String) -> String {
        guard let regularLine else { return line }
        return regularLine + (regularLine.hasSuffix(".") ? " " : ". ") + line
    }
}
