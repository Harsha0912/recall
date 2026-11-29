import Foundation
import RecallCore

// Finding audio that still needs transcribing.
//
// Recorded audio is saved before it is transcribed. When transcription falls
// behind, or the model cannot load, the audio waits in `audio_segments` and
// is transcribed later. A segment counts as done once any transcript row
// points at it. Audio with no speech gets one row with empty text, so it is
// not tried again; readers skip rows whose text is empty.

extension TranscriptStore {
    /// Audio segments that no transcript row points at yet, oldest first.
    ///
    /// - Parameters:
    ///   - stream: Only this stream, or both when nil.
    ///   - excluding: Segment IDs to leave out, such as ones that failed to
    ///     read earlier in this session.
    public func pendingAudioSegments(
        stream: AudioStream? = nil,
        excluding: Set<Int64> = [],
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
                if let id = segment.id, !excluding.contains(id) {
                    segments.append(segment)
                }
            }
            return Array(segments.prefix(limit))
        }
    }

    /// True when a transcript row of `audioSegmentID` overlaps `start..<end`.
    /// The live pipeline checks this so a chunk the catch-up already
    /// transcribed is not transcribed twice.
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
