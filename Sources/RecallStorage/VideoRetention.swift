import Foundation

/// Deletes video older than the retention period: rows first, then files.
///
/// Video is the biggest thing Recall keeps, so it is the first to go. The
/// text moments the frames pointed at stay, because they are small and are
/// what search reads.
public struct VideoRetention: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder

    public init(database: RecallDatabase, mediaFolder: MediaFolder) {
        self.database = database
        self.mediaFolder = mediaFolder
    }

    /// Deletes every segment that ended before `cutoff`, with its frames
    /// and its encrypted file. Returns the deleted segments.
    ///
    /// The rows go in one transaction. A file that cannot be removed is
    /// left behind without a row; nothing can show it, and the error is
    /// thrown after the other files are gone.
    @discardableResult
    public func purgeVideo(olderThan cutoff: Date) throws -> [VideoSegment] {
        let deleted = try database.inTransaction {
            try database.video.deleteSegments(endedBefore: cutoff)
        }
        // No text went, but the WAL still holds the old pages until a
        // checkpoint. A reader in another process can delay it; that is fine.
        _ = try? database.purgeDeletedContent(textDeleted: false)
        var firstError: Error?
        for segment in deleted {
            do {
                try mediaFolder.delete(segment.file)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError {
            throw firstError
        }
        return deleted
    }
}

extension VideoStore {
    /// Deletes every segment that ended before `cutoff` and returns them.
    /// Their frames go too (`ON DELETE CASCADE`).
    @discardableResult
    public func deleteSegments(endedBefore cutoff: Date) throws -> [VideoSegment] {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM video_segments WHERE ended_at < ? "
                    + "RETURNING \(Self.segmentColumns)"
            )
            try statement.bind(cutoff, at: 1)
            return try Self.segments(from: statement)
        }
    }
}
