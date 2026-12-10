import Foundation

/// Saves and finds video segments (one encrypted file per display, about
/// five minutes each) and the frames inside them.
///
/// Get one from `RecallDatabase.video`. It shares that database's
/// connection, so it is safe to call from any thread. Frame methods are in
/// `VideoStore+Frames.swift`.
public final class VideoStore: @unchecked Sendable {
    let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Saves `segment` and returns it with its new `id`.
    @discardableResult
    public func insertSegment(_ segment: VideoSegment) throws -> VideoSegment {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT INTO video_segments
                    (display_id, file, started_at, ended_at, bytes, width, height)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """
            )
            try statement.bind(Int(segment.displayID), at: 1)
            try statement.bind(segment.file, at: 2)
            try statement.bind(segment.startedAt, at: 3)
            try statement.bind(segment.endedAt, at: 4)
            try statement.bind(segment.bytes, at: 5)
            try statement.bind(segment.width, at: 6)
            try statement.bind(segment.height, at: 7)
            _ = try statement.step()
            var saved = segment
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    /// The segment with this `id`, or nil.
    public func segment(id: Int64) throws -> VideoSegment? {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.segmentColumns) FROM video_segments WHERE id = ?"
            )
            try statement.bind(id, at: 1)
            return try Self.segments(from: statement).first
        }
    }

    /// Segments that overlap `start..<end`, oldest first.
    public func segments(from start: Date, to end: Date) throws -> [VideoSegment] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.segmentColumns) FROM video_segments "
                    + "WHERE \(TimeRange.overlapsSQL) ORDER BY started_at"
            )
            try TimeRange.bind(start, end, to: statement)
            return try Self.segments(from: statement)
        }
    }

    /// Deletes every segment that overlaps `start..<end`, even one that only
    /// partly overlaps, and returns them so the caller can delete their
    /// files. Their frames go too (`ON DELETE CASCADE`).
    @discardableResult
    public func deleteSegments(from start: Date, to end: Date) throws -> [VideoSegment] {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM video_segments WHERE \(TimeRange.overlapsSQL) "
                    + "RETURNING \(Self.segmentColumns)"
            )
            try TimeRange.bind(start, end, to: statement)
            return try Self.segments(from: statement)
        }
    }

    private static let segmentColumns =
        "id, display_id, file, started_at, ended_at, bytes, width, height"

    private static func segments(from statement: Statement) throws -> [VideoSegment] {
        var segments: [VideoSegment] = []
        while try statement.step() {
            segments.append(
                VideoSegment(
                    id: statement.int64(at: 0),
                    displayID: UInt32(truncatingIfNeeded: statement.int(at: 1)),
                    file: statement.string(at: 2) ?? "",
                    startedAt: statement.date(at: 3),
                    endedAt: statement.date(at: 4),
                    bytes: statement.int(at: 5),
                    width: statement.int(at: 6),
                    height: statement.int(at: 7)
                )
            )
        }
        return segments
    }
}
