import Foundation
import RecallCore

public struct RecentPosition: Comparable, Hashable, Sendable {
    public let time: Double
    public let row: Int64

    public init(time: Double, row: Int64) {
        self.time = time
        self.row = row
    }

    public static func < (left: RecentPosition, right: RecentPosition) -> Bool {
        left.time != right.time ? left.time < right.time : left.row < right.row
    }
}

private func upper(_ position: RecentPosition?, _ end: Date) -> Double {
    position.map { min($0.time, end.timeIntervalSince1970) } ?? end.timeIntervalSince1970
}

extension MomentStore {
    public func recentMoments(
        from start: Date,
        to end: Date,
        app: String? = nil,
        before position: RecentPosition?,
        limit: Int
    ) throws -> [(position: RecentPosition, moment: Moment)] {
        try database.locked {
            let shown = try shownSQL("m.")
            let statement = try database.prepare(
                """
                SELECT \(Self.columns), m.rowid FROM moments AS m
                WHERE m.timestamp >= ?1 AND m.timestamp <= ?4
                  AND (m.timestamp < ?4 OR m.rowid < ?5)
                  AND (?2 IS NULL OR m.app_name = ?2 COLLATE NOCASE OR m.bundle_id = ?2)
                  AND (?2 IS NOT NULL OR \(Self.originalSQL("m.")))
                  AND NOT \(EmptiedPage.sql("m")) AND \(shown)
                ORDER BY m.timestamp DESC, m.rowid DESC LIMIT ?3
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(app, at: 2)
            try statement.bind(limit, at: 3)
            try statement.bind(upper(position, end), at: 4)
            try statement.bind(position?.row ?? Int64.min, at: 5)
            var rows: [(position: RecentPosition, moment: Moment)] = []
            while try statement.step() {
                let position = RecentPosition(
                    time: statement.double(at: 1),
                    row: statement.int64(at: 9)
                )
                rows.append((position, try Self.moment(from: statement)))
            }
            return rows
        }
    }
}

extension TranscriptStore {
    public func recentSegments(
        from start: Date,
        to end: Date,
        speaker: String? = nil,
        before position: RecentPosition?,
        limit: Int
    ) throws -> [(position: RecentPosition, record: TranscriptRecord)] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(Self.columns) FROM transcript_segments
                WHERE started_at >= ?1 AND ended_at > ?1 AND started_at <= ?4
                  AND (started_at < ?4 OR id < ?5)
                  AND (?2 IS NULL OR speaker = ?2 COLLATE NOCASE)
                  AND text != ''
                ORDER BY started_at DESC, id DESC LIMIT ?3
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(speaker, at: 2)
            try statement.bind(limit, at: 3)
            try statement.bind(upper(position, end), at: 4)
            try statement.bind(position?.row ?? Int64.min, at: 5)
            var rows: [(position: RecentPosition, record: TranscriptRecord)] = []
            while try statement.step() {
                let position = RecentPosition(
                    time: statement.double(at: 3),
                    row: statement.int64(at: 0)
                )
                rows.append((position, try Self.record(from: statement)))
            }
            return rows
        }
    }
}
