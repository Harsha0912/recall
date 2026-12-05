import Foundation

public struct DeletedRecords: Equatable, Sendable {
    public var moments: Int
    public var transcriptSegments: Int
    public var digests: Int
    public var frames: Int
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    public var purged: Bool

    public init(
        moments: Int = 0,
        transcriptSegments: Int = 0,
        digests: Int = 0,
        frames: Int = 0,
        audioSegments: [AudioSegment] = [],
        videoSegments: [VideoSegment] = [],
        purged: Bool = false
    ) {
        self.moments = moments
        self.transcriptSegments = transcriptSegments
        self.digests = digests
        self.frames = frames
        self.audioSegments = audioSegments
        self.videoSegments = videoSegments
        self.purged = purged
    }
}

extension RecallDatabase {
    public func deleteRecords(from start: Date, to end: Date) throws -> DeletedRecords {
        var deleted = try inTransaction {
            var deleted = DeletedRecords()
            let framesBefore = try video.frameCount()
            _ = try video.deleteFrames(from: start, to: end)
            deleted.videoSegments = try video.deleteSegments(from: start, to: end)
            deleted.frames = framesBefore - (try video.frameCount())
            deleted.moments = try moments.delete(from: start, to: end)
            deleted.transcriptSegments = try transcripts.delete(from: start, to: end)
            deleted.audioSegments = try audioSegments.delete(from: start, to: end)
            deleted.digests = try digests.delete(from: start, to: end)
            return deleted
        }
        deleted.purged = (try? purgeDeletedContent()) ?? false
        if !deleted.purged {
            markPurgePending()
        }
        return deleted
    }
}
