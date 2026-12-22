import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let playbackFolder: URL

    public init(database: RecallDatabase, mediaFolder: MediaFolder, playbackFolder: URL? = nil) {
        self.database = database
        self.mediaFolder = mediaFolder
        self.playbackFolder =
            playbackFolder ?? EncryptedFileStore.playbackFolder(for: mediaFolder.dataDirectory)
    }

    @discardableResult
    public func deleteLast(minutes: Int, now: Date = Date()) throws -> DeletionReport {
        try delete(from: now.addingTimeInterval(-Double(minutes) * 60), to: .distantFuture)
    }

    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> DeletionReport {
        let records = try database.deleteRecords(
            from: start,
            to: end,
            discardPendingIn: mediaFolder
        )
        var report = DeletionReport(records: records)
        report.filesDeleted = records.pendingFilesDeleted
        let files = records.audioSegments.map(\.file) + records.videoSegments.map(\.file)
        for file in files {
            do {
                try mediaFolder.delete(file)
                report.filesDeleted += 1
            } catch {
                report.fileErrors.append("\(file): \(error)")
            }
        }
        report.fileErrors += EncryptedFileStore.removeAbandonedPlayback(in: playbackFolder).errors
        do {
            report.driveRemovalQueued = try DriveForgetList.addIfEnabled(
                files,
                in: mediaFolder.dataDirectory
            )
        } catch {
            report.fileErrors.append("copies on Google Drive: \(error)")
        }
        return report
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var filesDeleted = 0
    public var fileErrors: [String] = []
    fileprivate var driveRemovalQueued = false

    public init(records: DeletedRecords) {
        self.records = records
    }

    public var hasFailures: Bool {
        !fileErrors.isEmpty || !records.backupErrors.isEmpty
    }

    public var summary: String {
        func count(_ value: Int, _ unit: String) -> String {
            "\(value) \(unit)" + (value == 1 ? "" : "s")
        }
        let counts =
            count(records.moments, "screen moment") + ", "
            + (records.pins == 0 ? "" : count(records.pins, "pin") + ", ")
            + count(records.transcriptSegments, "transcript segment") + ", "
            + count(records.audioSegments.count, "audio record") + ", "
            + count(records.videoSegments.count, "video record") + " and "
            + count(records.frames, "frame")
        var notes = backupNote
        if driveRemovalQueued {
            notes += " Removal of matching copies on Google Drive is pending."
        }
        if records.backupRemovalPending {
            notes += " Removal from your full backup is pending."
        }
        notes += " Copies shared outside Recall are unaffected."
        guard records.purged else {
            return "Removed \(counts). The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later." + notes
        }
        return "Deleted \(counts)." + notes
    }

    var backupNote: String {
        var note = ""
        if !records.backups.isEmpty {
            let count = records.backups.count
            note +=
                " Also deleted \(count) database \(count == 1 ? "copy" : "copies") from before "
                + "an upgrade, because a copy still holds what you deleted."
        }
        if !records.backupErrors.isEmpty {
            note += " " + records.backupErrors.joined(separator: "; ") + "."
            note +=
                " A backup may still hold what you deleted. "
                + "Check the backup files in Recall’s data folder."
        }
        return note
    }
}
