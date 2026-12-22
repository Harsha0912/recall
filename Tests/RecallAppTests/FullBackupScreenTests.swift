import AppKit
import Foundation
import RecallKit
import Testing

@testable import RecallApp
@testable import RecallStorage

private let day = Date(timeIntervalSince1970: 1_800_000_000)
private let hour: TimeInterval = 60 * 60

@MainActor
private final class Calls {
    var signIns = 0
    var codes: [RecoveryCode] = []
    var failure: (any Error)?
    var isBackupOn = false

    func signIn() throws {
        signIns += 1
        if let failure { throw failure }
    }

    func use(_ code: RecoveryCode) throws {
        if let failure { throw failure }
        codes.append(code)
    }
}

private func buttons(_ entries: [MenuEntry]) -> [MenuButton] {
    entries.compactMap { if case .button(let button) = $0 { button } else { nil } }
}

private func status(_ change: (inout FullBackupStatus) -> Void = { _ in }) -> FullBackupStatus {
    var status = FullBackupStatus()
    status.isOn = true
    status.turnedOnAt = day
    status.lastFinishedAt = day
    change(&status)
    return status
}

@MainActor @Suite struct FullBackupScreenTests {
    private func setup(_ calls: Calls) -> FullBackupSetup {
        FullBackupSetup(
            signIn: { try calls.signIn() },
            turnOn: { try calls.use($0) },
            copyCode: { _ in true }
        )
    }

    @Test func backupTurnsOnOnlyAfterTheSavedCodeIsTyped() async {
        let calls = Calls()
        let model = setup(calls)
        await model.confirm()
        model.savedCode()
        #expect(model.step == .intro)
        await model.start()
        #expect(model.step == .code)
        model.savedCode()
        #expect(model.step == .confirm)

        model.typed = "not a code"
        await model.confirm()
        #expect(model.step == .confirm && model.problem != nil)
        model.typed = RecoveryCode().text
        await model.confirm()
        #expect(model.step == .confirm)
        #expect(model.problem == "That’s a different code. Check your saved copy.")
        #expect(calls.codes.isEmpty)

        model.typed = model.code.text.lowercased()
        await model.confirm()
        #expect(model.step == .done)
        #expect(calls.codes == [model.code])
        #expect(model.typed.isEmpty)
    }

    @Test func aFailedStepSaysTheBackupIsStillOff() async {
        let calls = Calls()
        let model = setup(calls)
        let address = "https://www.googleapis.com/upload?upload_id=secret"
        calls.failure = URLError(
            .timedOut,
            userInfo: [NSURLErrorFailingURLStringErrorKey: address]
        )
        await model.start()
        #expect(model.step == .intro)
        #expect(model.problem?.contains("secret") == false)

        calls.failure = nil
        await model.start()
        model.savedCode()
        model.typed = model.code.text
        calls.failure = FullBackupError.alreadyOn
        await model.confirm()
        #expect(model.step == .confirm)
        #expect(model.problem?.hasPrefix("The backup is still off.") == true)
        #expect(calls.codes.isEmpty)
    }

    @Test func restoringAsksWhichHistoryAndThenWhetherToBackUp() async throws {
        let calls = Calls()
        let choices = [
            BackupChoice(id: UUID(), madeAt: day, bytes: 10),
            BackupChoice(id: UUID(), madeAt: day, bytes: 20),
        ]
        let code = RecoveryCode()
        let model = FullRestoreModel(
            signIn: { try calls.signIn() },
            restore: { typed, choice in
                guard typed == code else { throw RecoveryKeysError.wrongCode }
                guard choice != nil else {
                    throw HistoryBackupError.severalHistories(choices, unreadable: 1)
                }
                return RestoredHistory(madeAt: day, bytes: 20, deletionsReplayed: 1)
            },
            keepBackingUp: { try calls.use($0) }
        )
        await model.start()
        model.typed = RecoveryCode().text
        await model.useCode()
        #expect(model.step == .code)
        #expect(model.problem == RecoveryKeysError.wrongCode.description)
        #expect(!model.hasRestored)

        model.typed = code.text
        await model.useCode()
        #expect(model.step == .choosing(choices, unreadable: 1))
        await model.choose(choices[1].id)
        #expect(model.hasRestored)
        #expect(calls.codes.isEmpty)

        calls.failure = DriveErrorStandIn()
        await model.finish(keepingBackup: true)
        #expect(model.problem?.hasPrefix("Your history is back, but the backup is off.") == true)
        #expect(model.hasRestored)
        calls.failure = nil
        await model.finish(keepingBackup: true)
        #expect(model.step == .finished(isBackingUp: true))
        #expect(calls.codes == [code])
    }

