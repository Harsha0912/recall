import AppKit
import Observation
import RecallCore
import RecallDrive
import RecallKit
import RecallStorage

extension AppController {
    func retryStartup(_ start: () -> Void) {
        guard state.canRetryStartup else { return }
        update { $0.openFailure = nil }
        start()
    }

    func retryStartup(after recovery: StartupRecovery?, _ start: () -> Void) {
        guard recovery?.findsSameDatabase == true else { return }
        retryStartup(start)
    }

    func retryStartupIfDue(
        _ recovery: StartupRecovery?,
        now: Date = Date(),
        _ start: () -> Void
    ) {
        guard state.canRetryStartup, recovery?.isDue(now: now) == true else { return }
        start()
    }

    func openRestoredHistory(_ start: () -> Void) {
        update { $0.historyRestored() }
        start()
    }
}

extension AppDelegate {
    func handle(_ action: MenuAction) {
        switch action {
        case .control(let change) where welcomeResume.holdsBack(change):
            fullBackupWindow.bringForward()
        case .control(let change):
            perform(change)
        case .deleteLast(let minutes):
            deleteLast(minutes: minutes)
        case .confirmDate(let jump):
            confirmDate(jump)
        case .keepOldRecordings(let jump):
            controller.update { $0.keptAfterJump = jump.since }
        case .remoteMCP:
            guard remoteAccess.quitBlocked || (!awayGate.isAway && !controller.state.isAsleep)
            else { return }
            remoteAccess.show()
        case .openAIApps:
            showAIApps()
        case .browserAudioSettings:
            showBrowserAudioSettings()
        case .requestPermissions:
            Task {
                let stillMissing = await PermissionRequester.requestMissing()
                searchPanel.model?.settings?.refresh()
                refreshSourceLines()
                logger.log("still missing: \(stillMissing.map(\.rawValue), privacy: .public)")
            }
        case .openSettings:
            guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else {
                return
            }
            if searchPanel.hasCoveredPage {
                remoteAccess.show()
            } else {
                showSettings(.first)
            }
        case .settings(let section):
            guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else {
                return
            }
            showSettings(section)
        case .chooseUpdates:
            guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else {
                return
            }
            showSettings(.general)
        case .explainOtherCopy:
            explainOtherCopy()
        case .finishSetup:
            guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else {
                return
            }
            controller.update { $0.hasReopenedSetup = true }
            OnboardingWindow.shared(for: dataDirectory).showSetup()
        case .openDataFolder:
            NSWorkspace.shared.open(dataDirectory)
        case .openSearchPage:
            openSearchPage()
        case .openRecentReplay:
            openRecentReplay()
        case .copyContext:
            copyContext()
        case .replyToMeeting(let offer, let accept):
            meetings.respond(to: offer, accept: accept)
        case .stopMeeting(let episode):
            meetings.stop(episode)
        case .reviewMeeting(let review):
            reviewMeeting(review)
        case .beginContextRange:
            if !contextRange.active { contextRange.toggle() }
        case .copyContextRange:
            if contextRange.active { contextRange.toggle() }
        case .cancelContextRange:
            contextRange.cancelMarking()
        case .pinFrontWindow:
            pinFrontWindow()
        case .setAppHide(let app, let duration):
            setAppHide(app, duration: duration)
        case .setNeverRecorded(let entry, let on):
            setNeverRecorded(entry, on: on)
        case .toggleLocalServer:
            toggleLocalServer()
        case .toggleScreenImages:
            setScreenImages(controller.state.screenImages != .on)
        case .toggleGoogleDrive:
            toggleGoogleDrive()
        case .signInToGoogleDrive:
            signInToGoogleDriveAgain()
        case .copyGoogleDriveDetails:
            if let text = controller.state.googleDrive?.copyText { ProblemAlert.copy(text) }
        case .connectGoogleDrive:
            connectGoogleDrive()
        case .openPrivacyPolicy:
            if let page = PrivacyPolicy.page { NSWorkspace.shared.open(page) }
        case .toggleFullBackup:
            toggleFullBackup()
        case .retryTurningOff:
            turnOffFullBackup()
        case .leaveBackupCopy:
            askToLeaveTheCopy()
        case .removeOldMacsBackup:
            askToRemoveOldMacsBackup()
        case .backUpNow:
            backUpNow()
        case .restoreFromDrive:
            showRestore()
        case .connectClaude:
            showClaudeSetup()
        case .checkLocalUpdate:
            checkLocalUpdate(manual: true)
        case .updateNow(let id):
            checkForUpdate(manual: id)
        case .checkForUpdates:
            appUpdater.checkForUpdates()
        case .setUpdateConsent(let consent):
            appUpdater.setConsent(consent)
        case .updateAppNow:
            appUpdater.updateNow(from: .menu)
        case .cancelAppUpdate:
            appUpdater.cancelUpdateNow()
        case .retry:
            guard !restoreChoice.isRestoring else { return fullBackupWindow.bringForward() }
            controller.retryStartup { start() }
        case .quit:
            reopenMeetingNotes(atOnce: true)
            meetingNotes.askBeforeDiscarding(.quitting) { NSApp.terminate(nil) }
        case .quitClosingConnections:
            reopenMeetingNotes(atOnce: true)
            meetingNotes.askBeforeDiscarding(.quitting) { [weak self] in
                self?.closesConnectionsOnQuit = true
                NSApp.terminate(nil)
            }
        }
    }

