import AppKit
import RecallKit

/// Tells the app when the Mac sleeps and wakes, and when the screen locks,
/// the screensaver starts, or another user takes over the screen.
///
/// Sleep and wake come from `NSWorkspace`. Lock and screensaver come from
/// distributed notifications that macOS has posted for many years
/// (`com.apple.screenIsLocked` and friends). Apple does not document them,
/// but there is no public API for "the screen is locked", and every lock
/// screen aware Mac app listens for these same names.
@MainActor
final class SessionWatcher {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    /// - Parameters:
    ///   - onSleep: The Mac is about to sleep.
    ///   - onWake: The Mac woke up.
    ///   - onAway: A reason to count as away turned on (true) or off (false).
    init(
        onSleep: @escaping @MainActor () -> Void,
        onWake: @escaping @MainActor () -> Void,
        onAway: @escaping @MainActor (AwayReason, Bool) -> Void
    ) {
        let workspace = NSWorkspace.shared.notificationCenter
        watch(workspace, NSWorkspace.willSleepNotification, onSleep)
        watch(workspace, NSWorkspace.didWakeNotification, onWake)
        watch(workspace, NSWorkspace.sessionDidResignActiveNotification) {
            onAway(.otherUser, true)
        }
        watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification) {
            onAway(.otherUser, false)
        }
        let distributed = DistributedNotificationCenter.default()
        let named: [(String, AwayReason, Bool)] = [
            ("com.apple.screenIsLocked", .screenLocked, true),
            ("com.apple.screenIsUnlocked", .screenLocked, false),
            ("com.apple.screensaver.didstart", .screensaver, true),
            ("com.apple.screensaver.didstop", .screensaver, false),
        ]
        for (name, reason, active) in named {
            watch(distributed, Notification.Name(name)) { onAway(reason, active) }
        }
    }

    /// Stops watching. The app calls this when it quits.
    func stop() {
        for (center, token) in tokens {
            center.removeObserver(token)
        }
        tokens = []
    }

    private func watch(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ handler: @escaping @MainActor () -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { handler() }
        }
        tokens.append((center, token))
    }
}
