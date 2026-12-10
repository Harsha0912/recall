import Foundation

public struct RetentionSchedule: Equatable, Sendable {
    public static let standardInterval: TimeInterval = 6 * 60 * 60

    public var interval: TimeInterval
    public private(set) var lastRun: Date?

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
}
