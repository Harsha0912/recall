import Foundation
import RecallCore

public enum AwayReason: String, CaseIterable, Sendable {
    case screenLocked = "screen locked"
    case screensaver = "screensaver running"
    case otherUser = "another user is active"
    case displayAsleep = "display asleep"
    case simulatedLock = "screen locked (simulated)"

    public var isLock: Bool { self == .screenLocked || self == .simulatedLock }
}

public final class AwayGate: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: Set<AwayReason> = []

    public init() {}

    @discardableResult
    public func set(_ reason: AwayReason, active: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let wasAway = !reasons.isEmpty
        if active {
            reasons.insert(reason)
        } else {
            reasons.remove(reason)
        }
        return wasAway != !reasons.isEmpty
    }

    public var isAway: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !reasons.isEmpty
    }

    public var activeReasons: [AwayReason] {
        lock.lock()
        defer { lock.unlock() }
        return AwayReason.allCases.filter { reasons.contains($0) }
    }

    public func contains(_ reason: AwayReason) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return reasons.contains(reason)
    }

    public func adjusted(_ state: RecordingState) -> RecordingState {
        var result = state
        result.isAway = isAway
        return result
    }
}
