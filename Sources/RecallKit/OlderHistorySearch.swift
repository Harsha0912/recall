import Darwin
import Foundation
import RecallStorage

package enum OlderHistorySearch {
    package static func finds(
        besides database: RecallDatabase,
        in dataDirectory: URL,
        otherFolder: URL?
    ) throws -> Bool {
        let folder = MediaFolder(dataDirectory: dataDirectory)
        if try EarlierHistory(database: database, folder: folder).hasUnlistedHistory() {
            return true
        }
        var folders = [dataDirectory]
        if let otherFolder, !leads(otherFolder, to: dataDirectory),
            !leads(dataDirectory, to: otherFolder)
        {
            if try EarlierHistory.isHistoryLeft(in: otherFolder) { return true }
            folders.append(otherFolder)
        }
        let traces = [
            GoogleDriveSwitch.fileName, DriveForgetList.fileName, DiscardedVideo.folderName,
            MediaLossLog(dataDirectory: dataDirectory).url.lastPathComponent,
            DriveCopiesLeft.fileName, FullBackupState.fileName, BackupLeft.fileName,
            RestoredBackup.fileName, UnfinishedRestore.fileName,
        ]
        for folder in folders {
            for trace in traces where try isPresent(folder.appendingPathComponent(trace)) {
                throw CocoaError(.fileReadUnknown)
            }
        }
        return false
    }

    private static func leads(_ link: URL, to folder: URL) -> Bool {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        else { return false }
        let parent = link.deletingLastPathComponent()
        return URL(fileURLWithPath: target, relativeTo: parent).standardizedFileURL.path
            == folder.standardizedFileURL.path
    }

    private static func isPresent(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        let code = errno
        guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        return false
    }
}
