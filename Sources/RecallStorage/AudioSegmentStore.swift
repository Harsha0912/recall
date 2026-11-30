import Foundation
import RecallCore

/// Saves and finds rows of `audio_segments`, one per encrypted audio file.
///
/// Get one from `RecallDatabase.audioSegments`. It shares that database's
/// connection, so it is safe to call from any thread.
public final class AudioSegmentStore: @unchecked Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Saves `segment` and returns it with its new `id`.
    @discardableResult
    public func insert(_ segment: AudioSegment) throws -> AudioSegment {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT INTO audio_segments (stream, file, started_at, ended_at, bytes)
                VALUES (?, ?, ?, ?, ?)
                """
            )
            try statement.bind(segment.stream.rawValue, at: 1)
            try statement.bind(segment.file, at: 2)
            try statement.bind(segment.startedAt, at: 3)
            try statement.bind(segment.endedAt, at: 4)
            try statement.bind(segment.bytes, at: 5)
            _ = try statement.step()
            var saved = segment
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    /// The segment with this `id`, or nil if there is none.
    public func segment(id: Int64) throws -> AudioSegment? {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM audio_segments WHERE id = ?"
            )
            try statement.bind(id, at: 1)
            return try Self.rows(from: statement).first
        }
    }

    /// Segments that overlap `start..<end`, oldest first.
    public func segments(from start: Date, to end: Date) throws -> [AudioSegment] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM audio_segments "
                    + "WHERE \(TimeRange.overlapsSQL) ORDER BY started_at"
            )
            try TimeRange.bind(start, end, to: statement)
            return try Self.rows(from: statement)
        }
    }

    /// Deletes every segment that overlaps `start..<end`, even one that only
    /// partly overlaps, and returns them so the caller can delete their files.
    /// Transcripts keep their text; their `audioSegmentID` becomes nil.
    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> [AudioSegment] {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM audio_segments WHERE \(TimeRange.overlapsSQL) "
                    + "RETURNING \(Self.columns)"
            )
            try TimeRange.bind(start, end, to: statement)
            return try Self.rows(from: statement)
        }
    }

    /// Deletes the segment with this `id` and returns it, so the caller can
    /// delete its file. Nil when there is none. Pause uses it for audio that
    /// was saved but dropped before it was transcribed.
    @discardableResult
    public func delete(id: Int64) throws -> AudioSegment? {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM audio_segments WHERE id = ? RETURNING \(Self.columns)"
            )
            try statement.bind(id, at: 1)
            return try Self.rows(from: statement).first
        }
    }

    private static let columns = "id, stream, file, started_at, ended_at, bytes"

    private static func rows(from statement: Statement) throws -> [AudioSegment] {
        var segments: [AudioSegment] = []
        while try statement.step() {
            guard let stream = AudioStream(rawValue: statement.string(at: 1) ?? "") else {
                throw StorageError.corruptRow("audio segment \(statement.int64(at: 0))")
            }
            segments.append(
                AudioSegment(
                    id: statement.int64(at: 0),
                    stream: stream,
                    file: statement.string(at: 2) ?? "",
                    startedAt: statement.date(at: 3),
                    endedAt: statement.date(at: 4),
                    bytes: statement.int(at: 5)
                )
            )
        }
        return segments
    }
}
