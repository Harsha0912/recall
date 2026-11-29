import AppKit
import RecallKit

/// Sleep, wake and the lock screen.
///
/// Sleep stops every source and wake starts them again, so a microphone or
/// screen stream that macOS cut off during sleep is opened fresh. While the
/// screen is locked, the screensaver runs or another user is active, screen
/// text, audio and video all pause. Audio stops too: nobody is at the Mac,
/// so the microphone would only pick up the room.
extension AppDelegate {
    func makeSessionWatcher() -> SessionWatcher {
        SessionWatcher(
            onSleep: { [weak self] in self?.willSleep() },
            onWake: { [weak self] in self?.didWake() },
            onAway: { [weak self] reason, active in self?.awayChanged(reason, active: active) }
        )
    }

    private func willSleep() {
        logger.log("sleeping: stopping sources")
        queueLifecycle { await $0.stop() }
    }

    /// Starts the sources again and runs the checks that were due during
    /// sleep, once each.
    private func didWake() {
        logger.log("woke: starting sources again")
        queueLifecycle { [control = controller.control] in await $0.start(control: control) }
        doHousekeeping()
    }

    /// Ends a timed pause that has run its time and runs the retention job
    /// when it is due. The housekeeping timer calls this every 5 seconds.
    func doHousekeeping() {
        do {
            try controller.resumeIfTimedPauseEnded()
        } catch {
            logger.error("timed resume failed: \(String(describing: error), privacy: .public)")
        }
        runRetentionIfDue()
    }

    private func awayChanged(_ reason: AwayReason, active: Bool) {
        guard awayGate.set(reason, active: active) else { return }
        let away = awayGate.isAway
        let why = awayGate.activeReasons.map(\.rawValue).joined(separator: ", ")
        if away {
            logger.log("away (\(why, privacy: .public)): pausing screen text, audio and video")
        } else {
            logger.log("back: resuming capture unless paused")
        }
        controller.update { $0.isAway = away }
        queueLifecycle { [control = controller.control] in
            await $0.apply(control.currentOrPaused())
        }
        refreshSourceLines()
    }
}
