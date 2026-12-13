import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder

    public init(database: RecallDatabase, mediaFolder: MediaFolder) {
        self.database = database
        self.mediaFolder = mediaFolder
    }

    @discardableResult
    public func deleteLast(minutes: Int, now: Date = Date()) throws -> DeletionReport {
        try delete(from: now.addingTimeInterval(-Double(minutes) * 60), to: .distantFuture)
    }

    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> DeletionReport {
        var queued = false
        let records = try database.deleteRecords(from: start, to: end) { deleted in
            queued = try DriveRemovals.enqueue(
                deleted.audioSegments.map(\.file) + deleted.videoSegments.map(\.file),
                directory: mediaFolder.dataDirectory
            )
        }
        var report = DeletionReport(records: records)
        report.driveRemovalQueued = queued
        let files = records.audioSegments.map(\.file) + records.videoSegments.map(\.file)
        for file in files {
            do {
                try mediaFolder.delete(file)
                report.filesDeleted += 1
            } catch {
                report.fileErrors.append("\(file): \(error)")
            }
        }
        report.filesDeleted += PendingMediaRows.discard(in: mediaFolder, writtenSince: start)
        return report
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var driveRemovalQueued = false
    public var filesDeleted = 0
    public var fileErrors: [String] = []

    public init(records: DeletedRecords) {
        self.records = records
    }

    public var summary: String {
        let counts =
            "\(records.moments) screen moments, \(records.transcriptSegments) transcript "
            + "segments, \(records.audioSegments.count) audio files, "
            + "\(records.videoSegments.count) video files and \(records.frames) frames"
        let driveNote =
            driveRemovalQueued
            ? " Recall queued matching Google Drive copies for deletion when connected."
            : ""
        guard records.purged else {
            return "Removed \(counts). The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later." + backupNote
                + driveNote
        }
        return "Deleted \(counts)." + backupNote + driveNote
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
            note +=
                " Could not delete a database copy from before an upgrade, and it still holds "
                + "what you deleted. Delete it by hand: "
                + records.backupErrors.joined(separator: "; ") + "."
        }
        return note
    }
}
