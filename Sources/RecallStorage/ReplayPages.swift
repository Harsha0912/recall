import Foundation
import RecallCore

package enum ReplayPart: CaseIterable, Sendable {
    case carried
    case inside
}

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
        _ part: ReplayPart,
        from start: Date,
        to end: Date,
        after cursor: ReplayCursor?,
        limit: Int
    ) throws -> ReplayPage<Moment> {
        try database.locked {
            let shown = try shownSQL("m.")
            let source =
                switch part {
                case .carried: "moments AS m NOT INDEXED WHERE m.timestamp < ?1"
                case .inside: "moments AS m WHERE m.timestamp >= ?1 AND m.timestamp < ?2"
                }
            let after =
                cursor == nil ? "" : "AND m.timestamp >= ?3 AND (m.timestamp > ?3 OR m.rowid > ?4)"
            let statement = try database.prepare(
                """
                SELECT \(Self.columns), m.rowid FROM \(source)
                  AND coalesce(m.updated_at, m.timestamp) >= ?1 \(after) AND \(shown)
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
        _ part: ReplayPart,
        from start: Date,
        to end: Date,
        after cursor: ReplayCursor?,
        limit: Int,
        withoutAudio: Bool = false
    ) throws -> ReplayPage<TranscriptRecord> {
        try database.locked {
            let range =
                switch part {
                case .carried: "started_at < ?1"
                case .inside: "started_at >= ?1 AND started_at < ?2"
                }
            let after =
                cursor == nil ? "" : "AND started_at >= ?3 AND (started_at > ?3 OR id > ?4)"
            let saved = withoutAudio ? "" : "AND audio_segment_id IS NOT NULL"
            let statement = try database.prepare(
                """
                SELECT \(Self.columns) FROM transcript_segments
                WHERE \(range) AND ended_at > ?1 \(after)
                  \(saved) AND text != ''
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
