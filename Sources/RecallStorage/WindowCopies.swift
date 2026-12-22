import Foundation
import RecallCore

public struct WindowCopyGone: Error, Equatable, CustomStringConvertible {
    public var description: String { "the Recall window it shows was deleted" }
}

struct DeletedCopies {
    var moments = 0
    var videoSegments: [VideoSegment] = []
}

extension MomentStore {
    public static let longestCopy: TimeInterval = 60

    static func originalSQL(_ table: String) -> String {
        "\(table)bundle_id != '\(OwnApp.bundleID)'"
    }

    func copyRows(_ ids: [UUID]) throws -> [(rowID: Int64, timestamp: Date)] {
        let statement = try database.prepare(
            """
            SELECT rowid, timestamp FROM moments
            WHERE id = ?1 AND bundle_id = '\(OwnApp.bundleID)'
            """
        )
        var rows: [(rowID: Int64, timestamp: Date)] = []
        for id in ids {
            try statement.reset()
            try statement.bind(id.uuidString, at: 1)
            guard try statement.step() else { throw WindowCopyGone() }
            rows.append((statement.int64(at: 0), statement.date(at: 1)))
        }
        return rows.sorted { $0.timestamp < $1.timestamp }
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

extension RecallDatabase {
    func deleteCopies(from start: Date, to end: Date) throws -> DeletedCopies {
        let copies = "\(MomentStore.overlapsSQL) AND bundle_id = '\(OwnApp.bundleID)'"
        let pictures = try database.prepare(
            """
            DELETE FROM video_segments WHERE id IN (
                SELECT frames.video_segment_id FROM frames
                WHERE frames.moment_rowid IN (SELECT rowid FROM moments WHERE \(copies))
            ) RETURNING \(VideoStore.segmentColumns)
            """
        )
        try TimeRange.bind(start, end, to: pictures)
        var deleted = DeletedCopies()
        deleted.videoSegments = video.dropped(try VideoStore.segments(from: pictures))
        let text = try database.prepare("DELETE FROM moments WHERE \(copies)")
        try TimeRange.bind(start, end, to: text)
        _ = try text.step()
        deleted.moments = database.changes
        return deleted
    }

    func copiesHidden(through changed: Date, now: Date = Date()) throws -> Date {
        try database.locked {
            let statement = try database.prepare(
                """
                WITH edge(time) AS (
                    SELECT max(?1 + 60, coalesce(
                        (SELECT timestamp FROM moments INDEXED BY moments_by_time
                            WHERE timestamp > ?1 ORDER BY timestamp LIMIT 1), 0))
                ), last(before, after) AS (
                    SELECT max(iif(timestamp <= ?1, rowid, 0)), max(rowid)
                    FROM moments INDEXED BY moments_by_time
                    WHERE timestamp >= ?1 - 3600 AND timestamp <= (SELECT time FROM edge)
                )
                SELECT max(timestamp) FROM moments INDEXED BY moments_by_time
                WHERE timestamp > ?1
                    AND (timestamp > ?2 OR rowid < (SELECT before FROM last)
                        OR (timestamp > (SELECT time FROM edge)
                            AND rowid < (SELECT after FROM last)))
                    AND bundle_id = '\(OwnApp.bundleID)'
                """
            )
            try statement.bind(changed, at: 1)
            try statement.bind(now, at: 2)
            guard try statement.step(), !statement.isNull(at: 0) else { return changed }
            return max(changed, statement.date(at: 0))
        }
    }

    public func copyVideo(endedBefore cutoff: Date) throws -> [VideoSegment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(VideoStore.segmentColumns) FROM video_segments
                WHERE ended_at < ?1 AND id IN (
                    SELECT frames.video_segment_id FROM frames
                    JOIN moments ON moments.rowid = frames.moment_rowid
                    WHERE moments.bundle_id = '\(OwnApp.bundleID)'
                )
                """
            )
            try statement.bind(cutoff, at: 1)
            return try VideoStore.segments(from: statement)
        }
    }

    public func deleteCopyVideo(endedBefore cutoff: Date) throws -> [VideoSegment] {
        try database.inWriteScope {
            let expired = try copyVideo(endedBefore: cutoff)
            for segment in expired {
                if let id = segment.id { try video.deleteSegment(id: id) }
            }
            return expired
        }
    }

    public func deleteTextWithCopies(before cutoff: Date, copiesBefore copyCutoff: Date) throws
        -> (records: Int, videoSegments: [VideoSegment])
    {
        try database.inWriteScope {
            var copies = try deleteCopies(from: .distantPast, to: cutoff)
            let records =
                try copies.moments + moments.delete(from: .distantPast, to: cutoff)
                + transcripts.delete(from: .distantPast, to: cutoff)
            try pins.delete(from: .distantPast, to: cutoff)
            guard records > 0 else { return (records, []) }
            let later = try deleteCopies(from: .distantPast, to: copyCutoff)
            copies.videoSegments += later.videoSegments
            return (records + later.moments, copies.videoSegments)
        }
    }
}
