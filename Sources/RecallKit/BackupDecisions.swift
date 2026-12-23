import Foundation
import RecallDrive
import RecallStorage

package enum GoogleConnection {
    @MainActor
    package static func open(
        again: Bool = false,
        isSignedIn: @MainActor () async throws -> Bool,
        signIn: @MainActor () async throws -> Void,
        account: @MainActor () async throws -> DriveAccount,
        isStillWanted: @MainActor () -> Bool = { true }
    ) async throws -> DriveAccount {
        let found = try await find(again, isSignedIn, signIn, account)
        guard isStillWanted() else { throw CancellationError() }
        return found
    }

    @MainActor
    private static func find(
        _ again: Bool,
        _ isSignedIn: @MainActor () async throws -> Bool,
        _ signIn: @MainActor () async throws -> Void,
        _ account: @MainActor () async throws -> DriveAccount
    ) async throws -> DriveAccount {
        if !again, try await isSignedIn() {
            do {
                return try await account()
            } catch DriveError.signedOut {
                try Task.checkCancellation()
            }
        }
        try await signIn()
        return try await account()
    }

    package static func maySignOut(
        isBackupOn: Bool,
        keepsArchive: Bool,
        isWindowOpen: Bool,
        hasOlderBackup: Bool?
    ) -> Bool {
        !isBackupOn && !keepsArchive && !isWindowOpen && hasOlderBackup == false
    }
}

package enum TurnOffAnswer: Equatable, Sendable {
    case isOff, tryLater, backupNotFound
    case question(String)
    case unreachable(String)
    case cannotRemove(String)
    case failed(title: String, text: String)

    package init(_ error: any Error, isTurningOff: Bool, leaving state: FullBackupState? = nil) {
        let reason = FullBackup.plainText(error)
        switch error {
        case FullBackupError.off: self = .isOff
        case let error as FullBackupError where error.isAQuestion: self = .question(reason)
        case HistoryBackupError.backupNotFound: self = .backupNotFound
        case HistoryBackupError.anotherIsRunning: self = .tryLater
        case _ where state?.leavesCopy == true:
            self = .failed(
                title: "Backups have stopped",
                text: "Recall removes nothing more from Google Drive, as you chose. It couldn’t "
                    + "finish turning off yet, and keeps trying while it runs."
                    + (state?.isLeavingCopy == true
                        ? ""
                        : " " + FullBackupStatus.choiceIsNotSaved)
                    + "\n\n\(reason)"
            )
        case HistoryBackupError.tablesDamaged:
            self = .cannotRemove(
                [reason, FullBackupStatus.leavingTheCopy, FullBackupStatus.deletingTheCopyYourself]
                    .joined(separator: "\n\n")
            )
        case FullBackupError.otherAccount, DriveError.signedOut: self = .unreachable(reason)
        default:
            self =
                isTurningOff
                ? .failed(
                    title: "Backups have stopped",
                    text: "Recall couldn’t remove the last one from Google Drive yet, and keeps "
                        + "trying while it runs.\n\n\(reason)"
                )
                : .failed(
                    title: "Recall couldn’t turn off the backup",
                    text: "It may still be on, and nothing was removed. Try again.\n\n\(reason)"
                )
        }
    }
}

extension FullBackup {
    package static func neededAccount(in dataDirectory: URL) -> String? {
        (try? FullBackupState.load(in: dataDirectory))?.account
            ?? RestoredBackup.load(in: dataDirectory)?.account
    }

    package static func whyNotStarted(_ error: any Error) -> String {
        let reason = plainText(error)
        switch error {
        case FullBackupError.alreadyOn, FullBackupError.turningOff: return reason
        default: return "The backup is still off, and nothing was sent. \(reason)"
        }
    }
}
