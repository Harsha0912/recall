import Foundation
import RecallCore

public enum AwayReason: String, CaseIterable, Sendable {
    case screenLocked = "screen locked"
    case screensaver = "screensaver running"
    case otherUser = "another user is active"
    case displayAsleep = "display asleep"
    case simulatedLock = "screen locked (simulated)"
    case darkWake = "awake without the display"

    public var stopsAudio: Bool { self != .displayAsleep }
}

public final class AwayGate: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: Set<AwayReason> = []

    public init() {}

    @discardableResult
    public func set(_ reason: AwayReason, active: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let before = (Self.screenStops(reasons), Self.audioStops(reasons))
        if active {
            reasons.insert(reason)
        } else {
            reasons.remove(reason)
        }
        return before != (Self.screenStops(reasons), Self.audioStops(reasons))
    }

    public var stopsAudio: Bool {
        lock.lock()
        defer { lock.unlock() }
        return Self.audioStops(reasons)
    }

    public var audioCheck: @Sendable () -> Bool {
        { [self] in stopsAudio }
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
        lock.lock()
        defer { lock.unlock() }
        result.isAway = Self.audioStops(reasons)
        result.screenAway = Self.screenStops(reasons)
        return result
    }

    private static func screenStops(_ reasons: Set<AwayReason>) -> Bool {
        !reasons.isEmpty
    }

    private static func audioStops(_ reasons: Set<AwayReason>) -> Bool {
        reasons.contains { $0.stopsAudio }
    }
}
