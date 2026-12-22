import Foundation

package struct ScoredChunk {
    package var ownerID: Int64
    package var chunk: Int
    package var score: Float
}

extension EmbeddingStore {
    static let chunkPageSize = 4_096

    package var hidesMoments: Bool { !hidden.isEmpty }

    package func searchableMoments(_ rowIDs: [Int64]) throws -> Set<Int64> {
        let shown = try HiddenFunction.shownSQL(hidden, table: "m.")
        var kept: Set<Int64> = []
        for start in stride(from: 0, to: rowIDs.count, by: Self.vectorPageSize) {
            try Task.checkCancellation()
            try database.locked {
                let statement = try database.prepare(
                    """
                    SELECT 1 FROM moments AS m
                    WHERE m.rowid = ? AND \(MomentStore.originalSQL("m.")) AND \(shown)
                    """
                )
                for id in rowIDs[start..<min(start + Self.vectorPageSize, rowIDs.count)] {
                    try statement.reset()
                    try statement.bind(id, at: 1)
                    if try statement.step() { kept.insert(id) }
                }
            }
        }
        return kept
    }

    package func owners(_ kind: EmbeddedKind, since: Date?, until: Date?) throws -> Set<Int64>? {
        guard since != nil || until != nil else { return nil }
        let owner = kind == .moment ? "moments" : "transcript_segments"
        let time = kind == .moment ? "timestamp" : "started_at"
        let checks = kind == .moment && hidesMoments
        let shown =
            checks
            ? try MomentStore.originalSQL("o.")
                + " AND " + HiddenFunction.shownSQL(hidden, table: "o.") : "1"
        func seconds(_ date: Date?, or open: Double) -> Double {
            guard let seconds = date?.timeIntervalSince1970, !seconds.isNaN else { return open }
            return seconds
        }
        var start = seconds(since, or: -.infinity)
        let end = seconds(until, or: .infinity)
        var limit = checks ? Self.vectorPageSize : Self.chunkPageSize
        var found: Set<Int64> = []
        while true {
            try Task.checkCancellation()
            var rows = 0
            var last = start
            try database.locked {
                let statement = try database.prepare(
                    """
                    SELECT o.rowid, o.\(time), \(shown) FROM \(owner) AS o
                    WHERE o.\(time) >= ?1 AND o.\(time) < ?2 ORDER BY o.\(time) LIMIT ?3
                    """
                )
                try statement.bind(start, at: 1)
                try statement.bind(end, at: 2)
                try statement.bind(limit, at: 3)
                while try statement.step() {
                    if statement.int(at: 2) != 0 { found.insert(statement.int64(at: 0)) }
                    last = statement.double(at: 1)
                    rows += 1
                }
            }
            if rows < limit { return found }
            if last == start { limit *= 2 }
            start = last
        }
    }

    package func scoreChunks(
        _ kind: EmbeddedKind,
        model: String,
        score: ([Float]) -> Float,
        betweenPasses: () throws -> Void = {},
        into body: (ScoredChunk) -> Void
    ) throws {
        let shared = kind == .moment ? try scoreSharedVectors(score) : []
        try betweenPasses()
        let sharedID = kind == .moment ? "vector_id" : "NULL"
        var chunks: [(found: ScoredChunk, sharedID: Int64?)] = []
        var vectors = VectorPage()
        try forEachPage(
            limit: kind == .moment ? Self.chunkPageSize : Self.vectorPageSize,
            longest: Self.vectorPageSize,
            sql: """
                SELECT rowid, \(kind.ownerColumn), chunk, \(sharedID),
                       CASE WHEN \(sharedID) IS NULL THEN vector END
                FROM \(kind.table)
                WHERE rowid > ?1 AND model = ?3 ORDER BY rowid LIMIT ?2
                """,
            bind: { try $0.bind(model, at: 3) },
            read: { statement in
                let id = statement.optionalInt64(at: 3)
                chunks.append(
                    (
                        ScoredChunk(
                            ownerID: statement.int64(at: 1),
                            chunk: statement.int(at: 2),
                            score: .nan
                        ), id
                    )
                )
                if id == nil { vectors.append(statement, at: 4) }
                return id == nil
            },
            finish: {
                var own: [Float] = []
                vectors.forEach { own.append(score($0)) }
                var next = own.makeIterator()
                for (found, id) in chunks {
                    var found = found
                    if let id {
                        if shared.indices.contains(Int(id)) { found.score = shared[Int(id)] }
                    } else if let own = next.next() {
                        found.score = own
                    }
                    body(found)
                }
                chunks.removeAll(keepingCapacity: true)
                vectors.removeAll()
            }
        )
    }

    private func scoreSharedVectors(_ score: ([Float]) -> Float) throws -> [Float] {
        var scores: [Float] = []
        var ids: [Int] = []
        var vectors = VectorPage()
        try forEachPage(
            limit: Self.vectorPageSize,
            longest: Self.vectorPageSize,
            sql: "SELECT id, vector FROM embedding_vectors WHERE id > ?1 ORDER BY id LIMIT ?2",
            read: { statement in
                ids.append(statement.int(at: 0))
                vectors.append(statement, at: 1)
                return true
            },
            finish: {
                var id = ids.makeIterator()
                vectors.forEach { vector in
                    let gap = (id.next() ?? 0) - scores.count
                    if gap > 0 { scores.append(contentsOf: repeatElement(.nan, count: gap)) }
                    scores.append(score(vector))
                }
                ids.removeAll(keepingCapacity: true)
                vectors.removeAll()
            }
        )
        return scores
    }

    private func forEachPage(
        limit: Int,
        longest: Int,
        sql: String,
        bind: (Statement) throws -> Void = { _ in },
        read: (Statement) -> Bool,
        finish: () -> Void
    ) throws {
        var after: Int64 = 0
        var more = true
        while more {
            try Task.checkCancellation()
            more = try database.locked {
                let statement = try database.prepare(sql)
                try statement.bind(after, at: 1)
                try statement.bind(limit, at: 2)
                try bind(statement)
                var rows = 0
                var vectors = 0
                while try statement.step() {
                    after = statement.int64(at: 0)
                    rows += 1
                    if read(statement) { vectors += 1 }
                    if vectors == longest { return true }
                }
                return rows == limit
            }
            finish()
        }
    }
}
