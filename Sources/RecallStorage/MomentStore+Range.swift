import Foundation
import RecallCore

extension MomentStore {
    /// Moments on screen during `start..<end`, oldest first.
    ///
    /// A moment counts when it started before `end` and was last seen
    /// (`updatedAt`, or `timestamp` when it never grew) at or after `start`.
    /// With `limit`, only the first that many are read, so a wide range
    /// never loads all of history into memory.
    public func moments(from start: Date, to end: Date, limit: Int? = nil) throws -> [Moment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT id, timestamp, app_name, bundle_id, window_title,
                       url, text, source, updated_at
                FROM moments WHERE \(Self.overlapsSQL) ORDER BY timestamp LIMIT ?3
                """
            )
            try TimeRange.bind(start, end, to: statement)
            // SQLite reads a negative LIMIT as "no limit".
            try statement.bind(limit ?? -1, at: 3)
            var moments: [Moment] = []
            while try statement.step() {
                moments.append(try Self.moment(from: statement))
            }
            return moments
        }
    }

    /// Deletes every moment on screen during `start..<end` (the same rule as
    /// `moments(from:to:)`). Returns how many. Search forgets them through
    /// the delete trigger, and frames that pointed at them lose the link.
    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare("DELETE FROM moments WHERE \(Self.overlapsSQL)")
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    /// Deletes every moment at or after `since`. Returns how many were deleted.
    @discardableResult
    public func deleteMoments(since: Date) throws -> Int {
        try delete(from: since, to: .distantFuture)
    }

    /// The `rowid` of the last moment that started at or before `date`, which
    /// is the text that was on screen then. The visual record stores it in
    /// `FrameRecord.momentRowID`. Nil when there is no such moment.
    public func rowID(atOrBefore date: Date) throws -> Int64? {
        try database.locked {
            let statement = try database.prepare(
                "SELECT rowid FROM moments WHERE timestamp <= ? ORDER BY timestamp DESC LIMIT 1"
            )
            try statement.bind(date, at: 1)
            return try statement.step() ? statement.int64(at: 0) : nil
        }
    }

    /// Moments are points that can grow, so they use their own overlap rule
    /// instead of `TimeRange.overlapsSQL`.
    private static let overlapsSQL = "timestamp < ?2 AND coalesce(updated_at, timestamp) >= ?1"
}
