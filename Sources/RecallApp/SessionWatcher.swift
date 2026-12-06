import AppKit
import RecallKit

@MainActor
final class SessionWatcher {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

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