    func showSettings(
        _ section: SettingsSection,
        page: SettingsPage? = nil,
        asked: Bool = true
    ) {
        let settings =
            searchPanel.model?.settings
            ?? SettingsModel(
                dataDirectory: dataDirectory,
                usage: { [dataDirectory] in
                    (try? ClaudeStatusFile.read(in: dataDirectory))?.receiptToday(now: Date())?
                        .line
                },
                handle: { [weak self] in self?.handle($0) }
            )
        settings.hotKeys = statusWriter.hotKeys ?? []
        settings.quickSearchShortcut = hotKeys.quickSearchShortcut
        settings.contextRange = contextRange
        settings.meetings = meetingPreferencesEnabled ? meetings : nil
        settings.remote = remoteAccess
        if let context {
            let job = retentionJob(context)
            settings.oldRecordings = {
                try await Task.detached(priority: .utility) { try job.oldRecordings() }.value
            }
        }
        settings.exclusionsInUse = { [weak self] in self?.context?.exclusions.current }
        if section == .first || section == .general { checkLocalUpdate() }
        if page == nil || settings.page != page {
            settings.present(section, state: controller.state)
        }
        if page == .remoteMCP { settings.openRemote() }
        searchPanel.show(
            search: panelSearch,
            state: controller.state,
            settings: settings,
            asked: asked
        ) { [weak self] context in
            self?.canAccess(context) == true
        }
    }

