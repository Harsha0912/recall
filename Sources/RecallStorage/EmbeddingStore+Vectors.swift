import Foundation

extension EmbeddingStore {
    static let vectorPageSize = 512

    public func forEachMomentVector(
        model: String,
        filter: VectorFilter,
        _ body: (StoredVector) throws -> Void
    ) throws {
        let shown = try HiddenFunction.shownSQL(hidden, table: "m.")
        let byTime = try fitsOnePage(.moment, model: model, filter: filter)
        func query(byTime: Bool) -> String {
            let from =
                byTime
                ? "moments AS m CROSS JOIN moment_embeddings AS e ON e.moment_rowid = m.rowid"
                : "moment_embeddings AS e JOIN moments AS m ON m.rowid = e.moment_rowid"
            let bounds =
                byTime
                ? "m.timestamp >= ?3 AND m.timestamp < ?4"
                : "(?3 IS NULL OR m.timestamp >= ?3) AND (?4 IS NULL OR m.timestamp < ?4)"
            return """
                SELECT e.moment_rowid, e.chunk, coalesce(v.vector, e.vector), e.rowid
                FROM \(from)
                LEFT JOIN embedding_vectors AS v ON v.id = e.vector_id
                WHERE e.model = ?1
                  AND (?2 IS NULL OR m.app_name = ?2 COLLATE NOCASE OR m.bundle_id = ?2)
                  AND \(bounds)
                  AND (?2 IS NOT NULL OR \(MomentStore.originalSQL("m.")))
                  AND e.rowid > ?5 AND \(shown)
                ORDER BY e.rowid
                LIMIT ?6
                """
        }
        try readVectorPages(
            sql: query(byTime: false),
            firstPage: byTime ? query(byTime: true) : nil,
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
        let byTime = try fitsOnePage(.transcript, model: model, filter: filter)
        func query(byTime: Bool) -> String {
            let from =
                byTime
                ? "transcript_segments AS t CROSS JOIN transcript_embeddings AS e ON e.transcript_id = t.id"
                : "transcript_embeddings AS e JOIN transcript_segments AS t ON t.id = e.transcript_id"
            let bounds =
                byTime
                ? "t.started_at >= ?3 AND t.started_at < ?4"
                : "(?3 IS NULL OR t.started_at >= ?3) AND (?4 IS NULL OR t.started_at < ?4)"
            return """
                SELECT e.transcript_id, e.chunk, e.vector, e.rowid
                FROM \(from)
                WHERE e.model = ?1
                  AND (?2 IS NULL OR t.speaker = ?2 COLLATE NOCASE)
                  AND \(bounds)
                  AND e.rowid > ?5
                ORDER BY e.rowid
                LIMIT ?6
                """
        }
        try readVectorPages(
            sql: query(byTime: false),
            firstPage: byTime ? query(byTime: true) : nil,
            bind: { statement in
                try statement.bind(model, at: 1)
                try statement.bind(filter.speaker, at: 2)
                try statement.bind(filter.since, at: 3)
                try statement.bind(filter.until, at: 4)
            },
            into: body
        )
    }

    package func fitsOnePage(_ kind: EmbeddedKind, model: String, filter: VectorFilter) throws
        -> Bool
    {
        guard let since = filter.since, let until = filter.until,
            since.timeIntervalSince1970.isFinite, until.timeIntervalSince1970.isFinite
        else { return false }
        try Task.checkCancellation()
        let owner = kind == .moment ? "moments" : "transcript_segments"
        let time = kind == .moment ? "timestamp" : "started_at"
        return try database.locked {
            let probe = try database.prepare(
                """
                SELECT 1 FROM \(owner) AS o
                LEFT JOIN \(kind.table) AS e ON e.\(kind.ownerColumn) = o.rowid AND e.model = ?1
                WHERE o.\(time) >= ?2 AND o.\(time) < ?3
                LIMIT 1 OFFSET ?4
                """
            )
            try probe.bind(model, at: 1)
            try probe.bind(since, at: 2)
            try probe.bind(until, at: 3)
            try probe.bind(Self.vectorPageSize - 1, at: 4)
            return try !probe.step()
        }
    }

    private func readVectorPages(
        sql: String,
        firstPage: String?,
        bind: (Statement) throws -> Void,
        into body: (StoredVector) throws -> Void
    ) throws {
        var after: Int64 = 0
        while true {
            try Task.checkCancellation()
            let page: [(rowID: Int64, vector: StoredVector)] = try database.whileWanted {
                let statement = try database.prepare(after == 0 ? (firstPage ?? sql) : sql)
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
