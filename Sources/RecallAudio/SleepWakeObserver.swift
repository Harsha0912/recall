import AppKit

/// Tells the recorder when the Mac goes to sleep and wakes up.
///
/// Audio devices usually stop during sleep, and a chunk that spanned a
/// night of sleep would have wrong times. So the recorder saves its open
/// chunks and stops before sleep, then starts fresh on wake.
final class SleepWakeObserver: @unchecked Sendable {
    private var observers: [NSObjectProtocol] = []

    init(onSleep: @escaping @Sendable () -> Void, onWake: @escaping @Sendable () -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: nil
            ) { _ in onSleep() },
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: nil
            ) { _ in onWake() },
        ]
    }

    deinit {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
