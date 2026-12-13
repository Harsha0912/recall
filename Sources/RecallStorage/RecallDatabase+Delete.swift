import Foundation

public struct DeletedRecords: Equatable, Sendable {
    public var moments: Int
    public var transcriptSegments: Int
    public var digestSourceInterval: DateInterval?
    public var frames: Int
    public var audioSegments: [AudioSegment]
    public var videoSegments: [VideoSegment]
    public var purged: Bool
    public var backups: [String] = []
    public var backupErrors: [String] = []

    public init(
        moments: Int = 0,
        transcriptSegments: Int = 0,
        frames: Int = 0,
        audioSegments: [AudioSegment] = [],
        videoSegments: [VideoSegment] = [],
        purged: Bool = false
    ) {
        self.moments = moments
        self.transcriptSegments = transcriptSegments
        self.frames = frames
        self.audioSegments = audioSegments
        self.videoSegments = videoSegments
        self.purged = purged
    }
}

extension RecallDatabase {
    var directory: URL { purgeMarker.deletingLastPathComponent() }

    public func deleteRecords(
        from start: Date,
        to end: Date,
        beforeCommit: (DateInterval?) throws -> Void = { _ in }
    ) throws -> DeletedRecords {
        var deleted = try inTransaction {
            var deleted = DeletedRecords()
            deleted.digestSourceInterval = try digestSourceInterval(from: start, to: end)
            let framesBefore = try video.frameCount()
            _ = try video.deleteFrames(from: start, to: end)
            deleted.videoSegments = try video.deleteSegments(from: start, to: end)
            deleted.frames = framesBefore - (try video.frameCount())
            deleted.moments = try moments.delete(from: start, to: end)
            deleted.transcriptSegments = try transcripts.delete(from: start, to: end)
            deleted.audioSegments = try audioSegments.delete(from: start, to: end)
            try beforeCommit(deleted.digestSourceInterval)
            return deleted
        }
        deleted.purged = (try? purgeDeletedContent()) ?? false
        if !deleted.purged {
            markPurgePending()
        }
        let backups = DatabaseUpgrade.removeAllBackups(in: directory)
        deleted.backups = backups.removed
        deleted.backupErrors = backups.errors
        return deleted
    }

    private func digestSourceInterval(from start: Date, to end: Date) throws -> DateInterval? {
        let statement = try database.prepare(
            """
            SELECT min(timestamp), max(coalesce(updated_at, timestamp)), 1
            FROM moments WHERE \(MomentStore.overlapsSQL)
            UNION ALL
            SELECT min(started_at), max(ended_at), 0
            FROM transcript_segments WHERE \(TimeRange.overlapsSQL) AND text != ''
            """
        )
        try TimeRange.bind(start, end, to: statement)
        var first = Date.distantFuture
        var last = Date.distantPast
        while try statement.step() {
            guard !statement.isNull(at: 0) else { continue }
            first = min(first, statement.date(at: 0))
            let through = statement.date(at: 1)
            let exclusiveEnd =
                statement.int(at: 2) == 1
                ? Date(
                    timeIntervalSinceReferenceDate: through.timeIntervalSinceReferenceDate.nextUp
                )
                : through
            last = max(last, exclusiveEnd)
        }
        return first < last ? DateInterval(start: first, end: last) : nil
    }
}
