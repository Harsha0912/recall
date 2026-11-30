import Foundation
import RecallCore

/// Saves transcript segments and finds them again with full-text search.
///
/// Get one from `RecallDatabase.transcripts`. It shares that database's
/// connection, so it is safe to call from any thread. Search works like
/// `MomentStore.search`: every typed word must match, best matches first.
public final class TranscriptStore: @unchecked Sendable {
    let database: Database

    init(database: Database) {
        self.database = database
    }

    /// Saves `record` and returns it with its new `id`. The text should
    /// already be redacted.
    @discardableResult
    public func insert(_ record: TranscriptRecord) throws -> TranscriptRecord {
        try database.locked {
            let statement = try database.prepare(
                """
                INSERT INTO transcript_segments
                    (audio_segment_id, stream, started_at, ended_at, speaker, text)
                VALUES (?, ?, ?, ?, ?, ?)
                """
            )
            try statement.bind(record.audioSegmentID, at: 1)
            try statement.bind(record.stream.rawValue, at: 2)
            try statement.bind(record.startedAt, at: 3)
            try statement.bind(record.endedAt, at: 4)
            try statement.bind(record.speaker, at: 5)
            try statement.bind(record.text, at: 6)
            _ = try statement.step()
            var saved = record
            saved.id = database.lastInsertRowID
            return saved
        }
    }

    /// Segments that overlap `start..<end`, oldest first.
    ///
    /// `speaker` keeps only that speaker's segments (ignoring ASCII case).
    /// With `limit`, only the first that many are read, so a wide range
    /// never loads every segment into memory.
    public func segments(
        from start: Date,
        to end: Date,
        speaker: String? = nil,
        limit: Int? = nil
    ) throws -> [TranscriptRecord] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT \(Self.columns) FROM transcript_segments "
                    + "WHERE \(TimeRange.overlapsSQL) "
                    + "AND (?3 IS NULL OR speaker = ?3 COLLATE NOCASE) "
                    + "ORDER BY started_at LIMIT ?4"
            )
            try TimeRange.bind(start, end, to: statement)
            try statement.bind(speaker, at: 3)
            // SQLite reads a negative LIMIT as "no limit".
            try statement.bind(limit ?? -1, at: 4)
            var records: [TranscriptRecord] = []
            while try statement.step() {
                records.append(try Self.record(from: statement))
            }
            return records
        }
    }

    /// Deletes every segment that overlaps `start..<end`. Returns how many.
    /// The search index follows through the delete trigger.
    @discardableResult
    public func delete(from start: Date, to end: Date) throws -> Int {
        try database.locked {
            let statement = try database.prepare(
                "DELETE FROM transcript_segments WHERE \(TimeRange.overlapsSQL)"
            )
            try TimeRange.bind(start, end, to: statement)
            _ = try statement.step()
            return database.changes
        }
    }

    /// Finds segments whose text or speaker contain every word in `query`.
    ///
    /// - Parameters:
    ///   - since: Only segments that start at or after this time.
    ///   - until: Only segments that start before this time.
    ///   - speaker: Only this speaker label, ignoring case.
    public func search(
        _ query: String,
        limit: Int = 20,
        since: Date? = nil,
        until: Date? = nil,
        speaker: String? = nil
    ) throws -> [TranscriptHit] {
        guard let ftsQuery = SearchQuery.ftsQuery(from: query) else { return [] }
        return try database.locked {
            // Same shape as MomentStore.search: bm25() is lower for better
            // matches, and newer segments win a tie.
            let statement = try database.prepare(
                """
                SELECT t.id, t.audio_segment_id, t.stream, t.started_at, t.ended_at,
                       t.speaker, t.text,
                       snippet(transcripts_fts, 0, ?1, ?2, '…', 12)
                FROM transcripts_fts
                JOIN transcript_segments AS t ON t.id = transcripts_fts.rowid
                WHERE transcripts_fts MATCH ?3
                  AND (?4 IS NULL OR t.started_at >= ?4)
                  AND (?5 IS NULL OR t.started_at < ?5)
                  AND (?6 IS NULL OR t.speaker = ?6 COLLATE NOCASE)
                ORDER BY bm25(transcripts_fts), t.started_at DESC
                LIMIT ?7
                """
            )
            try statement.bind(MomentStore.highlightStart, at: 1)
            try statement.bind(MomentStore.highlightEnd, at: 2)
            try statement.bind(ftsQuery, at: 3)
            try statement.bind(since, at: 4)
            try statement.bind(until, at: 5)
            try statement.bind(speaker, at: 6)
            try statement.bind(limit, at: 7)

            var hits: [TranscriptHit] = []
            while try statement.step() {
                let record = try Self.record(from: statement)
                hits.append(TranscriptHit(record: record, snippet: statement.string(at: 7) ?? ""))
            }
            return hits
        }
    }

    /// How many transcript segments are saved.
    public func count() throws -> Int {
        try database.locked {
            let statement = try database.prepare("SELECT count(*) FROM transcript_segments")
            return try statement.step() ? statement.int(at: 0) : 0
        }
    }

    static let columns = "id, audio_segment_id, stream, started_at, ended_at, speaker, text"

    /// Reads columns 0 to 6, in the order of `columns`.
    static func record(from row: Statement) throws -> TranscriptRecord {
        guard let stream = AudioStream(rawValue: row.string(at: 2) ?? "") else {
            throw StorageError.corruptRow("transcript segment \(row.int64(at: 0))")
        }
        return TranscriptRecord(
            id: row.int64(at: 0),
            audioSegmentID: row.optionalInt64(at: 1),
            stream: stream,
            startedAt: row.date(at: 3),
            endedAt: row.date(at: 4),
            speaker: row.optionalString(at: 5),
            text: row.string(at: 6) ?? ""
        )
    }
}
