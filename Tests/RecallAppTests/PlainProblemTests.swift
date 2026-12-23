import Foundation
import RecallStorage
import Security
import Testing

@testable import RecallApp
@testable import RecallKit

struct PlainProblemTests {
    private static let full = StorageError.sqlite(code: 13, message: "database or disk is full")

    private static let cases: [(any Error, String)] = [
        (StorageError.sqlite(code: 13 | 1 << 8, message: "x"), "disk is full"),
        (CocoaError(.fileWriteOutOfSpace), "disk is full"),
        (POSIXError(.ENOSPC), "disk is full"),
        (StorageError.keyLockFailed(path: "/tmp/a", errno: ENOSPC), "disk is full"),
        (StorageError.upgradeBackupFailed(path: "/tmp/a", reason: "\(full)"), "disk is full"),
        (StorageError.upgradeBackupFailed(path: "/tmp/a", reason: "other"), "before an upgrade"),
        (StorageError.sqlite(code: 5, message: "database is locked"), "another copy of Recall"),
        (StorageError.lockWaitTimedOut(path: "/tmp/a", seconds: 9), "another copy of Recall"),
        (StorageError.databaseInUseDuringUpgrade(path: "/tmp/a"), "another copy of Recall"),
        (StorageError.sqlite(code: 6, message: "x"), "something went wrong"),
        (StorageError.sqlite(code: 8 | 4 << 8, message: "x"), "something went wrong"),
        (StorageError.sqlite(code: 8, message: "x"), "didn’t let it use a file"),
        (StorageError.sqlite(code: 14, message: "x"), "didn’t let it use a file"),
        (CocoaError(.fileWriteNoPermission), "didn’t let it use a file"),
        (StorageError.keyLockFailed(path: "/tmp/a", errno: EACCES), "didn’t let it use a file"),
        (StorageError.sqlite(code: 10 | 3 << 8, message: "disk I/O error"), "read or save"),
        (StorageError.sqlite(code: 11, message: "malformed"), "couldn’t read your saved history"),
        (StorageError.historyMissing(path: "/tmp/a"), "couldn’t find your original history"),
        (StartupRecovery.DatabaseChanged(), "couldn’t find your original history"),
        (StorageError.corruptRow("7"), "couldn’t read your saved history"),
        (StorageError.wrongKey, "right key"),
        (StorageError.badKeyLength(0), "right key"),
        (StorageError.keyNotAccepted(code: 7, message: "x"), "couldn’t open your history"),
        (StorageError.keyMissingForExistingDatabase(path: "/tmp/a"), "right key"),
        (EncryptedFileError.keyMissingForExistingMedia(path: "/tmp/a"), "right key"),
        (StorageError.keyNotSaved(name: "key"), "right key"),
        (StorageError.keychain(status: -25308), "its key in Keychain"),
        (StorageError.unknownSchemaVersion(99), "Update Recall."),
        (ConfigFileError(path: "/tmp/config.json", reason: "x"), "Don’t delete it"),
    ]

    private func running(_ error: any Error) -> MenuState {
        var state = MenuState()
        state.isDatabaseOpen = true
        state.lastTick = .failed("\(error)")
        return state
    }

    private func opening(_ error: any Error) -> MenuState {
        var state = MenuState()
        state.openFailure = "\(error)"
        return state
    }

    @Test func aFullDiskSaysWhatHelps() {
        #expect(
            StatusIconModel(state: running(Self.full)).tooltip
                == "Recall couldn’t save the screen’s text: your disk is full. Free up space on this disk to keep recording."
        )
        #expect(
            StatusIconModel(state: opening(Self.full)).tooltip
                == "Recall stopped: your disk is full. Free up space on this disk, then choose Retry in the Recall menu."
        )
    }

    @Test func theExactErrorStaysInStatus() {
        let state = running(Self.full)
        let exact = "SQLite error 13: database or disk is full"
        #expect(state.appStatus.message == exact)
        #expect(state.stateLine.hasPrefix("Error: your disk is full."))
        #expect(state.stateLine.hasSuffix("Details: " + exact))
    }

    @Test(arguments: cases)
    func likelyErrorsReadPlainly(error: any Error, words: String) {
        for state in [running(error), opening(error)] {
            let tooltip = StatusIconModel(state: state).tooltip
            let start =
                state.openFailure == nil
                ? "Recall couldn’t save the screen’s text: " : "Recall stopped: "
            #expect(tooltip.hasPrefix(start) && tooltip.contains(words))
            for technical in ["SQLite", "Domain=", "/tmp/", "error "] {
                #expect(!tooltip.contains(technical))
            }
            #expect(tooltip.contains("choose Retry") == false || state.canRetryStartup)
            #expect(state.appStatus.message == "\(error)")
            #expect(state.stateLine.contains("\(error)"))
            #expect(!state.stateLine.contains("Check Settings"))
        }
    }

    @Test(arguments: [errSecUserCanceled, errSecAuthFailed])
    func denyingTheKeySaysHowToBeAskedAgain(status: OSStatus) {
        var state = opening(StorageError.keychain(status: status))
        let words =
            "Recall stopped: it needs its key in Keychain to open your history. "
            + "Nothing was deleted. Choose Retry in the Recall menu. When macOS asks, type "
            + "your Mac’s login password and choose Always Allow if it’s offered."
        #expect(StatusIconModel(state: state).tooltip == words)
        let advice =
            words + " If you moved to a new Mac, check that your old data folder is in place first."
        #expect(state.historyUnavailable == advice)
        #expect(state.menuStatus == "Keychain Access Needed")
        #expect(state.menuWarning?.action == .retry)
        #expect(state.appStatus.message == "Keychain error \(status).")
        state.quitCleanupPending = true
        #expect(state.historyUnavailable == advice)
    }

    @Test func otherKeychainErrorsDoNotBlameDeny() {
        let state = opening(StorageError.keychain(status: errSecInteractionNotAllowed))
        #expect(state.historyUnavailable == MenuState.preserveHistory)
        #expect(state.menuStatus == "Database Unavailable")
    }

    @Test func aMissingHistoryWarnsBeforeRetry() {
        let error = StorageError.historyMissing(path: "/tmp/a")
        #expect(StatusIconModel(state: opening(error)).tooltip.contains("Don’t choose Retry yet"))
        #expect(!StatusIconModel(state: running(error)).tooltip.contains("Retry"))
    }

    @Test func anUnknownErrorPointsToStatus() {
        let state = running(StorageError.sqlite(code: 1, message: "no such table: x"))
        #expect(
            StatusIconModel(state: state).tooltip
                == "Recall couldn’t save the screen’s text: something went wrong. Check Settings → Status."
        )
        #expect(state.stateLine == "Error: SQLite error 1: no such table: x")
    }

    @Test func messagesAlreadyWrittenForPeopleStay() {
        var lost = MenuState()
        lost.markDatabaseLost()
        #expect(
            StatusIconModel(state: lost).tooltip == "Recall stopped: " + MenuState.databaseChanged
        )
        #expect(lost.stateLine == "Error: " + MenuState.databaseChanged)
        var pause = opening(InitialCaptureError.pauseNotConfirmed)
        pause.initialPauseUnconfirmed = true
        #expect(
            StatusIconModel(state: pause).tooltip
                == "Recall stopped: \(InitialCaptureError.pauseNotConfirmed)"
        )
        var cleanup = MenuState()
        cleanup.quitCleanupPending = true
        #expect(
            StatusIconModel(state: cleanup).tooltip
                == "Recall stopped: Recording stopped. Remote cleanup pending."
        )
    }
}
