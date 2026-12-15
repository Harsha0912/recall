import Foundation

extension EmbeddingStore {
    static let vectorPageSize = 512

    public func forEachMomentVector(
        model: String,
        filter: VectorFilter,
        _ body: (StoredVector) throws -> Void
    ) throws {
        let shown = try HiddenFunction.shownSQL(hidden, table: "m.")
        try readVectorPages(
            sql: """
                SELECT e.moment_rowid, e.chunk, coalesce(v.vector, e.vector), e.rowid
                FROM moment_embeddings AS e
                JOIN moments AS m ON m.rowid = e.moment_rowid
                LEFT JOIN embedding_vectors AS v ON v.id = e.vector_id
                WHERE e.model = ?1
                  AND (?2 IS NULL OR m.app_name = ?2 COLLATE NOCASE OR m.bundle_id = ?2)
                  AND (?3 IS NULL OR m.timestamp >= ?3)
                  AND (?4 IS NULL OR m.timestamp < ?4)
                  AND e.rowid > ?5 AND \(shown)
                ORDER BY e.rowid
                LIMIT ?6
                """,
            bind: { statement in
                try statement.bind(model, at: 1)
                try statement.bind(filter.app, at: 2)
                try statement.bind(filter.since, at: 3)
                try statement.bind(filter.until, at: 4)
            },
            into: body
        )
    }

    public func forEachTranscriptVector(
        model: String,
        filter: VectorFilter,
        _ body: (StoredVector) throws -> Void
    ) throws {
        try readVectorPages(
            sql: """
                SELECT e.transcript_id, e.chunk, e.vector, e.rowid
                FROM transcript_embeddings AS e
                JOIN transcript_segments AS t ON t.id = e.transcript_id
                WHERE e.model = ?1
                  AND (?2 IS NULL OR t.speaker = ?2 COLLATE NOCASE)
                  AND (?3 IS NULL OR t.started_at >= ?3)
                  AND (?4 IS NULL OR t.started_at < ?4)
                  AND e.rowid > ?5
                ORDER BY e.rowid
                LIMIT ?6
                """,
            bind: { statement in
                try statement.bind(model, at: 1)
                try statement.bind(filter.speaker, at: 2)
                try statement.bind(filter.since, at: 3)
                try statement.bind(filter.until, at: 4)
            },
            into: body
        )
    }

    private func readVectorPages(
        sql: String,
        bind: (Statement) throws -> Void,
        into body: (StoredVector) throws -> Void
    ) throws {
        var after: Int64 = 0
        while true {
            try Task.checkCancellation()
            let page: [(rowID: Int64, vector: StoredVector)] = try database.locked {
                let statement = try database.prepare(sql)
                try bind(statement)
                try statement.bind(after, at: 5)
                try statement.bind(Self.vectorPageSize, at: 6)
                var rows: [(rowID: Int64, vector: StoredVector)] = []
                while try statement.step() {
                    let stored = StoredVector(
                        ownerID: statement.int64(at: 0),
                        chunk: statement.int(at: 1),
                        vector: VectorBlob.decode(statement.data(at: 2))
                    )
                    rows.append((statement.int64(at: 3), stored))
                }
                return rows
            }
            for row in page {
                try body(row.vector)
            }
            guard page.count == Self.vectorPageSize, let last = page.last else { return }
            after = last.rowID
        }
    }
}
