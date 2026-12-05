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
        return report
    }
}

public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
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
        let digests =
            records.digests == 0
            ? "" : " Also removed \(records.digests) digest\(records.digests == 1 ? "" : "s") that covered that time."
        guard records.purged else {
            return "Removed \(counts).\(digests) The text is gone from search, but scrubbing it from "
                + "the database file did not finish. Recall will finish it later."
        }
        return "Deleted \(counts).\(digests)"
    }
}
