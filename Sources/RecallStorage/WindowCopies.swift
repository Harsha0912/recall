import Foundation
import RecallCore

public struct WindowCopySpan: Equatable, Sendable {
    public var start: Date
    public var end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

struct DeletedCopies {
    var moments = 0
    var videoSegments: [VideoSegment] = []
    var spans: [WindowCopySpan] = []
}

extension MomentStore {
    public static let longestCopy: TimeInterval = 60
    static let copyFrameReach = PendingMediaRows.momentLinkAllowance

    static func originalSQL(_ table: String) -> String {
        "\(table)bundle_id != '\(OwnApp.bundleID)'"
    }

    static func hiddenCopySQL(at time: String, shown: String) -> String {
        """
        EXISTS (SELECT 1 FROM moments AS copy
            WHERE copy.timestamp >= \(time) - \(longestCopy + 2 * copyFrameReach)
              AND copy.timestamp <= \(time) + \(copyFrameReach)
              AND coalesce(copy.updated_at, copy.timestamp) >= \(time) - \(copyFrameReach)
              AND copy.bundle_id = '\(OwnApp.bundleID)' AND NOT (\(shown)))
        """
    }

    func deleteCopies(madeSince start: Date) throws -> [WindowCopySpan] {
        let statement = try database.prepare(
            """
            DELETE FROM moments
            WHERE coalesce(updated_at, timestamp) >= ?1 AND bundle_id = '\(OwnApp.bundleID)'
            RETURNING timestamp, coalesce(updated_at, timestamp)
            """
        )
        try statement.bind(start, at: 1)
        var spans: [WindowCopySpan] = []
        while try statement.step() {
            spans.append(WindowCopySpan(start: statement.date(at: 0), end: statement.date(at: 1)))
        }
        return spans
    }

    func earliest(overlapping start: Date, _ end: Date) throws -> Date? {
        let statement = try database.prepare(
            """
            SELECT min(first) FROM (
                SELECT min(timestamp) AS first FROM moments WHERE \(Self.overlapsSQL)
                UNION ALL SELECT min(started_at) FROM transcript_segments
                    WHERE \(TimeRange.overlapsSQL)
                UNION ALL SELECT min(started_at) FROM video_segments
                    WHERE \(TimeRange.overlapsSQL)
                UNION ALL SELECT min(started_at) FROM audio_segments
                    WHERE \(TimeRange.overlapsSQL)
            )
            """
        )
        try TimeRange.bind(start, end, to: statement)
        guard try statement.step(), !statement.isNull(at: 0) else { return nil }
        return statement.date(at: 0)
    }
}

extension VideoStore {
    func deleteSegments(startedIn span: WindowCopySpan, reach: TimeInterval) throws
        -> [VideoSegment]
    {
        let statement = try database.prepare(
            "DELETE FROM video_segments WHERE started_at >= ?1 AND started_at <= ?2 "
                + "RETURNING \(Self.segmentColumns)"
        )
        try TimeRange.bind(span.start, span.end.addingTimeInterval(reach), to: statement)
        return dropped(try Self.segments(from: statement))
    }
}

extension RecallDatabase {
    func deleteCopies(madeSince start: Date) throws -> DeletedCopies {
        var deleted = DeletedCopies()
        deleted.spans = try moments.deleteCopies(madeSince: start)
        deleted.moments = deleted.spans.count
        for span in deleted.spans {
            deleted.videoSegments += try video.deleteSegments(
                startedIn: span,
                reach: MomentStore.copyFrameReach
            )
        }
        return deleted
    }

    public func deleteTextWithCopies(before cutoff: Date) throws -> (
        records: Int, videoSegments: [VideoSegment]
    ) {
        try database.inWriteScope {
            let reach = try moments.earliest(overlapping: .distantPast, cutoff)
            let records =
                try moments.delete(from: .distantPast, to: cutoff)
                + transcripts.delete(from: .distantPast, to: cutoff)
            try pins.delete(from: .distantPast, to: cutoff)
            guard records > 0, let reach else { return (records, []) }
            let copies = try deleteCopies(madeSince: reach)
            return (records + copies.moments, copies.videoSegments)
        }
    }

    public func deleteCopyVideo(shownIn span: WindowCopySpan) throws -> [VideoSegment] {
        try inTransaction { try video.deleteSegments(startedIn: span, reach: 0) }
    }
}
