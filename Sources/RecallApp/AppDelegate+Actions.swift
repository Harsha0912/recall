import AppKit
import Observation
import RecallCore
import RecallDrive
import RecallKit
import RecallStorage

extension AppDelegate {
    func handle(_ action: MenuAction) {
        switch action {
        case .control(let change):
            perform(change)
        case .deleteLast(let minutes):
            deleteLast(minutes: minutes)
        case .openAIApps:
            showAIApps()
        case .browserAudioSettings:
            showBrowserAudioSettings()
        case .requestPermissions:
            Task {
                let stillMissing = await PermissionRequester.requestMissing()
                settingsWindow?.model.refresh()
                refreshSourceLines()
                logger.log("still missing: \(stillMissing.map(\.rawValue), privacy: .public)")
            }
        case .settings(let section):
            guard !awayGate.isAway, !controller.state.isAway, !controller.state.isAsleep else {
                return
            }
            if settingsWindow == nil {
                let model = SettingsModel(
                    dataDirectory: dataDirectory,
                    usage: { [dataDirectory] in
                        (try? ClaudeStatusFile.read(in: dataDirectory))?.receiptToday(now: Date())?
                            .line
                    },
                    handle: { [weak self] in self?.handle($0) }
                )
                settingsWindow = SettingsWindow(model: model)
            }
            settingsWindow?.model.hotKeys = statusWriter.hotKeys ?? []
            if section == .general { checkLocalUpdate() }
            settingsWindow?.show(section, state: controller.state)
        case .openDataFolder:
            NSWorkspace.shared.open(dataDirectory)
        case .openSearchPage:
            openSearchPage()
        case .openRecentReplay:
            openRecentReplay()
        case .copyContext:
            copyContext()
        case .pinFrontWindow:
            pinFrontWindow()
        case .setAppHide(let app, let duration):
            setAppHide(app, duration: duration)
        case .toggleLocalServer:
            toggleLocalServer()
        case .toggleScreenImages:
            setScreenImages(controller.state.screenImages != .on)
        case .toggleGoogleDrive:
            toggleGoogleDrive()
        case .signInToGoogleDrive:
            signInToGoogleDriveAgain()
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
        case .installPendingUpdate:
            appUpdater.installPendingNow()
        case .retry:
            controller.update { $0.openFailure = nil }
            start()
        case .quit:
            NSApp.terminate(nil)
        case .quitClosingConnections:
            closesConnectionsOnQuit = true
            NSApp.terminate(nil)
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
            DeleteDialogs.showResult("Could not change the switch: \(error)", failed: true)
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
            ("Search", settings.searchCombo, .openSearchPage),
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
                case .openSearchPage: controller.update { $0.searchHotKey = combo }
                case .copyContext: controller.update { $0.contextHotKey = combo }
                case .pinFrontWindow: controller.update { $0.pinHotKey = combo }
                case .openRecentReplay: controller.update { $0.replayHotKey = combo }
                default: break
                }
            } catch {
                if case .openSearchPage = action {
                    controller.update {
                        $0.searchShortcutIssue =
                            "\(combo.symbols) unavailable. Change hotKeys.search in config.json and reopen Recall."
                    }
                }
                lines.append("\(name) \(combo.text) not registered (\(error))")
            }
        }
        logger.log("hot keys: \(lines.joined(separator: ", "), privacy: .public)")
        statusWriter.hotKeys = lines
        statusWriter.write(controller.state)
    }

    func deleteLast(minutes: Int) {
        guard let context, let watch = databaseWatch else { return }
        func isCurrent() -> Bool {
            canAccess(context) && watch.isStillThere()
        }
        guard DeleteDialogs.confirm(minutes: minutes, isCurrent: isCurrent) else { return }
        let deleter = RecentDeleter(
            database: context.database,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
        )
        let hold = appUpdater.hold(.recording)
        Task {
            defer { hold.release() }
            guard isCurrent() else { return }
            searchPanel.dismiss()
            await sources?.discardBuffered()
            guard isCurrent() else { return }
            logger.log("delete: dropped buffered audio, video and screen text state")
            do {
                let result = try await Task.detached { () throws -> DeletionReport? in
                    guard watch.isStillThere() else { return nil }
                    return try deleter.deleteLast(minutes: minutes)
                }.value
                guard let report = result else { return }
                controller.update { $0.backupRemovalPending = !report.records.backupErrors.isEmpty }
                await localServer?.clearFrameCache()
                guard isCurrent() else { return }
                searchPanel.dismiss()
                logger.log("delete last \(minutes) min: \(report.summary, privacy: .private)")
                let failures = report.fileErrors.joined(separator: "\n")
                DeleteDialogs.showResult(
                    report.fileErrors.isEmpty ? report.summary : report.summary + "\n" + failures,
                    failed: report.hasFailures
                )
            } catch {
                logger.error("delete failed: \(String(describing: error), privacy: .private)")
                guard isCurrent() else { return }
                DeleteDialogs.showResult(
                    "Deletion did not finish. Some recordings may remain. Try again.\n\(error)",
                    failed: true
                )
            }
        }
    }

    func runRetentionIfDue(now: Date = Date()) {
        guard let context, googleDriveWork.canStartRetentionOrBackUp, retention.isDue(now: now)
        else { return }
        retention.markRun(at: now)
        isRetentionRunning = true
        let media = MediaFolder(dataDirectory: context.dataDirectory)
        let job = RetentionJob(
            database: context.database,
            mediaFolder: media,
            policy: context.retention,
            mediaFiles: context.mediaFiles
        )
        let drive = googleDrive?.session
        Task {
            defer { isRetentionRunning = false }
            do {
                let report = try await runRetention(job, drive: drive, media: media)
                await localServer?.clearFrameCache()
                logger.log("retention: \(report.summary, privacy: .public)")
                for failure in report.fileErrors {
                    logger.error("retention could not delete \(failure, privacy: .public)")
                }
                statusWriter.retention = report.summary
            } catch {
                logger.error("retention failed: \(String(describing: error), privacy: .public)")
                statusWriter.retention = "failed: \(error)"
            }
            statusWriter.write(controller.state)
        }
    }
}
