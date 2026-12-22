import AppKit
import RecallCore
import RecallDrive
import RecallKit
import RecallStorage

extension AppDelegate {
    nonisolated static let fullBackupRetry: TimeInterval = 15 * 60
    nonisolated static let deletionRetry: TimeInterval = 60
    nonisolated static let nextRecordings: TimeInterval = 2 * 60
    static let removeRecordingsFirst =
        "Turn off Back Up Everything first. It needs your recordings on Google Drive too."

    var fullBackupState: FullBackupState? {
        try? FullBackupState.load(in: dataDirectory)
    }

    var isFullBackupOn: Bool {
        FileManager.default.fileExists(
            atPath: dataDirectory.appendingPathComponent(FullBackupState.fileName).path
        )
    }

    func refreshFullBackup(now: Date = Date()) async {
        guard let session = googleDrive?.session else { return }
        var status = FullBackupStatus()
        do {
            let state = try FullBackupState.load(in: dataDirectory)
            let signedIn = (try? await session.isSignedIn()) == true
            let database = context?.database
            let waiting = await Task.detached {
                (try? database?.hasDeletionsWaitingForBackup()) == true
            }.value
            status = FullBackupStatus(
                state,
                isRunning: isFullBackupRunning,
                needsSignIn: !signedIn,
                deletionsWaiting: waiting,
                recordings: recordingsOnDrive,
                now: now
            )
        } catch {
            status.isUnreadable = true
        }
        if controller.state.fullBackup != status {
            controller.update { $0.fullBackup = status }
        }
    }

    private func keepRecordingsWithFullBackup() {
        guard !keepsOldMediaOnGoogleDrive, fullBackupState?.isTurningOff == false else { return }
        do {
            try GoogleDriveSwitch.set(true, in: dataDirectory)
        } catch {
            logger.error("full backup: could not turn on recordings")
        }
    }

    func runFullBackupIfDue(now: Date = Date()) {
        guard isFullBackupOn, !isFullBackupRunning, !isSendingDeletions,
            fullBackupTries.isDue(now: now),
            let context, let session = googleDrive?.session
        else { return }
        fullBackupTries.markRun(at: now)
        keepRecordingsWithFullBackup()
        isFullBackupRunning = true
        let database = context.database
        let directory = context.dataDirectory
        Task {
            await refreshFullBackup()
            do {
                try await Task.detached(priority: .utility) {
                    guard let state = try FullBackupState.load(in: directory),
                        try await session.isSignedIn()
                    else { return }
                    let backup = try FullBackup.live(
                        database: database,
                        dataDirectory: directory,
                        session: session
                    )
                    if state.isTurningOff {
                        _ = try await backup.turnOff()
                    } else if try backup.isDue() {
                        try await backup.run()
                    }
                }.value
            } catch {
                logger.error("full backup: \(FullBackup.plainText(error), privacy: .public)")
            }
            isFullBackupRunning = false
            await refreshFullBackup()
        }
    }

    func sendDeletionsIfDue(now: Date = Date()) {
        guard isFullBackupOn, !isFullBackupRunning, !isSendingDeletions,
            deletionTries.isDue(now: now), let context, let session = googleDrive?.session
        else { return }
        deletionTries.markRun(at: now)
        isSendingDeletions = true
        let database = context.database
        let directory = context.dataDirectory
        let sent = sentDeletion
        Task {
            defer { isSendingDeletions = false }
            do {
                sentDeletion = try await Task.detached(priority: .utility) {
                    guard let newest = try database.newestDeletionWaiting(), newest != sent,
                        try await session.isSignedIn()
                    else { return sent }
                    try await FullBackup.live(
                        database: database,
                        dataDirectory: directory,
                        session: session
                    ).sendDeletions()
                    return newest
                }.value
            } catch {
                logger.error("full backup: \(FullBackup.plainText(error), privacy: .public)")
            }
        }
    }

    func forgetRecordingsCount() {
        recordingsRound += 1
        recordingsOnDrive = nil
        googleBackUp = RetentionSchedule(interval: Self.googleBackUpInterval)
    }

