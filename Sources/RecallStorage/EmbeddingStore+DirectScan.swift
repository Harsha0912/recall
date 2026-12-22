import Foundation

package struct ScoredChunk {
    package var ownerID: Int64
    package var chunk: Int
    package var score: Float
}

extension EmbeddingStore {
    static let chunkPageSize = 4_096

    package func canScanDirectly(_ filter: VectorFilter) -> Bool {
        filter == VectorFilter() && hidden.isEmpty
    }

    package func deletions() throws -> Int64 {
        try database.locked {
            let statement = try database.prepare("SELECT generation FROM embedding_queue")
            return try statement.step() ? statement.int64(at: 0) : 0
        }
    }

    package func scoreChunks(
        _ kind: EmbeddedKind,
        model: String,
        score: ([Float]) -> Float,
        into body: (ScoredChunk) -> Void
    ) throws {
        let shared = kind == .moment ? try scoreSharedVectors(score) : []
        let sharedID = kind == .moment ? "vector_id" : "NULL"
        let vector = VectorScratch()
        try forEachPage(
            limit: kind == .moment ? Self.chunkPageSize : Self.vectorPageSize,
            sql: """
                SELECT rowid, \(kind.ownerColumn), chunk, \(sharedID),
                       CASE WHEN \(sharedID) IS NULL THEN vector END
                FROM \(kind.table)
                WHERE rowid > ?1 AND model = ?3 ORDER BY rowid LIMIT ?2
                """,
            bind: { try $0.bind(model, at: 3) },
            row: { statement in
                let found: Float
                if let id = statement.optionalInt64(at: 3) {
                    found = shared.indices.contains(Int(id)) ? shared[Int(id)] : .nan
                } else {
                    vector.load(statement, at: 4)
                    found = score(vector.values)
                }
                body(
                    ScoredChunk(
                        ownerID: statement.int64(at: 1),
                        chunk: statement.int(at: 2),
                        score: found
                    )
                )
            }
        )
    }

    private func scoreSharedVectors(_ score: ([Float]) -> Float) throws -> [Float] {
        var scores: [Float] = []
        let vector = VectorScratch()
        try forEachPage(
            limit: Self.vectorPageSize,
            sql: "SELECT id, vector FROM embedding_vectors WHERE id > ?1 ORDER BY id LIMIT ?2",
            row: { statement in
                let gap = statement.int(at: 0) - scores.count
                if gap > 0 { scores.append(contentsOf: repeatElement(.nan, count: gap)) }
                vector.load(statement, at: 1)
                scores.append(score(vector.values))
            }
        )
        return scores
    }

    private func forEachPage(
        limit: Int,
        sql: String,
        bind: (Statement) throws -> Void = { _ in },
        row: (Statement) -> Void
    ) throws {
        var after: Int64 = 0
        var count = limit
        while count == limit {
            try Task.checkCancellation()
            count = 0
            try database.locked {
                let statement = try database.prepare(sql)
                try statement.bind(after, at: 1)
                try statement.bind(limit, at: 2)
                try bind(statement)
                while try statement.step() {
                    after = statement.int64(at: 0)
                    count += 1
                    row(statement)
                }
            }
        }
    }
}
