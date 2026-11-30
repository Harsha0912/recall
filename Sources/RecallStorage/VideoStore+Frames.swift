import Foundation

extension VideoStore {
    /// Saves `frame` and returns it with its new `id`. Its video segment
    /// must already be saved, or SQLite refuses the row.
    @discardableResult
    public func insertFrame(_ frame: FrameRecord) throws -> FrameRecord {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT INTO frames
                    (captured_at, display_id, video_segment_id, offset_ms, moment_rowid)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            try statement.bind(frame.capturedAt, at: 1)
            try statement.bind(Int(frame.displayID), at: 2)
            try statement.bind(frame.videoSegmentID, at: 3)
            try statement.bind(frame.offsetMilliseconds, at: 4)
            try statement.bind(frame.momentRowID, at: 5)
            _ = try statement.step()
            var saved = frame
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    /// Frames captured in `start..<end`, oldest first.
    public func frames(from start: Date, to end: Date) throws -> [FrameRecord] {
        try frames(
            where: "captured_at >= ?1 AND captured_at < ?2 ORDER BY captured_at",
            binding: { try TimeRange.bind(start, end, to: $0) }
        )
    }

    /// The frame with this `id`, or nil.
    public func frame(id: Int64) throws -> FrameRecord? {
        try frames(where: "id = ?1", binding: { try $0.bind(id, at: 1) }).first
    }

    /// Frames linked to one text moment, oldest first.
    public func frames(forMomentRowID rowID: Int64) throws -> [FrameRecord] {
        try frames(
            where: "moment_rowid = ?1 ORDER BY captured_at",
            binding: { try $0.bind(rowID, at: 1) }
        )
    }

    /// The frame captured closest to `date`, on one display or any display.
    /// Nil when there are no frames.
    public func frame(nearest date: Date, displayID: UInt32? = nil) throws -> FrameRecord? {
        // Two cheap indexed lookups, one each side of `date`, instead of
        // sorting every frame by distance.
        let display = displayID.map { Int($0) }
        let before = try frames(
            where: "captured_at <= ?1 AND (?2 IS NULL OR display_id = ?2) "
                + "ORDER BY captured_at DESC LIMIT 1",
            binding: {
                try $0.bind(date, at: 1); try $0.bind(display, at: 2)
            }
        ).first
        let after = try frames(
            where: "captured_at > ?1 AND (?2 IS NULL OR display_id = ?2) "
                + "ORDER BY captured_at LIMIT 1",
            binding: {
                try $0.bind(date, at: 1); try $0.bind(display, at: 2)
            }
        ).first
        guard let before, let after else { return before ?? after }
        let beforeGap = date.timeIntervalSince(before.capturedAt)
        let afterGap = after.capturedAt.timeIntervalSince(date)
        return beforeGap <= afterGap ? before : after
    }

    /// Deletes frames captured in `start..<end`. Returns how many. The video
    /// file keeps those pixels until its segment is deleted, so "delete the
    /// last N minutes" deletes whole segments instead (see `RecentDeleter`).
    @discardableResult
    public func deleteFrames(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM frames WHERE captured_at >= ?1 AND captured_at < ?2"
            )
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    /// How many frames are saved.
    public func frameCount() throws -> Int {
        try database.locked {
            let statement = try database.prepare("SELECT count(*) FROM frames")
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    /// Runs `SELECT ... FROM frames WHERE <condition>` and reads the rows.
    private func frames(
        where condition: String,
        binding bind: (Statement) throws -> Void
    ) throws -> [FrameRecord] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT id, captured_at, display_id, video_segment_id, offset_ms, moment_rowid
                FROM frames WHERE \(condition)
                """
            )
            try bind(statement)
            var frames: [FrameRecord] = []
            while try statement.step() {
                frames.append(
                    FrameRecord(
                        id: statement.int64(at: 0),
                        capturedAt: statement.date(at: 1),
                        displayID: UInt32(truncatingIfNeeded: statement.int(at: 2)),
                        videoSegmentID: statement.int64(at: 3),
                        offsetMilliseconds: statement.int(at: 4),
                        momentRowID: statement.optionalInt64(at: 5)
                    )
                )
            }
            return frames
        }
    }
}
