import Foundation
import RecallStorage

/// "Delete the last 5, 15 or 60 minutes": removes everything Recall saved
/// in a time range, from every table and from disk.
///
/// The rows go first, in one transaction (`RecallDatabase.deleteRecords`),
/// so search forgets the range at once and a failure leaves every row in
/// place. Then the encrypted files of the deleted segments are removed. A
/// segment that only partly overlaps the range is deleted whole.
///
/// A recorder may still hold the last few seconds in memory, not yet in a
/// file or a row. Callers drop that first: the app through
/// `LiveSources.discardBuffered()`, `recall delete` through
/// `BufferDiscardRequest`.
public struct RecentDeleter: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder

    public init(database: RecallDatabase, mediaFolder: MediaFolder) {
        self.database = database
        self.mediaFolder = mediaFolder
    }

    /// Deletes everything from `minutes` ago onward, including anything
    /// saved with a time slightly in the future.
    @discardableResult
    public func deleteLast(minutes: Int, now: Date = Date()) throws -> DeletionReport {
        try delete(from: now.addingTimeInterval(-Double(minutes) * 60), to: .distantFuture)
    }

    /// Deletes everything that overlaps `start..<end`.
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
        return report
    }
}

/// What `RecentDeleter` removed.
public struct DeletionReport: Equatable, Sendable {
    public var records: DeletedRecords
    public var filesDeleted = 0
    /// Files whose rows are gone but that could not be removed from disk.
    public var fileErrors: [String] = []

    public init(records: DeletedRecords) {
        self.records = records
    }

    /// One line for the CLI and the menu.
    public var summary: String {
        "Deleted \(records.moments) screen moments, \(records.transcriptSegments) transcript "
            + "segments, \(records.audioSegments.count) audio files, "
            + "\(records.videoSegments.count) video files and \(records.frames) frames."
    }
}
