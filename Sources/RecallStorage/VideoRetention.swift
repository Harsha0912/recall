import Foundation

public struct VideoRetention: Sendable {
    private let database: RecallDatabase
    private let mediaFolder: MediaFolder

    public init(database: RecallDatabase, mediaFolder: MediaFolder) {
        self.database = database
        self.mediaFolder = mediaFolder
    }

    @discardableResult
    public func purgeVideo(olderThan cutoff: Date) throws -> [VideoSegment] {
        let deleted = try database.inTransaction {
            try database.video.deleteSegments(endedBefore: cutoff)
        }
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

    @discardableResult
    public func deleteSegment(id: Int64) throws -> VideoSegment? {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM video_segments WHERE id = ? RETURNING \(Self.segmentColumns)"
            )
            try statement.bind(id, at: 1)
            return try Self.segments(from: statement).first
        }
    }
}
