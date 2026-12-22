import Foundation

package final class KeptVectors: @unchecked Sendable {
    package static let keepFor: TimeInterval = 60
    static let mostExactReads = 4_000

    let mostBytes: Int
    private let lock = NSLock()
    private var tables: [EmbeddedKind: KeptTable] = [:]
    private var lastUsed = ContinuousClock.now

    package init(mostBytes: Int = KeptVectors.mostBytes()) {
        self.mostBytes = mostBytes
    }

    package static func mostBytes(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        memory < 16 << 30 ? 64 << 20 : 192 << 20
    }

    package var isEmpty: Bool { lock.withLock { tables.isEmpty } }

    package func forget() { lock.withLock { tables = [:] } }

    package func use<Result>(
        _ kind: EmbeddedKind,
        model: String,
        dimensions: Int,
        in store: EmbeddingStore,
        _ body: (KeptTable) throws -> Result?
    ) throws -> Result? {
        try lock.withLock {
            defer { forgetLater() }
            let deletions = try store.deletions()
            if tables[kind]?.fits(model: model, dimensions: dimensions, deletions: deletions)
                != true
            {
                tables[kind] = nil
                let others = tables.values.reduce(0) { $0 + $1.expectedBytes }
                let count = try store.vectorCount(kind)
                let bytes = CompactVectors.bytes(count: count, dimensions: dimensions)
                guard others + bytes <= mostBytes else { return nil }
                tables[kind] = KeptTable(
                    kind: kind,
                    model: model,
                    deletions: deletions,
                    expectedCount: count,
                    dimensions: dimensions
                )
            }
            try tables[kind]?.readNew(from: store)
            guard let table = tables[kind] else { return nil }
            let result = try body(table)
            guard try store.deletions() == deletions else {
                tables = [:]
                return nil
            }
            return result
        }
    }

    private func forgetLater() {
        lastUsed = .now
        let used = lastUsed
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.keepFor) {
            [weak self] in
            self?.lock.withLock { if self?.lastUsed == used { self?.tables = [:] } }
        }
    }
}

package struct KeptTable {
    let kind: EmbeddedKind
    let model: String
    let deletions: Int64
    let expectedBytes: Int
    private var vectors: CompactVectors
    private var sources: [Int64] = []
    private var sharedSlots: [Int32] = [-1]
    private var lastRow: Int64 = 0
    private(set) var owners: [Int64] = []
    private(set) var chunks: [Int32] = []
    private(set) var slots: [Int32] = []

    init(
        kind: EmbeddedKind,
        model: String,
        deletions: Int64,
        expectedCount: Int,
        dimensions: Int
    ) {
        self.kind = kind
        self.model = model
        self.deletions = deletions
        expectedBytes = CompactVectors.bytes(count: expectedCount, dimensions: dimensions)
        vectors = CompactVectors(dimensions: dimensions)
        vectors.reserve(expectedCount + 256)
        sources.reserveCapacity(expectedCount + 256)
    }

    func fits(model: String, dimensions: Int, deletions: Int64) -> Bool {
        self.model == model && vectors.dimensions == dimensions && self.deletions == deletions
    }

    package func forEachChunk(
        near query: [Float],
        _ body: (_ ownerID: Int64, _ chunk: Int, _ slot: Int, _ lowest: Float, _ highest: Float)
            -> Void
    ) -> Bool {
        guard let query = CompactVectors.query(query) else { return false }
        let (scores, errors) = vectors.bounds(query)
        for index in owners.indices {
            let slot = Int(slots[index])
            guard slot >= 0 else { continue }
            body(
                owners[index],
                Int(chunks[index]),
                slot,
                scores[slot] - errors[slot],
                scores[slot] + errors[slot]
            )
        }
        return true
    }

    package func exactScores(
        of wanted: Set<Int>,
        in store: EmbeddingStore,
        score: ([Float]) -> Float
    ) throws -> [Int: Float]? {
        guard wanted.count <= KeptVectors.mostExactReads else { return nil }
        var scores: [Int: Float] = [:]
        let ordered = wanted.sorted { sources[$0] < sources[$1] }
        for start in stride(from: 0, to: ordered.count, by: 128) {
            try Task.checkCancellation()
            let page = ordered[start..<min(start + 128, ordered.count)]
            let found = try store.vectors(page.map { sources[$0] }, kind: kind)
            for (slot, vector) in zip(page, found) {
                scores[slot] = vector.map(score) ?? .nan
            }
        }
        return scores
    }

    mutating func readNew(from store: EmbeddingStore) throws {
        if kind == .moment {
            var more = true
            while more {
                try Task.checkCancellation()
                let page = try store.sharedVectors(after: Int64(sharedSlots.count - 1))
                more = page.count == EmbeddingStore.vectorPageSize
                for (id, vector) in page {
                    let gap = Int(id) - sharedSlots.count
                    if gap > 0 { sharedSlots.append(contentsOf: repeatElement(-1, count: gap)) }
                    sharedSlots.append(Int32(vectors.count))
                    sources.append(id)
                    vectors.append(vector)
                }
            }
        }
        while true {
            try Task.checkCancellation()
            let page = try store.chunkRows(kind, model: model, after: lastRow)
            for row in page.rows {
                if let id = row.sharedID {
                    guard id < sharedSlots.count else { return }
                    slots.append(id >= 0 ? sharedSlots[Int(id)] : -1)
                } else {
                    slots.append(Int32(vectors.count))
                    sources.append(-row.rowID)
                    vectors.append(row.vector)
                }
                owners.append(row.ownerID)
                chunks.append(Int32(truncatingIfNeeded: row.chunk))
                lastRow = row.rowID
            }
            guard page.more else { return }
        }
    }
}

