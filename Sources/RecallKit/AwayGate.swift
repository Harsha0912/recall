import Foundation
import RecallCore

/// Why nobody is at the Mac right now.
public enum AwayReason: String, CaseIterable, Sendable {
    case screenLocked = "screen locked"
    case screensaver = "screensaver running"
    /// Another user took over the screen with fast user switching.
    case otherUser = "another user is active"
}

/// Remembers whether the Mac is locked, showing the screensaver, or switched
/// to another user, and pauses capture while it is.
///
/// This pause is local to the app and never written to `control.json`.
/// Unlocking should resume recording, but only if you had not paused it
/// yourself, so the two switches must stay apart. `AwayAwareSource` asks
/// this gate each time it hands switches to a recorder.
///
/// Reasons are kept as a set because they overlap: the screensaver often
/// starts first and then locks the screen. Stopping the screensaver must not
/// resume capture while the lock screen is still up.
public final class AwayGate: @unchecked Sendable {
    private let lock = NSLock()
    private var reasons: Set<AwayReason> = []

    public init() {}

    /// Turns one reason on or off. Returns true when that changed whether
    /// the Mac counts as away, so the caller knows to re-apply the switches.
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

    /// The reasons that are on now, in a fixed order, for logs and menus.
    public var activeReasons: [AwayReason] {
        lock.lock()
        defer { lock.unlock() }
        return AwayReason.allCases.filter { reasons.contains($0) }
    }

    /// `state` with `isAway` turned on while away. Recorders then stop and
    /// save what they hold, while a pause you chose throws it away. The
    /// switches stay as they were, so unlocking restores them exactly.
    public func adjusted(_ state: RecordingState) -> RecordingState {
        var result = state
        result.isAway = isAway
        return result
    }
}
