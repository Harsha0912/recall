import Foundation
import RecallCore

package struct ReplayCursor: Equatable, Sendable {
    let time: Double
    let rowID: Int64
}

package struct ReplayPage<Row: Sendable>: Sendable {
    package let rows: [Row]
    package let next: ReplayCursor?
}

extension MomentStore {
    package func replayPage(
        from start: Date,
        to end: Date,
        after cursor: ReplayCursor?,
        limit: Int
    ) throws -> ReplayPage<Moment> {
        try database.locked {
            let shown = try shownSQL("m.")
            let statement = try database.prepare(
                """
                SELECT \(Self.columns), m.rowid
                FROM moments AS m WHERE \(Self.overlapsSQL) AND \(shown)
                  AND (?3 IS NULL OR (m.timestamp, m.rowid) > (?3, ?4))
                ORDER BY m.timestamp, m.rowid LIMIT ?5
                """
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(cursor?.time, at: 3)
            try statement.bind(cursor?.rowID, at: 4)
            try statement.bind(max(1, limit), at: 5)
            var rows: [Moment] = []
            var last: ReplayCursor?
            while try statement.step() {
                rows.append(try Self.moment(from: statement))
                last = ReplayCursor(time: statement.double(at: 1), rowID: statement.int64(at: 9))
            }
            return ReplayPage(rows: rows, next: rows.count < max(1, limit) ? nil : last)
        }
    }
}

extension TranscriptStore {
    package func replayPage(
        from start: Date,
        to end: Date,
        after cursor: ReplayCursor?,
        limit: Int
    ) throws -> ReplayPage<TranscriptRecord> {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(Self.columns) FROM transcript_segments
                WHERE \(TimeRange.overlapsSQL)
                  AND audio_segment_id IS NOT NULL AND text != ''
                  AND (?3 IS NULL OR (started_at, id) > (?3, ?4))
                ORDER BY started_at, id LIMIT ?5
                """
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(cursor?.time, at: 3)
            try statement.bind(cursor?.rowID, at: 4)
            try statement.bind(max(1, limit), at: 5)
            var rows: [TranscriptRecord] = []
            var last: ReplayCursor?
            while try statement.step() {
                rows.append(try Self.record(from: statement))
                last = ReplayCursor(time: statement.double(at: 3), rowID: statement.int64(at: 0))
            }
            return ReplayPage(rows: rows, next: rows.count < max(1, limit) ? nil : last)
        }
    }
}
