import Foundation
import RecallStorage

package enum MissingHistory {
    case nothingRecorded, onlyCopiesLeft, unclear

    package init(in directory: URL) {
        guard let hasCopies = try? DatabaseUpgrade.hasBackupFiles(in: directory) else {
            self = .unclear
            return
        }
        if hasCopies {
            self = .onlyCopiesLeft
        } else {
            self = Self.hasBackupTraces(in: directory) ? .unclear : .nothingRecorded
        }
    }

    private static func hasBackupTraces(in directory: URL) -> Bool {
        [
            FullBackupState.fileName, RestoredBackup.fileName, UnfinishedRestore.fileName,
            BackupStaging.folderName, BackupLeft.fileName, DriveCopiesLeft.fileName,
            DriveForgetList.fileName, GoogleDriveSwitch.fileName,
        ]
        .contains {
            let path = directory.appendingPathComponent($0).path
            return (try? FileManager.default.attributesOfItem(atPath: path)) != nil
        }
    }
}
