import Foundation
import RecallCore

extension TranscriptStore {
    public func pendingAudioSegments(
        stream: AudioStream? = nil,
        excluding: Set<AudioSegment.Identity> = [],
        limit: Int = 50
    ) throws -> [AudioSegment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT a.id, a.stream, a.file, a.started_at, a.ended_at, a.bytes
                FROM audio_segments AS a
                WHERE (?1 IS NULL OR a.stream = ?1)
                  AND NOT EXISTS (
                      SELECT 1 FROM transcript_segments AS t WHERE t.audio_segment_id = a.id
                  )
                ORDER BY a.started_at, a.id
                LIMIT ?2
                """
            )
            try statement.bind(stream?.rawValue, at: 1)
            try statement.bind(limit + excluding.count, at: 2)
            var segments: [AudioSegment] = []
            while try statement.step() {
                let segment = try Self.audioSegment(from: statement)
                if let identity = segment.identity, !excluding.contains(identity) {
                    segments.append(segment)
                }
            }
            return Array(segments.prefix(limit))
        }
    }

    package func pendingAudioSegments(
        stream: AudioStream,
        startedFrom start: Date,
        to end: Date
    ) throws -> [AudioSegment] {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT a.id, a.stream, a.file, a.started_at, a.ended_at, a.bytes
                FROM audio_segments AS a
                WHERE a.started_at >= ?1 AND a.started_at < ?2 AND a.stream = ?3
                  AND NOT EXISTS (
                      SELECT 1 FROM transcript_segments AS t WHERE t.audio_segment_id = a.id
                  )
                ORDER BY a.started_at, a.id
                """
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(stream.rawValue, at: 3)
            var segments: [AudioSegment] = []
            while try statement.step() {
                segments.append(try Self.audioSegment(from: statement))
            }
            return segments
        }
    }

    public func hasTranscript(audioSegmentID: Int64, from start: Date, to end: Date) throws
        -> Bool
    {
        try database.locked {
            let statement = try database.prepare(
                "SELECT 1 FROM transcript_segments WHERE audio_segment_id = ? "
                    + "AND started_at < ? AND ended_at > ? LIMIT 1"
            )
            try statement.bind(audioSegmentID, at: 1)
            try statement.bind(end, at: 2)
            try statement.bind(start, at: 3)
            return try statement.step()
        }
    }

    public func deleteEmptyTranscripts(audioSegmentID: Int64, from start: Date, to end: Date)
        throws
    {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM transcript_segments WHERE audio_segment_id = ? "
                    + "AND started_at < ? AND ended_at > ? AND text = ''"
            )
            try statement.bind(audioSegmentID, at: 1)
            try statement.bind(end, at: 2)
            try statement.bind(start, at: 3)
            _ = try statement.step()
        }
    }

    private static func audioSegment(from row: Statement) throws -> AudioSegment {
        guard let stream = AudioStream(rawValue: row.string(at: 1) ?? "") else {
            throw StorageError.corruptRow("audio segment \(row.int64(at: 0))")
        }
        return AudioSegment(
            id: row.int64(at: 0),
            stream: stream,
            file: row.string(at: 2) ?? "",
            startedAt: row.date(at: 3),
            endedAt: row.date(at: 4),
            bytes: row.int(at: 5)
        )
    }
}
