import Foundation

/// What `RecallDatabase.deleteRecords(from:to:)` removed.
///
/// The segment lists carry each file path, so the caller can delete the
/// encrypted files after the rows are gone.
public struct DeletedRecords: Equatable, Sendable {
    public var moments: Int
    public var transcriptSegments: Int
    public var frames: Int
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]

    public init(
        moments: Int = 0,
        transcriptSegments: Int = 0,
        frames: Int = 0,
        audioSegments: [AudioSegment] = [],
        videoSegments: [VideoSegment] = []
    ) {
        self.moments = moments
        self.transcriptSegments = transcriptSegments
        self.frames = frames
        self.audioSegments = audioSegments
        self.videoSegments = videoSegments
    }
}

extension RecallDatabase {
    /// Deletes every row of every table that overlaps `start..<end`, in one
    /// transaction. If any step fails, nothing is deleted.
    ///
    /// A segment that only partly overlaps the range is deleted whole. Cutting
    /// an encrypted audio or video file in two would mean decoding and
    /// re-encoding it, and deleting a little too much is the safer mistake.
    public func deleteRecords(from start: Date, to end: Date) throws -> DeletedRecords {
        try inTransaction {
            var deleted = DeletedRecords()
            // Deleting a video segment also deletes its frames (ON DELETE
            // CASCADE), so count all frames before and after.
            let framesBefore = try video.frameCount()
            _ = try video.deleteFrames(from: start, to: end)
            deleted.videoSegments = try video.deleteSegments(from: start, to: end)
            deleted.frames = framesBefore - (try video.frameCount())
            deleted.moments = try moments.delete(from: start, to: end)
            deleted.transcriptSegments = try transcripts.delete(from: start, to: end)
            deleted.audioSegments = try audioSegments.delete(from: start, to: end)
            return deleted
        }
    }
}
