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
        let directory = mediaFolder.dataDirectory
        func remove(queue: Bool) throws -> DeletedRecords {
            try database.deleteRecords(
                from: start,
                to: end,
                discardPendingIn: mediaFolder,
                queueDriveRemoval: queue
            )
        }
        let enabled = GoogleDriveSwitch.isOn(in: directory)
        let records =
            try enabled
            ? ProcessLock.driveForget.held(in: directory) {
                try remove(queue: GoogleDriveSwitch.isOn(in: directory))
            } : remove(queue: false)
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
        if enabled {
            do {
                report.driveRemovalQueued = try !DriveForgetList.snapshot(
                    in: directory,
                    database: database
                ).isEmpty
            } catch {
                report.fileErrors.append(
                    "Could not check pending copies on Google Drive. Repair the removal list to retry."
                )
            }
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
            + count(records.transcriptSegments, "transcript segment") + ", "
            + count(records.audioSegments.count, "audio record") + ", "
            + count(records.videoSegments.count, "video record") + " and "
            + count(records.frames, "frame")
        var notes = backupNote
        if driveRemovalQueued {
            notes +=
                records.audioSegments.isEmpty && records.videoSegments.isEmpty
                ? " A previous removal on Google Drive is pending."
                : " Removal of matching copies on Google Drive is pending."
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
            note +=
                " Could not delete a database copy from before an upgrade, and it still holds "
                + "what you deleted. Delete it by hand: "
                + records.backupErrors.joined(separator: "; ") + "."
        }
        return note
    }
}
