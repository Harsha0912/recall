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
        stopIfDatabaseIsGone()
        do {
            try controller.resumeIfTimedPauseEnded()
        } catch {
            logger.error("timed resume failed: \(String(describing: error), privacy: .public)")
        }
        runRetentionIfDue()
    }

    /// The data folder or recall.db was deleted (or replaced) while open.
    /// SQLite would keep writing into the deleted file, so stop everything
    /// and show the error with Retry, which opens a fresh database.
    private func stopIfDatabaseIsGone() {
        guard let watch = databaseWatch, !watch.isStillThere() else { return }
        databaseWatch = nil
        logger.error("recall.db was deleted or replaced: stopping every source")
        // What the recorders hold would go into the deleted file, and would
        // make the deleted folder again, so drop it before stopping.
        queueLifecycle {
            await $0.discardBuffered()
            await $0.stop()
        }
        sources = nil
        context = nil
        controller.update {
            $0.isDatabaseOpen = false
            $0.openFailure =
                "recall.db was deleted or replaced while Recall was running, "
                + "so nothing more is saved. Choose Retry to start a new database."
        }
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