    func countRecordings(
        _ archiver: MediaArchiver,
        _ database: RecallDatabase,
        _ cutoff: Date,
        round: Int,
        sent: Int,
        failed: Bool
    ) async {
        guard isFullBackupOn else { return }
        let count = await Task.detached(priority: .utility) {
            try? await archiver.count(in: database, finishedBefore: cutoff)
        }.value
        guard round == recordingsRound else { return }
        recordingsOnDrive = count.map {
            RecordingsOnDrive(count: $0, through: cutoff, lastTryFailed: failed)
        }
        if let count, count.waiting > 0, sent > 0, !failed {
            googleBackUp = RetentionSchedule(interval: Self.nextRecordings)
            googleBackUp.markRun(at: Date())
        }
        await refreshFullBackup()
    }

    nonisolated static var deletionSchedule: RetentionSchedule {
        RetentionSchedule(interval: deletionRetry)
    }

    nonisolated static var fullBackupSchedule: RetentionSchedule {
        RetentionSchedule(interval: fullBackupRetry)
    }

    func backUpNow() {
        guard isFullBackupOn, !isFullBackupRunning else { return }
        do {
            try FullBackup.askForBackup(in: dataDirectory)
        } catch {
            tell("Recall couldn’t start a backup", FullBackup.plainText(error))
            return
        }
        googleBackUp = RetentionSchedule(interval: Self.googleBackUpInterval)
        backUpSoon()
    }

    func backUpSoon() {
        fullBackupTries = Self.fullBackupSchedule
        runFullBackupIfDue()
    }

    func toggleFullBackup() {
        if controller.state.fullBackup?.isUnreadable == true {
            askToForgetUnreadableBackup()
        } else if isFullBackupOn {
            askToTurnOffFullBackup()
        } else {
            showFullBackupSetup()
        }
    }

    private func showFullBackupSetup() {
        guard let drive = googleDrive, let context else { return }
        guard !isTurningOffGoogleDrive else {
            tell(
                "Recall is still turning off Google Drive",
                "Try again when it’s done with your recordings."
            )
            return
        }
        guard !fullBackupWindow.isOpen else { return fullBackupWindow.bringForward() }
        let session = drive.session
        let hadRecordings = keepsOldMediaOnGoogleDrive
        let model = FullBackupSetup(
            signIn: { [weak self] in try await self?.signInIfNeeded(drive.client, session) },
            turnOn: { [weak self] code in
                try await self?.turnOnFullBackup(code, context.database, session)
            },
            copyCode: { [secretClipboard] in secretClipboard.copy($0) }
        )
        fullBackupWindow.show(
            title: "Back Up Everything",
            mayClose: { !model.isBusy || model.step == .signingIn },
            onClose: { [weak self] in
                self?.googleSignIn?.cancel()
                guard let self, model.step != .done, !hadRecordings else { return }
                Task {
                    guard !self.isFullBackupOn, !self.keepsOldMediaOnGoogleDrive else { return }
                    try? await session.signOut()
                    self.forgetRecordingsCount()
                    await self.showGoogleDrive(note: nil)
                }
            }
        ) { close in FullBackupSetupView(model: model, onClose: close) }
    }

    private func turnOnFullBackup(
        _ code: RecoveryCode,
        _ database: RecallDatabase,
        _ session: DriveSession
    ) async throws {
        let directory = dataDirectory
        let turnOn = { @Sendable (leavingOldBackup: Bool) in
            try await FullBackup.live(
                database: database,
                dataDirectory: directory,
                session: session
            ).turnOn(code: code, leavingOldBackup: leavingOldBackup)
        }
        let earlier = fullBackupState?.id
        do {
            try await Task.detached { try await turnOn(false) }.value
        } catch let error as FullBackupError where error == .restoredFromElsewhere {
            guard mayLeaveOldBackup() else { throw error }
            try await Task.detached { try await turnOn(true) }.value
        } catch {
            guard let now = fullBackupState, now.id != earlier, !now.isTurningOff else {
                throw error
            }
        }
        keepRecordingsWithFullBackup()
        forgetRecordingsCount()
        logger.log("full backup: turned on")
        await showGoogleDrive(note: nil)
        await refreshFullBackup()
        backUpSoon()
    }

    private func mayLeaveOldBackup() -> Bool {
        let alert = NSAlert()
        alert.messageText = "This history came from a backup in another place"
        alert.informativeText =
            "That backup isn’t in the Google account you’re signed in to. If you use this account, "
            + "Recall can’t remove the other backup or anything you’ve deleted since from it. "
            + "Someone with that backup and its recovery code could restore them."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Use This Account").hasDestructiveAction = true
        return show(alert) == .alertSecondButtonReturn
    }

