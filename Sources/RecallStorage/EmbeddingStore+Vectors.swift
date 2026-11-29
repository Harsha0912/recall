import Foundation

extension EmbeddingStore {
    /// Hands every vector from `model` whose moment passes `filter` to
    /// `body`, one at a time.
    ///
    /// Meaning search compares the query with each one. Reading them one by
    /// one, instead of into one big array, keeps memory flat however long the
    /// history is. The filter runs in SQL, so `--app` or `--since` also makes
    /// the search faster.
    public func forEachMomentVector(
        model: String,
        filter: VectorFilter,
        _ body: (StoredVector) throws -> Void
    ) throws {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT e.moment_rowid, e.chunk, e.vector
                FROM moment_embeddings AS e
                JOIN moments AS m ON m.rowid = e.moment_rowid
                WHERE e.model = ?1
                  AND (?2 IS NULL OR m.app_name = ?2 COLLATE NOCASE OR m.bundle_id = ?2)
                  AND (?3 IS NULL OR m.timestamp >= ?3)
                  AND (?4 IS NULL OR m.timestamp < ?4)
                """
            )
            try statement.bind(model, at: 1)
            try statement.bind(filter.app, at: 2)
            try statement.bind(filter.since, at: 3)
            try statement.bind(filter.until, at: 4)
            try readVectors(from: statement, into: body)
        }
    }

    /// The same for transcript segments. `filter.speaker` limits it to one
    /// speaker label, and the times apply to when the segment started.
    public func forEachTranscriptVector(
        model: String,
        filter: VectorFilter,
        _ body: (StoredVector) throws -> Void
    ) throws {
        try database.locked {
            let statement = try database.prepare(
                """
                SELECT e.transcript_id, e.chunk, e.vector
                FROM transcript_embeddings AS e
                JOIN transcript_segments AS t ON t.id = e.transcript_id
                WHERE e.model = ?1
                  AND (?2 IS NULL OR t.speaker = ?2 COLLATE NOCASE)
                  AND (?3 IS NULL OR t.started_at >= ?3)
                  AND (?4 IS NULL OR t.started_at < ?4)
                """
            )
            try statement.bind(model, at: 1)
            try statement.bind(filter.speaker, at: 2)
            try statement.bind(filter.since, at: 3)
            try statement.bind(filter.until, at: 4)
            try readVectors(from: statement, into: body)
        }
    }

    /// Reads rows of (owner, chunk, vector) and hands each to `body`.
    private func readVectors(from statement: Statement, into body: (StoredVector) throws -> Void)
        throws
    {
        while try statement.step() {
            let stored = StoredVector(
                ownerID: statement.int64(at: 0),
                chunk: statement.int(at: 1),
                vector: VectorBlob.decode(statement.data(at: 2))
            )
            try body(stored)
        }
    }
}
