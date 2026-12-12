import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let digests: DigestFolder

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        calendar: Calendar = .current
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        digests = DigestFolder(dataDirectory: mediaFolder.dataDirectory, calendar: calendar)
    }

    @discardableResult
    public func deleteLast(minutes: Int, now: Date = Date()) throws -> DeletionReport {
        try delete(
            from: now.addingTimeInterval(-Double(minutes) * 60),
            to: .distantFuture,
            now: now
        )
    }

    @discardableResult
    public func delete(from start: Date, to end: Date, now: Date = Date()) throws
        -> DeletionReport
    {
        let records = try database.deleteRecords(from: start, to: end)
        var report = DeletionReport(records: records)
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
        deleteDigests(from: start, to: end, now: now, into: &report)
        return report
    }

    private func deleteDigests(
        from start: Date,
        to end: Date,
        now: Date,
        into report: inout DeletionReport
    ) {
        do {
            report.digestsDeleted = try digests.delete(overlapping: start, to: end)
        } catch {
            report.fileErrors.append("a digest in \(digests.url.path): \(error)")
        }
        let touched = DigestDay.days(from: start, through: min(end, now), in: digests.calendar)
        let dataDirectory = mediaFolder.dataDirectory
        guard !touched.isEmpty || !report.digestsDeleted.isEmpty else { return }
        do {
            try DigestStateFile.update(in: dataDirectory) {
                $0.deleted(days: Array(Set(touched + report.digestsDeleted)))
            }
        } catch {
            report.fileErrors.append("\(DigestStateFile.fileName): \(error)")
        }
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var filesDeleted = 0
    public var fileErrors: [String] = []
    public var digestsDeleted: [String] = []

    public init(records: DeletedRecords) {
        self.records = records
    }

    public var summary: String {
        let counts =
            "\(records.moments) screen moments, \(records.transcriptSegments) transcript "
            + "segments, \(records.audioSegments.count) audio files, "
            + "\(records.videoSegments.count) video files and \(records.frames) frames"
        guard records.purged else {
            return "Removed \(counts). The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later." + digestNote
                + backupNote
        }
        return "Deleted \(counts)." + digestNote + backupNote
    }

    var digestNote: String {
        guard !digestsDeleted.isEmpty else { return "" }
        let days = digestsDeleted.sorted().joined(separator: ", ")
        return digestsDeleted.count == 1
            ? " Also deleted the digest for \(days)." : " Also deleted the digests for \(days)."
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
