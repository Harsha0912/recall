import Foundation
import RecallStorage

public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder
    private let digests: DigestFolder

    public init(
        database: RecallDatabase,
        mediaFolder: MediaFolder,
        calendar: Calendar = .current,
        digestPlainFolder: URL? = nil
    ) {
        self.database = database
        self.mediaFolder = mediaFolder
        digests = DigestFolder(
            dataDirectory: mediaFolder.dataDirectory,
            calendar: calendar,
            plainFolder: digestPlainFolder
        )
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
        let sources = records.digestSourceInterval
        deleteDigests(
            from: min(start, sources?.start ?? start),
            to: max(end, sources?.end ?? end),
            through: max(min(end, now.addingTimeInterval(1)), sources?.end ?? .distantPast),
            into: &report
        )
        return report
    }

    private func deleteDigests(
        from start: Date,
        to end: Date,
        through cutoff: Date,
        into report: inout DeletionReport
    ) {
        let touched = DigestDay.days(
            from: start,
            until: cutoff,
            in: digests.calendar
        )
        let dataDirectory = mediaFolder.dataDirectory
        do {
            try DigestStateFile.locked(in: dataDirectory) {
                let removal = digests.delete(overlapping: start, to: end)
                report.digestsDeleted = removal.sealed
                report.plainDigestsDeleted = removal.plain
                report.fileErrors += removal.failures
                let days = Array(Set(touched + removal.sealed + removal.plain)).sorted()
                guard !days.isEmpty else { return }
                var state = try DigestStateFile.read(in: dataDirectory)
                state.deleted(days: days)
                try DigestStateFile.write(state, in: dataDirectory)
                if FileManager.default.fileExists(atPath: digests.url.path) {
                    report.daysWithoutDigest = days
                }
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
    public var plainDigestsDeleted: [String] = []
    public var daysWithoutDigest: [String] = []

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
        var note = ""
        if !digestsDeleted.isEmpty {
            let days = digestsDeleted.sorted().joined(separator: ", ")
            note +=
                digestsDeleted.count == 1
                ? " Also deleted the digest for \(days)." : " Also deleted the digests for \(days)."
        }
        if !plainDigestsDeleted.isEmpty {
            let days = plainDigestsDeleted.sorted().joined(separator: ", ")
            note += " Also deleted the plain text copy of the digest for \(days)."
        }
        if !daysWithoutDigest.isEmpty {
            note +=
                " Recall will not write a digest on its own for "
                + daysWithoutDigest.joined(separator: ", ") + "."
        }
        return note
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
