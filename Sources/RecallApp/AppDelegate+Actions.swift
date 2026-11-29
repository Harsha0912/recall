import AppKit
import RecallCore
import RecallKit
import RecallStorage

/// What happens when you click a menu item or press a hot key.
extension AppDelegate {
    func handle(_ action: MenuAction) {
        switch action {
        case .control(let change):
            perform(change)
        case .deleteLast(let minutes):
            deleteLast(minutes: minutes)
        case .requestPermissions:
            Task {
                let stillMissing = await PermissionRequester.requestMissing()
                logger.log("still missing: \(stillMissing.map(\.rawValue), privacy: .public)")
            }
        case .openAccessibilitySettings:
            if let url = Permission.accessibility.settingsURL {
                NSWorkspace.shared.open(url)
            }
        case .openDataFolder:
            NSWorkspace.shared.open(dataDirectory)
        case .retry:
            controller.update { $0.openFailure = nil }
            start()
        case .quit:
            NSApp.terminate(nil)
        }
    }

    /// Changes a switch and logs it. A failure to save `control.json` shows
    /// in an alert, because the switch you clicked did not change.
    func perform(_ change: ControlAction) {
        do {
            try controller.perform(change)
            logger.log("switches: \(String(describing: change), privacy: .public)")
        } catch {
            logger.error("could not save switches: \(String(describing: error), privacy: .public)")
            DeleteDialogs.showResult("Could not change the switch: \(error)", failed: true)
        }
    }

    /// Registers the hot keys from `config.json` once. A shortcut another
    /// app already owns is skipped and reported, and the menu items still work.
    func registerHotKeys(_ settings: HotKeySettings) {
        guard statusWriter.hotKeys == nil else { return }
        var lines: [String] = []
        do {
            try hotKeys.install()
        } catch {
            logger.error("hot keys unavailable: \(String(describing: error), privacy: .public)")
            statusWriter.hotKeys = ["unavailable: \(error)"]
            return
        }
        let wanted: [(String, HotKeyCombo?, ControlAction)] = [
            ("Pause", settings.pauseCombo, .togglePause),
            ("Call mode", settings.callModeCombo, .toggleCallMode),
        ]
        for (name, combo, change) in wanted {
            guard let combo else {
                lines.append("\(name) off")
                continue
            }
            do {
                try hotKeys.register(combo) { [weak self] in self?.perform(change) }
                lines.append("\(name) \(combo.text)")
                if change == .togglePause {
                    controller.update { $0.pauseHotKey = combo }
                }
            } catch {
                lines.append("\(name) \(combo.text) not registered (\(error))")
            }
        }
        logger.log("hot keys: \(lines.joined(separator: ", "), privacy: .public)")
        statusWriter.hotKeys = lines
        statusWriter.write(controller.state)
    }

    /// Asks first, then drops what the sources hold in memory, deletes the
    /// last `minutes` from every table and the media folder, and says what
    /// went. Dropping comes first, so nothing saved in between survives.
    func deleteLast(minutes: Int) {
        guard let context, DeleteDialogs.confirm(minutes: minutes) else { return }
        let deleter = RecentDeleter(
            database: context.database,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory)
        )
        Task {
            await sources?.discardBuffered()
            logger.log("delete: dropped buffered audio, video and screen text state")
            do {
                let report = try await Task.detached { try deleter.deleteLast(minutes: minutes) }
                    .value
                logger.log("delete last \(minutes) min: \(report.summary, privacy: .public)")
                let failures = report.fileErrors.joined(separator: "\n")
                DeleteDialogs.showResult(
                    report.fileErrors.isEmpty ? report.summary : report.summary + "\n" + failures,
                    failed: !report.fileErrors.isEmpty
                )
            } catch {
                logger.error("delete failed: \(String(describing: error), privacy: .public)")
                DeleteDialogs.showResult("Nothing was deleted: \(error)", failed: true)
            }
        }
    }

    /// Runs `RetentionJob` off the main thread when `retention` says it is
    /// due, and reports the result in the log and `app-status.json`.
    func runRetentionIfDue(now: Date = Date()) {
        guard let context, !isRetentionRunning, retention.isDue(now: now) else { return }
        retention.markRun(at: now)
        isRetentionRunning = true
        let job = RetentionJob(
            database: context.database,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory),
            policy: context.retention
        )
        Task {
            defer { isRetentionRunning = false }
            do {
                let report = try await Task.detached { try job.run() }.value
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