struct ChunkRow {
    var rowID: Int64
    var ownerID: Int64
    var chunk: Int
    var sharedID: Int64?
    var vector: [Float]
}

extension EmbeddingStore {
    func vectorCount(_ kind: EmbeddedKind) throws -> Int {
        try database.locked {
            let count = try database.prepare(
                kind == .moment
                    ? """
                    SELECT (SELECT count(*) FROM embedding_vectors)
                         + (SELECT count(*) FROM moment_embeddings WHERE vector_id IS NULL)
                    """
                    : "SELECT count(*) FROM \(kind.table)"
            )
            return try count.step() ? count.int(at: 0) : 0
        }
    }

    func sharedVectors(after id: Int64) throws -> [(id: Int64, vector: [Float])] {
        try database.locked {
            let statement = try database.prepare(
                "SELECT id, vector FROM embedding_vectors WHERE id > ?1 ORDER BY id LIMIT ?2"
            )
            try statement.bind(id, at: 1)
            try statement.bind(Self.vectorPageSize, at: 2)
            var page: [(id: Int64, vector: [Float])] = []
            while try statement.step() {
                page.append(
                    (statement.int64(at: 0), VectorBlob.decode(statement.data(at: 1)))
                )
            }
            return page
        }
    }

    func chunkRows(_ kind: EmbeddedKind, model: String, after rowID: Int64) throws
        -> (rows: [ChunkRow], more: Bool)
    {
        let sharedID = kind == .moment ? "vector_id" : "NULL"
        let limit = kind == .moment ? Self.chunkPageSize : Self.vectorPageSize
        return try database.locked {
            let statement = try database.prepare(
                """
                SELECT rowid, \(kind.ownerColumn), chunk, \(sharedID),
                       CASE WHEN \(sharedID) IS NULL THEN vector END
                FROM \(kind.table)
                WHERE rowid > ?1 AND model = ?3 ORDER BY rowid LIMIT ?2
                """
            )
            try statement.bind(rowID, at: 1)
            try statement.bind(limit, at: 2)
            try statement.bind(model, at: 3)
            var rows: [ChunkRow] = []
            var own = 0
            while try statement.step() {
                let shared = statement.optionalInt64(at: 3)
                rows.append(
                    ChunkRow(
                        rowID: statement.int64(at: 0),
                        ownerID: statement.int64(at: 1),
                        chunk: statement.int(at: 2),
                        sharedID: shared,
                        vector: shared == nil ? VectorBlob.decode(statement.data(at: 4)) : []
                    )
                )
                if shared == nil { own += 1 }
                if own == Self.vectorPageSize { return (rows, true) }
            }
            return (rows, rows.count == limit)
        }
    }

    func vectors(_ sources: [Int64], kind: EmbeddedKind) throws -> [[Float]?] {
        try database.locked {
            let shared = try database.prepare("SELECT vector FROM embedding_vectors WHERE id = ?")
            let own = try database.prepare("SELECT vector FROM \(kind.table) WHERE rowid = ?")
            return try sources.map { source in
                let statement = source > 0 ? shared : own
                try statement.reset()
                try statement.bind(abs(source), at: 1)
                return try statement.step() ? VectorBlob.decode(statement.data(at: 0)) : nil
            }
        }
    }
}
