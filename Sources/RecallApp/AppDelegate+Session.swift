import AppKit
import RecallCore
import RecallKit
import RecallStorage

extension AppDelegate {
    func attachLifecycle() {
        lifecycleCoordinator.beforeStartingSources = { [weak self] in
            await self?.checkDiskSpaceIfDue()?.value
        }
        lifecycleCoordinator.onChange = { [weak self] status in self?.lifecycleChanged(status) }
        lifecycleCoordinator.attach(sessionWatcher)
    }

    private func lifecycleChanged(_ status: LifecycleStatus) {
        if status.asleep || awayGate.isAway { searchPanel.dismiss() }
        visualSharing.sessionChanged(locked: status.asleep || awayGate.isAway)
        let previous = statusWriter.lifecycle
        statusWriter.lifecycle = status
        if status.at != previous?.at, let line = status.transitionLine {
            logger.log(
                "\(line, privacy: .public); \(status.subsystemLine, privacy: .public)"
            )
            if status.lastTransition == SystemEvent.wake.rawValue {
                statusWriter.loginItem = nil
                doHousekeeping()
            }
        }
        if let note = status.note, note != previous?.note {
            logger.log("\(note, privacy: .public)")
        }
        let away = awayGate.stopsAudio
        if controller.state.isAway != away || controller.state.isAsleep != status.asleep {
            controller.update {
                $0.isAway = away
                $0.isAsleep = status.asleep
            }
        } else {
            statusWriter.write(controller.state)
        }
        refreshSourceLines()
    }

    func followSimulation(_ state: RecordingState) {
        lifecycleCoordinator.handleSimulation(
            state.simulation,
            refusal: TestHooks.refusal(dataDirectory: dataDirectory)
        )
    }

    func doHousekeeping() {
        noteMenuBarItem()
        stopIfDatabaseIsGone()
        lifecycleCoordinator.reconcile()
        do {
            try controller.resumeIfTimedPauseEnded()
        } catch {
            logger.error("timed resume failed: \(String(describing: error), privacy: .public)")
        }
        if context == nil {
            statusWriter.refreshStartupIfDue(controller.state)
        }
        runRetentionIfDue()
        backUpToGoogleDriveIfDue()
        scrubFreePagesIfDue()
        finishPendingPurge()
        readTodayIfDue()
        checkDiskSpaceIfDue()
        noteTimeAway()
        checkForUpdate()
        checkLocalUpdate()
    }

    static let awayAfter: TimeInterval = 300

    private func noteTimeAway(now: Date = Date()) {
        let idle = ScreenTextSource.secondsSinceLastInput()
        let lastInput = now.addingTimeInterval(-idle)
        if idle >= Self.awayAfter {
            if awaySince == nil { awaySince = lastInput }
            return
        }
        guard let since = awaySince else { return }
        awaySince = nil
        guard let moments = context?.database.moments else { return }
        let logger = logger
        Task.detached(priority: .utility) {
            do {
                try moments.recordAway(from: since, to: lastInput)
            } catch {
                logger.error("time away: \(String(describing: error), privacy: .public)")
            }
        }
    }

    @discardableResult
    private func checkDiskSpaceIfDue() -> Task<Void, Never>? {
        guard context != nil else { return nil }
        return diskCheck.runIfDue { [weak self] in await self?.checkDiskSpace() }
    }

    private func checkDiskSpace() async {
        let directory = dataDirectory
        let free = await Task.detached(priority: .utility) {
            DatabaseUpgrade.availableBytes(in: directory)
        }.value
        let space = awayGate.diskSpace.next(freeBytes: free)
        lifecycleCoordinator.setDiskSpace(space)
        if controller.state.diskSpace != space {
            controller.update { $0.diskSpace = space }
        }
    }

    private func readTodayIfDue(now: Date = Date()) {
        guard let moments = context?.database.moments else { return }
        if let last = todayReadAt, now.timeIntervalSince(last) < 60 { return }
        todayReadAt = now
        Task {
            let read = Task.detached(priority: .utility) {
                try TodaySummary.read(from: moments)
            }
            guard
                let today = try? await read.value,
                context?.database.moments === moments,
                today != controller.state.today
            else { return }
            controller.update { $0.today = today }
        }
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

    private func scrubFreePagesIfDue() {
        guard isFreePageScrubDue, let database = context?.database else { return }
        isFreePageScrubDue = false
        let log = logger
        Task.detached(priority: .utility) {
            do {
                let result = try database.scrubFreePagesOnceIfDue()
                log.log("free page scrub: \(String(describing: result), privacy: .public)")
            } catch {
                let reason = String(describing: error)
                log.error("free page scrub failed: \(reason, privacy: .public)")
            }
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
        lifecycleCoordinator.forgetSources()
        searchPanel.dismiss()
        panelSearch = nil
        stopScreenImages()
        context = nil
        todayReadAt = nil
        controller.update {
            $0.today = nil
            $0.lastScreenText = nil
            $0.isDatabaseOpen = false
            $0.openFailure =
                "recall.db was deleted or replaced while Recall was running, "
                + "so nothing more is saved. Choose Retry to start a new database."
        }
    }
}

@MainActor
final class DiskSpaceCheck {
    private var checkedAt: ContinuousClock.Instant?
    private var pending: Task<Void, Never>?

    func runIfDue(
        now: ContinuousClock.Instant = .now,
        _ check: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never>? {
        if let pending { return pending }
        if let checkedAt, now - checkedAt < .seconds(60) { return nil }
        checkedAt = now
        let task = Task {
            await check()
            pending = nil
        }
        pending = task
        return task
    }
}