    private func signInIfNeeded(_ client: GoogleClient, _ session: DriveSession) async throws {
        guard try await !session.isSignedIn() else { return }
        guard googleSignIn == nil else { throw CancellationError() }
        let work = Task { try await signIn(client, session) }
        googleSignIn = Task {
            await withTaskCancellationHandler {
                _ = await work.result
            } onCancel: {
                work.cancel()
            }
        }
        defer { googleSignIn = nil }
        try await work.value
    }

    private func askToTurnOffFullBackup() {
        let alert = NSAlert()
        alert.messageText = "Turn off Back Up Everything?"
        alert.informativeText =
            "Recall stops sending backups and removes the last one from Google Drive. Your "
            + "history on this Mac isn’t touched. If you lose this Mac after that, your history "
            + "can’t be restored.\n\nVideo and audio already on Google Drive stay there. "
            + FullBackupStatus.recordingsContinue
        alert.addButton(withTitle: "Turn Off and Remove Backup").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard show(alert) == .alertFirstButtonReturn else { return }
        turnOffFullBackup()
    }

    private enum TurnOff { case removing, evenIfNotFound, withoutRemoving, unreadable }

    private func turnOffFullBackup(_ way: TurnOff = .removing) {
        guard let context, let session = googleDrive?.session else { return }
        let database = context.database
        let directory = context.dataDirectory
        Task {
            do {
                let left = try await Task.detached { () -> Int in
                    let backup = try FullBackup.live(
                        database: database,
                        dataDirectory: directory,
                        session: session
                    )
                    switch way {
                    case .removing: return try await backup.turnOff()
                    case .evenIfNotFound: return try await backup.turnOff(evenIfNotFound: true)
                    case .withoutRemoving:
                        try await backup.turnOffWithoutRemoving()
                        return 0
                    case .unreadable:
                        try await backup.turnOffUnreadable()
                        return 0
                    }
                }.value
                forgetRecordingsCount()
                logger.log("full backup: turned off")
                await refreshFullBackup()
                if left > 0 {
                    tell(
                        "The backup is off",
                        left == 1
                            ? "One other Recall backup is still in this Google Drive. This Mac "
                                + "didn’t make it, so Recall left it there."
                            : "\(left) other Recall backups are still in this Google Drive. This "
                                + "Mac didn’t make them, so Recall left them there."
                    )
                }
            } catch let error as FullBackupError where error == .off {
                await refreshFullBackup()
            } catch HistoryBackupError.backupNotFound {
                await refreshFullBackup()
                askAboutMissingBackup()
            } catch HistoryBackupError.anotherIsRunning {
                await refreshFullBackup()
                fullBackupTries = Self.fullBackupSchedule
            } catch let error as FullBackupError where error == .otherAccount {
                await refreshFullBackup()
                askAboutUnreachableDrive("\(error)")
            } catch let error as DriveError where error == .signedOut {
                await refreshFullBackup()
                askAboutUnreachableDrive("\(error)")
            } catch {
                await refreshFullBackup()
                let reason = FullBackup.plainText(error)
                guard fullBackupState?.isTurningOff == true else {
                    tell(
                        "Recall couldn’t turn off the backup",
                        "It may still be on, and nothing was removed. Try again.\n\n\(reason)"
                    )
                    return
                }
                tell(
                    "Backups have stopped",
                    "Recall couldn’t remove the last one from Google Drive yet, and keeps "
                        + "trying while it runs.\n\n\(reason)"
                )
            }
        }
    }

    private func askToForgetUnreadableBackup() {
        let alert = NSAlert()
        alert.messageText = "Turn off the backup without removing it?"
        alert.informativeText =
            "Recall can’t read its backup settings, so it can’t find the last backup to remove it. "
            + "The encrypted copy stays on Google Drive. Someone with that Google account and your "
            + "recovery code could still restore it. After this you can turn the backup on again "
            + "with a new code."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Turn Off").hasDestructiveAction = true
        guard show(alert) == .alertSecondButtonReturn else { return }
        turnOffFullBackup(.unreadable)
    }