    func followAppUpdater() {
        let snapshot = withObservationTracking {
            AppUpdateMenuState(self.appUpdater)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAppUpdater() }
        }
        if controller.state.appUpdate != snapshot {
            controller.update { $0.appUpdate = snapshot }
        }
    }

    func perform(_ change: ControlAction) {
        do {
            try controller.perform(change)
            logger.log("switches: \(String(describing: change), privacy: .public)")
        } catch {
            logger.error("could not save switches: \(String(describing: error), privacy: .public)")
            AskedWindow.asking {
                if (error as? RecordingControlError)?.isPausedAnyway == true {
                    NSApp.activate()
                    UnsavedPause.alert(until: controller.state.pausedUntil).runModal()
                } else {
                    DeleteDialogs.showControlProblem(error)
                }
            }
        }
    }

    func registerHotKeys(_ settings: HotKeySettings) {
        guard statusWriter.hotKeys == nil else { return }
        var lines: [String] = []
        do {
            try hotKeys.install()
        } catch {
            logger.error("hot keys unavailable: \(String(describing: error), privacy: .public)")
            controller.update {
                $0.searchShortcutIssue = "Shortcuts unavailable. Choose Search Recall in the menu."
            }
            statusWriter.hotKeys = ["unavailable: \(error)"]
            return
        }
        let wanted: [(String, HotKeyCombo?, MenuAction)] = [
            ("Pause", settings.pauseCombo, .control(.togglePause)),
            ("Call mode", settings.callModeCombo, .control(.toggleCallMode)),
            ("Context", settings.contextCombo, .copyContext),
            ("Pin", settings.pinCombo, .pinFrontWindow),
            ("Replay", settings.replayCombo, .openRecentReplay),
        ]
        for (name, combo, action) in wanted {
            guard let combo else {
                lines.append("\(name) off")
                continue
            }
            do {
                try hotKeys.register(combo) { [weak self] in self?.handle(action) }
                lines.append("\(name) \(combo.text)")
                switch action {
                case .control(.togglePause): controller.update { $0.pauseHotKey = combo }
                case .copyContext: controller.update { $0.contextHotKey = combo }
                case .pinFrontWindow: controller.update { $0.pinHotKey = combo }
                case .openRecentReplay: controller.update { $0.replayHotKey = combo }
                default: break
                }
            } catch {
                lines.append("\(name) \(combo.text) not registered (\(error))")
            }
        }
        let configuredLines = lines
        let preference = "quickSearchShortcutOverride"
        hotKeys.quickSearchShortcut = QuickSearchShortcut(
            configured: settings.searchCombo,
            saved: UserDefaults.standard.string(forKey: preference),
            save: { UserDefaults.standard.set($0, forKey: preference) },
            register: { [weak self] combo in
                guard let self, !wanted.contains(where: { $0.1 == combo }) else {
                    throw GlobalHotKeys.Failure.taken
                }
                return try self.hotKeys.registerRemovable(combo) { [weak self] in
                    self?.handle(.openSearchPage)
                }
            },
            changed: { [weak self] combo, issue in
                guard let self else { return }
                self.controller.update {
                    $0.searchHotKey = combo
                    $0.searchShortcutIssue = issue
                }
                var lines = configuredLines
                lines.insert("Search \(combo?.text ?? "off")", at: 2)
                self.statusWriter.hotKeys = lines
                self.searchPanel.model?.settings?.hotKeys = lines
                self.statusWriter.write(self.controller.state)
            }
        )
        logger.log(
            "hot keys: \((self.statusWriter.hotKeys ?? []).joined(separator: ", "), privacy: .public)"
        )
    }

    func deleteLast(minutes: Int) {
        guard let context, let watch = databaseWatch else { return }
        func isCurrent() -> Bool {
            canAccess(context) && watch.isStillThere()
        }
        let asked = AskedWindow.Place.current
        let hasRecallWindows = WindowCopyRules.mayHaveRecordings(in: context.dataDirectory)
        guard
            DeleteDialogs.confirm(
                minutes: minutes,
                isCurrent: isCurrent,
                hasRecallWindows: hasRecallWindows
            )
        else { return }
        let period = DeletionPeriod(minutes: minutes)
        interruptMeetings(forget: true)
        contextRange.cancel()
        let deleter = RecentDeleter(
            database: context.database,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory),
            mediaFiles: context.mediaFiles
        )
        let hold = appUpdater.hold(.recording)
        unfinishedDeletes += 1
        Task {
            var isFinished = false
            defer {
                hold.release()
                if !isFinished { unfinishedDeletes -= 1 }
            }
            guard isCurrent() else { return }
            searchPanel.dismiss()
            await sources?.discardBuffered()
            guard isCurrent() else { return }
            logger.log("delete: dropped buffered audio, video and screen text state")
            var isRetry = false
            var place = asked
            while true {
                searchPanel.dismiss()
                let result = await delete(period, with: deleter, watch, isRetry: isRetry)
                switch result {
                case .success(let report):
                    guard let report else {
                        if isRetry { await DeleteDialogs.showMissedRetry(period) }
                        return
                    }
                    controller.update {
                        $0.backupRemovalPending = !report.records.backupErrors.isEmpty
                    }
                    isFinished = true
                    unfinishedDeletes -= 1
                    if report.records.backupRemovalPending { sendDeletionsSoon() }
                    findEarlierRecordings(afterRemovingSome: report.earlierDeleted > 0)
                    await localServer?.clearFrameCache()
                    guard isCurrent() else { return }
                    searchPanel.dismiss()
                    logger.log("delete last \(minutes) min: \(report.summary, privacy: .private)")
                    return await DeleteDialogs.showResult(report, askedFrom: place)
                case .failure(let error):
                    logger.error("delete failed: \(String(describing: error), privacy: .private)")
                    sendDeletionsSoon()
                    guard isCurrent() else {
                        if isRetry { await DeleteDialogs.showUnfinishedRetry(period, error) }
                        return
                    }
                    place = place.updated()
                    if let error = error as? ClockSetBack {
                        return await DeleteDialogs.showClockProblem(
                            period,
                            error,
                            askedFrom: place
                        )
                    }
                    guard
                        await DeleteDialogs.wantsRetry(
                            of: period,
                            after: error,
                            askedFrom: place
                        )
                    else { return }
                    guard isCurrent() else { return await DeleteDialogs.showMissedRetry(period) }
                    isRetry = true
                }
            }
        }
    }

    func findEarlierRecordings(afterRemovingSome: Bool = false) {
        guard let context else { return }
        if afterRemovingSome { controller.update { $0.learnEarlierHistory(true) } }
        Task {
            await controller.lookForEarlierHistory(
                in: context.database,
                dataDirectory: context.dataDirectory,
                otherFolder: { RecallConfig.otherDefaultDirectory(for: context.dataDirectory) },
                isCurrent: { self.context?.database === context.database }
            )
            let note = await Task.detached(priority: .utility) {
                EarlierRecordingsNote.find(
                    in: context.database,
                    dataDirectory: context.dataDirectory
                )
            }.value
            guard self.context?.database === context.database,
                controller.state.earlierRecordings != note
            else { return }
            controller.update { $0.earlierRecordings = note }
            await refreshFullBackup()
        }
    }

    private func delete(
        _ period: DeletionPeriod,
        with deleter: RecentDeleter,
        _ watch: DatabaseFileWatch,
        isRetry: Bool
    ) async -> Result<DeletionReport?, any Error> {
        controller.update { $0.deletionsRunning += 1 }
        defer { controller.update { $0.deletionsRunning -= 1 } }
        return await deleter.onOwnThread(period, isRetry: isRetry) { watch.isStillThere() }
    }

    func retentionJob(
        _ context: CaptureContext,
        onRemoval: @escaping @Sendable () -> Void = {}
    ) -> RetentionJob {
        RetentionJob(
            database: context.database,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory),
            policy: context.retention,
            mediaFiles: context.mediaFiles,
            lastCleanup: retention.cleanups.mark,
            onRemoval: onRemoval
        )
    }

    func confirmDate(_ jump: DateJump) {
        let dates = cleanupDates
        Task {
            let accepted = await Task.detached { dates.confirm(jump) }.value
            retention.answered(accepted)
            if accepted { controller.update { $0.dateJump = nil } }
            runRetentionIfDue()
        }
    }

    func runRetentionIfDue(now: Date = Date()) {
        guard let context, googleDriveWork.canStartRetentionOrBackUp else { return }
        let steady = CleanupDates.Steady.now
        let folder = context.dataDirectory
        guard
            let turn = retention.start(
                now: now,
                freeSpace: { RetentionJob.freeSpace(in: folder) }
            )
        else { return }
        isRetentionRunning = true
        let removals = CleanupRemovals()
        let unchecked = retentionJob(context, onRemoval: removals.note)
        let dates = cleanupDates
        Task {
            defer { isRetentionRunning = false }
            do {
                let jump = try await Task.detached {
                    try unchecked.dateJump(by: dates, now: now, steady: steady, tidies: turn.cleans)
                }.value
                if jump != controller.state.dateJump {
                    controller.update { $0.dateJump = jump }
                }
                guard let job = retention.job(unchecked, for: turn, after: jump, now: now) else {
                    guard let jump, statusWriter.retention != jump.line else { return }
                    logger.log("retention: \(jump.line, privacy: .public)")
                    statusWriter.retention = jump.line
                    statusWriter.write(controller.state)
                    return
                }
                let report = try await removals.closing(
                    { searchPanel.closeAfterCleanup() },
                    after: {
                        try await runRetention(job, now: now)
                    }
                )
                await localServer?.clearFrameCache()
                logger.log("retention: \(report.summary, privacy: .public)")
                for failure in report.fileErrors {
                    logger.error("retention could not delete \(failure, privacy: .public)")
                }
                statusWriter.retention = retention.statusLine(for: report, after: turn)
                findEarlierRecordings(afterRemovingSome: report.earlierExpired > 0)
                retention.finished(report, startedAt: now)
                let note = retention.cleanups.limitNote
                if note != controller.state.storageLimitNote {
                    controller.update { $0.storageLimitNote = note }
                }
            } catch {
                logger.error("retention failed: \(String(describing: error), privacy: .public)")
                statusWriter.retention = retention.statusLine(for: error, after: turn)
            }
            statusWriter.write(controller.state)
        }
    }
}
