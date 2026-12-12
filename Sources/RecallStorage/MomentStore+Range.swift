import Foundation
import RecallCore

extension MomentStore {
    public func moments(
        from start: Date,
        to end: Date,
        limit: Int? = nil,
        newestFirst: Bool = false
    ) throws -> [Moment] {
        try database.locked {
            let order = newestFirst ? "timestamp DESC" : "timestamp"
            let statement = try database.prepare(
                """
                SELECT id, timestamp, app_name, bundle_id, window_title,
                       url, text, source, updated_at
                FROM moments WHERE \(Self.overlapsSQL) ORDER BY \(order) LIMIT ?3
                """
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(limit ?? -1, at: 3)
            var moments: [Moment] = []
            while try statement.step() {
                moments.append(try Self.moment(from: statement))
            }
            return moments
        }
    }

    public func newestMoments(since start: Date, limit: Int) throws -> [Moment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT id, timestamp, app_name, bundle_id, window_title,
                       url, text, source, updated_at
                FROM moments WHERE timestamp >= ?1 ORDER BY timestamp DESC LIMIT ?2
                """
            )
            try statement.bind(start, at: 1)
            try statement.bind(limit, at: 2)
            var moments: [Moment] = []
            while try statement.step() {
                moments.append(try Self.moment(from: statement))
            }
            return moments
        }
    }

    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare("DELETE FROM moments WHERE \(Self.overlapsSQL)")
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    @discardableResult
    public func deleteMoments(since: Date) throws -> Int {
        try delete(from: since, to: .distantFuture)
    }

    public static let onScreenLimit: TimeInterval = 10 * 60

    public func rowID(atOrBefore date: Date) throws -> Int64? {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT moment_rowid FROM (
                    SELECT rowid AS moment_rowid, timestamp, updated_at FROM moments
                    WHERE timestamp <= ?1 ORDER BY timestamp DESC LIMIT 1
                ) WHERE coalesce(updated_at, timestamp) >= ?2
                """
            )
            try statement.bind(date, at: 1)
            try statement.bind(date.addingTimeInterval(-Self.onScreenLimit), at: 2)
            return try statement.step() ? statement.int64(at: 0) : nil
        }
    }

    static let overlapsSQL = "timestamp < ?2 AND coalesce(updated_at, timestamp) >= ?1"
}