    private func askAboutMissingBackup() {
        let alert = NSAlert()
        alert.messageText = "Recall can’t find the backup"
        alert.informativeText =
            "It may already be gone from Google Drive. If a copy still exists somewhere, Recall "
            + "can’t remove it after this, and someone with your recovery code could restore it, "
            + "including history you deleted since."
        alert.addButton(withTitle: "Keep Trying")
        alert.addButton(withTitle: "Turn Off Anyway").hasDestructiveAction = true
        guard show(alert) == .alertSecondButtonReturn else { return }
        turnOffFullBackup(.evenIfNotFound)
    }

    private func askAboutUnreachableDrive(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = "Backups have stopped, but the last one is still on Google Drive"
        alert.informativeText =
            "\(reason)\n\nSign in again so Recall can remove it. If you can’t, you can leave the "
            + "encrypted copy there. Someone with that Google account and your recovery code "
            + "could still restore it."
        alert.addButton(withTitle: "Sign In Again…")
        alert.addButton(withTitle: "Leave the Copy There").hasDestructiveAction = true
        alert.addButton(withTitle: "Not Now")
        switch show(alert) {
        case .alertFirstButtonReturn: signInToGoogleDriveAgain()
        case .alertSecondButtonReturn: turnOffFullBackup(.withoutRemoving)
        default: break
        }
    }

    func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "OK")
        show(alert)
    }

    @discardableResult
    private func show(_ alert: NSAlert) -> NSApplication.ModalResponse {
        NSApp.activate()
        return alert.runModal()
    }
}

extension AppDelegate {
    func holdForRestoreChoice() -> Bool {
        guard googleDrive != nil, OnboardingRecord.load(from: dataDirectory) == nil else {
            return false
        }
        return FullRestore.isFreshMac(dataDirectory: dataDirectory)
    }

    func showRestore() {
        guard let drive = googleDrive, context == nil else { return }
        guard !fullBackupWindow.isOpen else { return fullBackupWindow.bringForward() }
        guard !isStarting else {
            tell("Recall is still opening", "Try again in a moment.")
            return
        }
        let session = drive.session
        let directory = dataDirectory
        let hadRecordings = keepsOldMediaOnGoogleDrive
        restoreChoice.restoreOpened()
        let model = FullRestoreModel(
            signIn: { [weak self] in try await self?.signInIfNeeded(drive.client, session) },
            restore: { code, choice in
                try await Task.detached {
                    try await FullRestore.live(dataDirectory: directory, session: session)
                        .run(code: code, choosing: choice)
                }.value
            },
            keepBackingUp: { [weak self] code in
                try await self?.openRestoredHistory()
                guard let self, let database = context?.database else {
                    throw RestoredHistoryNotOpen()
                }
                try await turnOnFullBackup(code, database, session)
            },
            hasBackupSettings: { [weak self] in self?.isFullBackupOn == true },
            isBackupOn: { [weak self] in self?.fullBackupState?.isTurningOff == false }
        )
        fullBackupWindow.show(
            title: "Restore",
            mayClose: { !model.isBusy || model.step == .signingIn },
            onClose: { [weak self] in
                guard let self else { return }
                googleSignIn?.cancel()
                guard model.hasRestored else {
                    if restoreChoice.restoreClosed() { start() }
                    guard !hadRecordings else { return }
                    Task {
                        guard !self.keepsOldMediaOnGoogleDrive else { return }
                        try? await session.signOut()
                        self.forgetRecordingsCount()
                        await self.showGoogleDrive(note: nil)
                    }
                    return
                }
                restoreChoice.historyIsBack()
                _ = restoreChoice.restoreClosed()
                startRestoredHistory()
                Task { await self.showGoogleDrive(note: nil) }
            }
        ) { close in FullRestoreView(model: model, onClose: close) }
    }

    private func startRestoredHistory() {
        guard context == nil, !isStarting else { return }
        if OnboardingRecord.load(from: dataDirectory) == nil {
            _ = try? RecordingControl(dataDirectory: dataDirectory).update {
                $0.paused = true
                $0.pausedUntil = nil
            }
        }
        controller.openRestoredHistory { start() }
    }

    private func openRestoredHistory() async throws {
        restoreChoice.historyIsBack()
        startRestoredHistory()
        for _ in 0..<600 {
            if context != nil { return }
            if controller.state.openFailure != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw RestoredHistoryNotOpen()
    }
}

struct RestoredHistoryNotOpen: Error, CustomStringConvertible {
    var description: String {
        "Recall couldn’t open the restored history yet. Quit and reopen Recall, then turn on the "
            + "backup in Settings → Storage."
    }
}