    @Test func aBackupThatIsStillOnAfterOnlyTheKeysCameBackIsNotCalledOff() async {
        let restored = RestoredHistory(madeAt: nil, bytes: 1)
        for isOn in [true, false] {
            let model = FullRestoreModel(
                signIn: {},
                restore: { _, _ in restored },
                keepBackingUp: { _ in },
                settings: { RestoreSettings(hasBackup: true, isBackupOn: isOn) }
            )
            await model.start()
            model.typed = RecoveryCode().text
            await model.useCode()
            #expect(model.step == (isOn ? .stillOn(restored) : .done(restored)))
            #expect(model.hasRestored)
            #expect(!model.turnedOffBackup)
        }
    }

    @Test func aRestoreSaysThatItTurnedOffAnEarlierBackup() async {
        for wasOn in [false, true] {
            let calls = Calls()
            calls.isBackupOn = wasOn
            calls.failure = DriveErrorStandIn()
            let model = FullRestoreModel(
                signIn: {},
                restore: { _, _ in
                    calls.isBackupOn = false
                    if let failure = calls.failure { throw failure }
                    return RestoredHistory(madeAt: day, bytes: 1)
                },
                keepBackingUp: { try calls.use($0) },
                settings: {
                    RestoreSettings(hasBackup: calls.isBackupOn, isBackupOn: calls.isBackupOn)
                }
            )
            await model.start()
            model.typed = RecoveryCode().text
            await model.useCode()
            #expect(!model.hasRestored)
            calls.failure = nil
            await model.useCode()
            #expect(model.hasRestored)
            #expect(model.turnedOffBackup == wasOn)
        }
    }

