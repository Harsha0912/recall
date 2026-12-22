import Foundation

public struct CleanupMark: Equatable, Sendable {
    public var at: Date
    public var used: Int64
    public var leftOver: Int64

    public init(at: Date, used: Int64, leftOver: Int64 = 0) {
        self.at = at
        self.used = used
        self.leftOver = leftOver
    }
}

public struct RetentionSchedule: Equatable, Sendable {
    public static let standardInterval: TimeInterval = 6 * 60 * 60

    public var interval: TimeInterval
    public private(set) var lastRun: Date?
    public private(set) var mark: CleanupMark?
    public private(set) var limitNote: String?
    private var deletion: String?

    public init(interval: TimeInterval = RetentionSchedule.standardInterval) {
        self.interval = interval
    }

    public func isDue(now: Date) -> Bool {
        guard let lastRun else { return true }
        return now < lastRun || now.timeIntervalSince(lastRun) >= interval
    }

    public mutating func markRun(at date: Date) {
        lastRun = date
    }

    public mutating func finished(_ report: RetentionReport, startedAt date: Date) {
        deletion = report.budget?.deletionNote(calendar: .current, locale: .current) ?? deletion
        limitNote = deletion.flatMap(report.withAdvice) ?? limitNote
        guard let budget = report.budget, budget.after > 0,
            budget.errors.isEmpty || mark == nil
        else { return }
        mark = CleanupMark(
            at: date,
            used: min(budget.after, budget.budget),
            leftOver: budget.keepsHistory ? max(0, budget.after - budget.budget) : 0
        )
    }
}
