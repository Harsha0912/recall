import Foundation

public struct EarlyCleanup: Equatable, Sendable {
    public static let threshold: Int64 = 5_000_000_000
    public static let interval: TimeInterval = 60 * 60

    private var lastRun: Date?

    public init() {}

    public func isDue(now: Date, freeSpace: () -> Int64?) -> Bool {
        if let lastRun, now >= lastRun, now.timeIntervalSince(lastRun) < Self.interval {
            return false
        }
        guard let free = freeSpace(), free >= 0 else { return false }
        return free < Self.threshold
    }

    public static func freeSpace(in folder: URL) -> Int64? {
        let values = try? FileManager.default.attributesOfFileSystem(forPath: folder.path)
        return (values?[.systemFreeSize] as? NSNumber)?.int64Value
    }

    public mutating func markRun(at date: Date) {
        lastRun = date
    }
}

public enum CleanupKind: Equatable, Sendable { case regular, early }

public struct CleanupSchedule: Equatable, Sendable {
    private var regular = RetentionSchedule()
    private var early = EarlyCleanup()

    public init() {}

    public var mark: CleanupMark? { regular.mark }

    public var limitNote: String? { regular.limitNote }

    public mutating func finished(_ report: RetentionReport, startedAt date: Date) {
        regular.finished(report, startedAt: date)
    }

    public mutating func start(now: Date, freeSpace: () -> Int64?) -> CleanupKind? {
        let kind: CleanupKind
        if regular.isDue(now: now) {
            regular.markRun(at: now)
            kind = .regular
        } else if early.isDue(now: now, freeSpace: freeSpace) {
            kind = .early
        } else {
            return nil
        }
        early.markRun(at: now)
        return kind
    }
}

public struct CleanupResults: Equatable, Sendable {
    private struct Result: Equatable, Sendable {
        let summary: String
        let ranOutOfSpace: Bool
    }

    private var regular: Result?
    private var failedEarly: Result?

    public init() {}

    public var status: String? { (failedEarly ?? regular)?.summary }

    public var needsSpace: Bool {
        regular?.ranOutOfSpace == true || failedEarly?.ranOutOfSpace == true
    }

    public mutating func record(_ report: RetentionReport, from kind: CleanupKind) {
        record(
            Result(summary: report.summary, ranOutOfSpace: report.ranOutOfSpace),
            hasFailed: report.hasFailures || report.ranOutOfSpace,
            from: kind
        )
    }

    public mutating func record(_ error: any Error, from kind: CleanupKind) {
        record(
            Result(summary: "failed: \(error)", ranOutOfSpace: RetentionJob.isDiskFull(error)),
            hasFailed: true,
            from: kind
        )
    }

    private mutating func record(_ result: Result, hasFailed: Bool, from kind: CleanupKind) {
        switch kind {
        case .regular:
            regular = result
            failedEarly = nil
        case .early:
            failedEarly = hasFailed ? result : nil
        }
    }
}