    @Test func aRestoreReadsTheSettingsThatAreReallyThere() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-restore-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(FullBackupState.fileName)
        #expect(RestoreSettings(in: folder) == RestoreSettings())
        for isTurningOff in [false, true] {
            let state =
                """
                {"id":"\(UUID().uuidString)","account":"a","lockedKeys":"","turnedOnAt":0,
                "driveIsNearlyFull":false,"isTurningOff":\(isTurningOff)}
                """
            try Data(state.utf8).write(to: file)
            let shown = RestoreSettings(in: folder)
            #expect(shown == RestoreSettings(hasBackup: true, isBackupOn: !isTurningOff))
        }
        try Data("{".utf8).write(to: file)
        try GoogleDriveSwitch.set(true, in: folder)
        #expect(
            RestoreSettings(in: folder) == RestoreSettings(hasBackup: true, keepsRecordings: true)
        )
    }

    @Test func aRestoreOnlySaysRecordingsKeepGoingWhenTheyDo() {
        for keeps in [false, true] {
            let question = FullRestoreView.question(keepsRecordings: keeps)
            let leftOff = FullRestoreView.leftOff(keepsRecordings: keeps)
            #expect(question.contains("still go to Google Drive") == keeps)
            #expect(leftOff.contains("still go to Google Drive") == keeps)
            #expect(leftOff.contains("Text and database backups are off"))
        }
    }

    @Test func aRestoredMacCanLeaveTheBackupOff() async {
        let calls = Calls()
        let model = FullRestoreModel(
            signIn: {},
            restore: { _, _ in RestoredHistory(madeAt: day, bytes: 1) },
            keepBackingUp: { try calls.use($0) }
        )
        await model.start()
        model.typed = RecoveryCode().text
        await model.useCode()
        await model.finish(keepingBackup: false)
        #expect(model.step == .finished(isBackingUp: false))
        #expect(calls.codes.isEmpty)
    }

    @Test func theCopiedCodeIsHiddenFromClipboardHistoryAndCleared() async throws {
        let board = NSPasteboard(name: .init("recall-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let clipboard = SecretClipboard(board: board)
        #expect(clipboard.copy("SECRET", lifetime: .milliseconds(50)))
        #expect(board.string(forType: .string) == "SECRET")
        #expect(board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true)
        for _ in 0..<200 where board.string(forType: .string) != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(board.string(forType: .string) == nil)

        #expect(clipboard.copy("SECRET", lifetime: .milliseconds(50)))
        board.clearContents()
        board.setString("mine", forType: .string)
        await clipboard.expiry?.value
        clipboard.clear()
        #expect(board.string(forType: .string) == "mine")

        #expect(clipboard.copy("SECRET", lifetime: .seconds(600)))
        clipboard.clear()
        #expect(board.string(forType: .string) == nil)
    }

    @Test func theCodeWindowAsksToStayOutOfScreenSharing() {
        let window = FullBackupWindow.makeWindow(
            title: "Back Up Everything",
            view: FullBackupSetupView(model: setup(Calls()), onClose: {})
        )
        #expect(window.sharingType == .none)
    }
}

private struct DriveErrorStandIn: Error {}

@Suite struct FullBackupStatusTests {
    @Test func whileItIsOffTheAppSaysWhatStaysHere() {
        let lines = FullBackupStatus().lines(now: day)
        #expect(lines == [FullBackupStatus.whenOff, FullBackupStatus.whatWouldGo])
        #expect(FullBackupStatus().menuWarning == nil)
        for word in ["screen text", "transcripts", "database", "settings", "video and audio"] {
            #expect(FullBackupStatus.whatGoes.contains(word))
            #expect(FullBackupStatus.whatWouldGo.contains(word))
        }
    }

    @Test func whileItIsOnTheOfflineGapIsAlwaysSaid() {
        for state in [status(), status { $0.isRunning = true }, status { $0.lastFinishedAt = nil }]
        {
            #expect(state.lines(now: day).last == FullBackupStatus.offlineGap)
            #expect(state.lines(now: day).contains(FullBackupStatus.whatGoes))
        }
        #expect(
            status { $0.lastFinishedAt = nil }.lines(now: day).contains {
                $0.contains("hasn’t finished yet")
            }
        )
    }

    @Test func aFinishedBackupDoesNotHideRecordingsThatAreNotThereYet() {
        func lines(_ recordings: RecordingsOnDrive?) -> String {
            status { $0.recordings = recordings }.lines(now: day).joined(separator: "\n")
        }
        #expect(lines(nil).contains("hasn’t been able to check your recordings"))
        #expect(!lines(nil).contains("All video and audio"))
        let when = day.formatted(date: .abbreviated, time: .shortened)
        let all = "All video and audio that finished before \(when) is in this Google account."
        #expect(lines(.init(count: .init(), through: day)).contains(all))
        #expect(
            lines(.init(count: .init(waiting: 1), through: day)).contains(
                "1 recording isn’t safely on"
            )
        )
        let many = lines(.init(count: .init(waiting: 2_900), through: day, lastTryFailed: true))
        #expect(many.contains("2900 recordings aren’t safely on"))
        #expect(many.contains("had problems"))
        #expect(!many.contains("All video and audio"))
        let elsewhere = lines(.init(count: .init(missing: 12), through: day))
        #expect(elsewhere.contains("12 older recordings won’t play after a restore"))
        #expect(!elsewhere.contains("All video and audio"))
        #expect(elsewhere.contains("All other video and audio that finished before \(when) is in"))
        let both = lines(.init(count: .init(waiting: 1, missing: 12), through: day))
        #expect(!both.contains("is in this Google account."))
    }

    @Test func aCountIsNotShownOnceTheSignInHasEnded() throws {
        let state = try JSONDecoder().decode(
            FullBackupState.self,
            from: Data(
                """
                {"id":"\(UUID().uuidString)","account":"a","lockedKeys":"","turnedOnAt":0,
                "driveIsNearlyFull":false,"isTurningOff":false}
                """.utf8
            )
        )
        for needsSignIn in [false, true] {
            let shown = FullBackupStatus(
                state,
                isRunning: false,
                needsSignIn: needsSignIn,
                deletionsWaiting: false,
                recordings: .init(count: .init(), through: day),
                now: day
            )
            #expect((shown.recordings == nil) == needsSignIn)
        }
    }

    @Test func aBackupThatStoppedOrADriveThatFillsUpIsSaid() {
        let stopped = status { $0.isStale = true }
        #expect(stopped.menuWarning == "Backup Has Stopped")
        #expect(
            stopped.lines(now: day.addingTimeInterval(97 * hour))
                .contains("No backup has finished for 4 days.")
        )
        let full = status { $0.driveIsNearlyFull = true }
        #expect(full.menuWarning == "Google Drive Is Almost Full")
        #expect(full.lines(now: day).contains { $0.contains("almost full") })
        #expect(status { $0.needsSignIn = true }.menuWarning == "Backup Needs Google Sign-In")
        #expect(status { $0.isUnreadable = true }.menuWarning == "Backup Needs Attention")
        #expect(status().menuWarning == nil)
    }

    @Test func turningOffSaysTheLastBackupIsStillThere() {
        let state = status {
            $0.isOn = false
            $0.isTurningOff = true
            $0.isStale = true
            $0.problem = "Recall could not reach Google Drive."
        }
        #expect(state.menuWarning == nil)
        #expect(state.lines(now: day).first?.hasPrefix("Turning off.") == true)
        #expect(state.lines(now: day).last == "Last try: Recall could not reach Google Drive.")
    }

    @Test func settingsOffersOnlyWhatWorks() {
        let off = SettingsSection.fullBackupEntries(FullBackupStatus(), isDatabaseOpen: true)
        #expect(buttons(off).map(\.action) == [.toggleFullBackup])
        #expect(buttons(off).first?.isChecked == false)

        let on = SettingsSection.fullBackupEntries(status(), isDatabaseOpen: true)
        #expect(buttons(on).map(\.action) == [.toggleFullBackup, .backUpNow])
        #expect(buttons(on).allSatisfy { $0.isEnabled })
        let running = status { $0.isRunning = true }
        #expect(
            buttons(SettingsSection.fullBackupEntries(running, isDatabaseOpen: true))
                .last?.isEnabled == false
        )

        var unreadable = FullBackupStatus()
        unreadable.isUnreadable = true
        let broken = SettingsSection.fullBackupEntries(unreadable, isDatabaseOpen: true)
        #expect(buttons(broken).map(\.action) == [.toggleFullBackup])
        #expect(buttons(broken).first?.isEnabled == true)
        #expect(buttons(broken).first?.isChecked == true)

        let closed = SettingsSection.fullBackupEntries(FullBackupStatus(), isDatabaseOpen: false)
        #expect(buttons(closed).map(\.action) == [.toggleFullBackup, .restoreFromDrive])
        #expect(buttons(closed).map(\.isEnabled) == [false, true])
    }

    @Test func withoutAGoogleClientNothingAboutBackupIsShown() {
        let state = MenuState()
        #expect(state.fullBackup == nil)
        let actions = buttons(SettingsSection.storage.entries(for: state)).map(\.action)
        #expect(!actions.contains(.toggleFullBackup) && !actions.contains(.restoreFromDrive))
    }

    @Test func theMenuLeadsToStorageWhenBackupsStop() {
        var state = MenuState()
        state.lastTick = .recording
        state.isDatabaseOpen = true
        state.fullBackup = status { $0.isStale = true }
        #expect(state.menuWarning?.title == "Backup Has Stopped…")
        #expect(state.menuWarning?.action == .settings(.storage))
    }
}

