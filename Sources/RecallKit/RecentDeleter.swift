import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    package static let olderCopiesNote =
        "Recall also deletes any copies of your history it made on this Mac before an upgrade, "
        + "no matter how old they are."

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
        var report = DeletionReport(records: DeletedRecords())
        report.records = try database.deleteRecords(
            from: start,
            to: end,
            discardPendingIn: mediaFolder,
            beforeScrub: { removeFiles(of: $0, into: &report) }
        )
        return report
    }

    private func removeFiles(of records: DeletedRecords, into report: inout DeletionReport) {
        report.filesDeleted = records.pendingFilesDeleted
        let files = records.audioSegments.map(\.file) + records.videoSegments.map(\.file)
        do {
            report.driveRemovalQueued = try DriveForgetList.addIfEnabled(
                files,
                in: mediaFolder.dataDirectory
            )
        } catch {
            report.fileErrors.append("copies on Google Drive: \(error)")
            report.driveCopiesMayRemain = true
        }
        for file in files {
            do {
                try mediaFolder.delete(file)
                report.filesDeleted += 1
            } catch {
                report.fileErrors.append("\(file): \(error)")
            }
        }
        report.fileErrors += EncryptedFileStore.removeAbandonedPlayback(in: playbackFolder).errors
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var filesDeleted = 0
    public var fileErrors: [String] = []
    public var countsMeetingNotes = false
    fileprivate var driveRemovalQueued = false
    package var driveCopiesMayRemain = false

    public init(records: DeletedRecords) {
        self.records = records
    }

    public var hasFailures: Bool {
        !fileErrors.isEmpty || !records.backupErrors.isEmpty
    }

    public var summary: String { summary(listingErrors: true) }

    public var plainSummary: String { summary(listingErrors: false) }

    public var errorDetails: [String] { records.backupErrors + fileErrors }

    private func summary(listingErrors: Bool) -> String {
        func count(_ value: Int, _ unit: String) -> String {
            "\(value) \(unit)" + (value == 1 ? "" : "s")
        }
        let counts =
            count(records.moments, "screen moment") + ", "
            + (records.pins == 0 ? "" : count(records.pins, "pin") + ", ")
            + (records.meetingNotes == 0 || !countsMeetingNotes
                ? "" : count(records.meetingNotes, "meeting note") + ", ")
            + count(records.transcriptSegments, "transcript segment") + ", "
            + count(records.audioSegments.count, "audio record") + ", "
            + count(records.videoSegments.count, "video record") + " and "
            + count(records.frames, "frame")
        var notes = backupNote(listingErrors: listingErrors)
        if driveRemovalQueued {
            notes += " Removal of matching copies on Google Drive is pending."
        }
        notes += " Copies shared outside Recall are unaffected."
        guard records.purged else {
            return "Removed \(counts). The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later." + notes
        }
        return "Deleted \(counts)." + notes
    }

    private func backupNote(listingErrors: Bool) -> String {
        var note = ""
        if !records.backups.isEmpty {
            let count = records.backups.count
            note +=
                " Also deleted \(count) database \(count == 1 ? "copy" : "copies") from before "
                + "an upgrade."
        }
        if !records.backupErrors.isEmpty {
            if listingErrors {
                note += " " + records.backupErrors.joined(separator: "; ") + "."
            }
            note +=
                " A backup may still hold what you deleted. "
                + "Check the backup files in Recall’s data folder."
        }
        return note
    }
}
