import Foundation
import RecallCore

public final class AudioSegmentStore: @unchecked Sendable {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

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
            database.whenCommitted { UnsavedMedia.settle(segment.file) }
            return saved
        }
    }

    public func segment(id: Int64) throws -> AudioSegment? {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM audio_segments WHERE id = ?"
            )
            try statement.bind(id, at: 1)
            return try Self.rows(from: statement).first
        }
    }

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

    public func transcribedSegments(endedBy end: Date) throws -> [AudioSegment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT \(Self.columns) FROM audio_segments AS a
                WHERE a.ended_at <= ?
                  AND EXISTS (SELECT 1 FROM transcript_segments AS t WHERE t.audio_segment_id = a.id)
                ORDER BY a.started_at, a.id
                """
            )
            try statement.bind(end, at: 1)
            return try Self.rows(from: statement)
        }
    }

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

    @discardableResult
    public func delete(id: Int64, matchingFile: String? = nil) throws -> AudioSegment? {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM audio_segments WHERE id = ?1 AND (?2 IS NULL OR file = ?2) "
                    + "RETURNING \(Self.columns)"
            )
            try statement.bind(id, at: 1)
            try statement.bind(matchingFile, at: 2)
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