@Suite struct RestoreChoiceTests {
    @Test func recallStartsOnceTheWelcomeWindowCloses() {
        var choice = RestoreChoice(isWaiting: true)
        let first = choice.welcomeClosed()
        #expect(first)
        #expect(!choice.isWaiting)
        let second = choice.welcomeClosed()
        #expect(!second)
    }

    @Test func cancellingARestoreAfterClosingWelcomeStillStartsRecall() {
        var choice = RestoreChoice(isWaiting: true)
        choice.restoreOpened()
        let first = choice.welcomeClosed()
        #expect(!first)
        #expect(choice.isWaiting)
        let second = choice.restoreClosed()
        #expect(second)
        #expect(!choice.isWaiting)
    }

    @Test func cancellingARestoreWithWelcomeOpenKeepsWaiting() {
        var choice = RestoreChoice(isWaiting: true)
        choice.restoreOpened()
        let first = choice.restoreClosed()
        #expect(!first)
        #expect(choice.isWaiting)
        choice.restoreOpened()
        let second = choice.restoreClosed()
        #expect(!second)
        let third = choice.welcomeClosed()
        #expect(third)
    }

    @Test func aRestoredHistoryIsStartedByTheRestoreAlone() {
        var choice = RestoreChoice(isWaiting: true)
        choice.restoreOpened()
        #expect(choice.isRestoring)
        choice.historyIsBack()
        #expect(!choice.isRestoring)
        let first = choice.restoreClosed()
        #expect(!first)
        let second = choice.welcomeClosed()
        #expect(!second)
    }

    @Test func aMacWithAHistoryNeverWaits() {
        var choice = RestoreChoice()
        #expect(!choice.isWaiting)
        let first = choice.welcomeClosed()
        #expect(!first)
        choice.restoreOpened()
        let second = choice.restoreClosed()
        #expect(!second)
    }

    @MainActor @Test func aRestoreClearsTheOldFailureBeforeItStarts() {
        let controller = AppController(
            control: RecordingControl(
                dataDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("recall-restored-\(UUID().uuidString)")
            )
        )
        controller.update { $0.markDatabaseLost() }
        #expect(controller.state.historyUnavailable != nil)
        var starts = 0
        controller.openRestoredHistory {
            starts += 1
            #expect(controller.state.openFailure == nil)
            #expect(!controller.state.databaseLost)
            #expect(controller.state.historyUnavailable == nil)
        }
        #expect(starts == 1)
        controller.update { $0.openFailure = "no key" }
        #expect(controller.state.canRetryStartup)
    }
}
