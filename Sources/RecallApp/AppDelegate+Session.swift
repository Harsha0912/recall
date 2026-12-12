import AppKit
import RecallKit
import RecallStorage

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

    private func didWake() {
        logger.log("woke: starting sources again")
        queueLifecycle { [control = controller.control] in await $0.start(control: control) }
        doHousekeeping()
    }

    func doHousekeeping() {
        stopIfDatabaseIsGone()
        do {
            try controller.resumeIfTimedPauseEnded()
        } catch {
            logger.error("timed resume failed: \(String(describing: error), privacy: .public)")
        }
        runRetentionIfDue()
        finishPendingPurge()
    }

    func latestSeen(now: Date = Date()) async -> String? {
        guard let moments = context?.database.moments else { return nil }
        let newest = try? await Task.detached(priority: .utility) {
            try moments.newestMoments(since: now.addingTimeInterval(-60), limit: 5)
        }.value
        let own = Bundle.main.bundleIdentifier
        guard
            let seen = newest?.first(where: { $0.bundleID != own && !$0.appName.isEmpty })
        else { return nil }
        return seen.windowTitle.isEmpty ? seen.appName : "\(seen.appName): \(seen.windowTitle)"
    }

    private func finishPendingPurge() {
        guard let database = context?.database, database.hasPendingPurge else { return }
        Task.detached(priority: .utility) {
            _ = try? database.finishPendingPurge()
        }
    }

    private func stopIfDatabaseIsGone() {
        guard let watch = databaseWatch, !watch.isStillThere() else { return }
        databaseWatch = nil
        logger.error("recall.db was deleted or replaced: stopping every source")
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
