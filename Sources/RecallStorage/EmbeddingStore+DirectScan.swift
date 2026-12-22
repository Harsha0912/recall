import Foundation

package struct EmbeddedChunk {
    package var ownerID: Int64
    package var chunk: Int
    package var sharedID: Int64?
    package var vector: [Float]?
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

    package func forEachSharedVector(_ body: (Int64, [Float]) throws -> Void) throws {
        try forEachPage(
            limit: Self.vectorPageSize,
            sql: """
                SELECT id, vector FROM embedding_vectors
                WHERE id > ?1 ORDER BY id LIMIT ?2
                """,
            read: { VectorBlob.decode($0.data(at: 1)) },
            into: body
        )
    }

    package func forEachChunk(
        _ kind: EmbeddedKind,
        model: String,
        _ body: (EmbeddedChunk) throws -> Void
    ) throws {
        let shared = kind == .moment ? "vector_id" : "NULL"
        try forEachPage(
            limit: kind == .moment ? Self.chunkPageSize : Self.vectorPageSize,
            sql: """
                SELECT rowid, \(kind.ownerColumn), chunk, \(shared),
                       CASE WHEN \(shared) IS NULL THEN vector END
                FROM \(kind.table)
                WHERE rowid > ?1 AND model = ?3 ORDER BY rowid LIMIT ?2
                """,
            bind: { try $0.bind(model, at: 3) },
            read: { statement in
                EmbeddedChunk(
                    ownerID: statement.int64(at: 1),
                    chunk: statement.int(at: 2),
                    sharedID: statement.isNull(at: 3) ? nil : statement.int64(at: 3),
                    vector: statement.isNull(at: 4)
                        ? nil : VectorBlob.decode(statement.data(at: 4))
                )
            },
            into: { try body($1) }
        )
    }

    private func forEachPage<Row>(
        limit: Int,
        sql: String,
        bind: (Statement) throws -> Void = { _ in },
        read: (Statement) -> Row,
        into body: (Int64, Row) throws -> Void
    ) throws {
        var after: Int64 = 0
        while true {
            try Task.checkCancellation()
            let page: [(id: Int64, row: Row)] = try database.locked {
                let statement = try database.prepare(sql)
                try statement.bind(after, at: 1)
                try statement.bind(limit, at: 2)
                try bind(statement)
                var page: [(id: Int64, row: Row)] = []
                page.reserveCapacity(limit)
                while try statement.step() {
                    page.append((statement.int64(at: 0), read(statement)))
                }
                return page
            }
            for (id, row) in page { try body(id, row) }
            guard page.count == limit, let last = page.last else { return }
            after = last.id
        }
    }
}
