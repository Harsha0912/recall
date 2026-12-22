import Darwin
import Dispatch
import Foundation

package final class KeptVectors: @unchecked Sendable {
    static let mostExactReads = 4_000
    package static let mostCloseChunks = 16_000
    package static let mostDimensions = 256

    let mostBytes: Int
    private let keepFor: TimeInterval
    private let isMemoryShort: @Sendable () -> Bool
    private let lock = NSLock()
    private var tables: [EmbeddedKind: KeptTable] = [:]
    private var tooLarge: [EmbeddedKind: RowStamp] = [:]
    private var lastUsed = ContinuousClock.now
    private var pressure: (any DispatchSourceMemoryPressure)?
    private let rules = NSLock()
    private var stopped = false
    private var ended = false
    private var drops = 0

    package init(
        mostBytes: Int = 64 << 20,
        keepFor: TimeInterval = 60,
        isMemoryShort: @escaping @Sendable () -> Bool = KeptVectors.isMemoryShort
    ) {
        self.mostBytes = mostBytes
        self.keepFor = keepFor
        self.isMemoryShort = isMemoryShort
    }

    deinit { pressure?.cancel() }

    @Sendable package static func isMemoryShort() -> Bool {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let name = "kern.memorystatus_vm_pressure_level"
        return sysctlbyname(name, &level, &size, nil, 0) == 0 && level > 1
    }

    package var isEmpty: Bool { lock.withLock { tables.isEmpty } }

    var heldBytes: Int { lock.withLock { tables.values.reduce(0) { $0 + $1.expectedBytes } } }

    private func drop() {
        tables = [:]
        tooLarge = [:]
    }

    package func forget() {
        rules.withLock { drops += 1 }
        if lock.try() {
            drop()
            lock.unlock()
        } else {
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                lock.withLock { drop() }
            }
        }
    }

    package func setStopped(_ stopped: Bool) {
        let stops = rules.withLock {
            self.stopped = stopped || ended
            return self.stopped
        }
        if stops { forget() }
    }

    package func end() {
        rules.withLock { ended = true }
        setStopped(true)
    }

    private func mayKeep(since drops: Int) -> Bool {
        rules.withLock { !stopped && self.drops == drops } && !isMemoryShort()
    }

    package func use<Result>(
        _ kind: EmbeddedKind,
        model: String,
        dimensions: Int,
        in store: EmbeddingStore,
        _ body: (KeptTable) throws -> Result?
    ) throws -> Result? {
        guard dimensions <= Self.mostDimensions else { return nil }
        let drops = rules.withLock { self.drops }
        return try lock.withLock {
            var changed = false
            defer { if !changed && mayKeep(since: drops) { forgetLater() } else { drop() } }
            guard mayKeep(since: drops) else { return nil }
            let stamp = try store.stamp()
            var filled = KeptTable.Filled.full
            for _ in 0..<2 where filled == .full {
                if tables[kind]?.fits(model: model, dimensions: dimensions, stamp: stamp) != true {
                    tables[kind] = nil
                    guard tooLarge[kind] != stamp else { return nil }
                    let others = tables.values.reduce(0) { $0 + $1.expectedBytes }
                    let size = try store.size(kind)
                    let bytes = KeptTable.bytes(size, dimensions: dimensions)
                    guard others + bytes <= mostBytes else {
                        tooLarge[kind] = stamp
                        return nil
                    }
                    letGoUnderPressure()
                    tables[kind] = KeptTable(
                        kind: kind,
                        model: model,
                        stamp: stamp,
                        expected: size,
                        dimensions: dimensions
                    )
                }
                filled =
                    try tables[kind]?.readNew(from: store, while: { mayKeep(since: drops) })
                    ?? .stopped
                if filled == .full { tables[kind] = nil }
            }
            guard filled == .ready, let table = tables[kind] else { return nil }
            let result = try body(table)
            changed = try store.stamp() != stamp
            return changed ? nil : result
        }
    }

    private func letGoUnderPressure() {
        guard pressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .global(qos: .userInitiated)
        )
        source.setEventHandler { [weak self] in self?.forget() }
        source.activate()
        pressure = source
    }

    private func forgetLater() {
        lastUsed = .now
        let used = lastUsed
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + keepFor) {
            [weak self] in
            self?.lock.withLock { if self?.lastUsed == used { self?.drop() } }
        }
    }
}

package struct KeptTable {
    enum Filled {
        case ready
        case stopped
        case full
    }

    package struct Bounds {
        fileprivate let scores: [Float]
        fileprivate let errors: [Float]
    }

    static let spare = 1_024

    let kind: EmbeddedKind
    let model: String
    let stamp: RowStamp
    let expectedBytes: Int
    private let most: KeptSize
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
        stamp: RowStamp,
        expected: KeptSize,
        dimensions: Int
    ) {
        self.kind = kind
        self.model = model
        self.stamp = stamp
        expectedBytes = Self.bytes(expected, dimensions: dimensions)
        vectors = CompactVectors(dimensions: dimensions)
        most = expected.plus(Self.spare)
        vectors.reserve(most.vectors)
        sources.reserveCapacity(most.vectors)
        sharedSlots.reserveCapacity(most.lastID)
        owners.reserveCapacity(most.chunks)
        chunks.reserveCapacity(most.chunks)
        slots.reserveCapacity(most.chunks)
    }

    static func bytes(_ size: KeptSize, dimensions: Int) -> Int {
        let most = size.plus(spare)
        return CompactVectors.bytes(count: most.vectors, dimensions: dimensions)
            + most.vectors * 16 + most.chunks * 16 + most.lastID * 4
    }

    func fits(model: String, dimensions: Int, stamp: RowStamp) -> Bool {
        self.model == model && vectors.dimensions == dimensions && self.stamp == stamp
    }

    package func bounds(near query: [Float]) -> Bounds? {
        guard let query = CompactVectors.query(query) else { return nil }
        let (scores, errors) = vectors.bounds(query)
        return Bounds(scores: scores, errors: errors)
    }

    package func forEachChunk(
        _ bounds: Bounds,
        _ body: (_ ownerID: Int64, _ chunk: Int, _ slot: Int, _ lowest: Float, _ highest: Float)
            -> Void
    ) {
        for index in owners.indices {
            let slot = Int(slots[index])
            guard slot >= 0 else { continue }
            body(
                owners[index],
                Int(chunks[index]),
                slot,
                bounds.scores[slot] - bounds.errors[slot],
                bounds.scores[slot] + bounds.errors[slot]
            )
        }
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

    mutating func readNew(from store: EmbeddingStore, while allowed: () -> Bool) throws
        -> Filled
    {
        if kind == .moment {
            var more = true
            while more {
                try Task.checkCancellation()
                guard allowed() else { return .stopped }
                let page = try store.sharedVectors(after: Int64(sharedSlots.count - 1))
                more = page.count == EmbeddingStore.vectorPageSize
                for (id, vector) in page {
                    guard vectors.count < most.vectors, Int(id) < most.lastID else { return .full }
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
            guard allowed() else { return .stopped }
            let page = try store.chunkRows(kind, model: model, after: lastRow)
            for row in page.rows {
                guard owners.count < most.chunks else { return .full }
                if let id = row.sharedID {
                    guard id < sharedSlots.count else { return .ready }
                    slots.append(id >= 0 ? sharedSlots[Int(id)] : -1)
                } else {
                    guard vectors.count < most.vectors else { return .full }
                    slots.append(Int32(vectors.count))
                    sources.append(-row.rowID)
                    vectors.append(row.vector)
                }
                owners.append(row.ownerID)
                chunks.append(Int32(truncatingIfNeeded: row.chunk))
                lastRow = row.rowID
            }
            guard page.more else { return .ready }
        }
    }
}

struct KeptSize {
    var vectors: Int
    var chunks: Int
    var lastID: Int

    func plus(_ spare: Int) -> KeptSize {
        KeptSize(vectors: vectors + spare, chunks: chunks + spare, lastID: lastID + spare)
    }
}

struct RowStamp: Equatable {
    var deletions: Int64
    var layout: Int64
}

struct ChunkRow {
    var rowID: Int64
    var ownerID: Int64
    var chunk: Int
    var sharedID: Int64?
    var vector: [Float]
}

extension EmbeddingStore {
    func stamp() throws -> RowStamp {
        try database.locked {
            let layout = try database.prepare("PRAGMA schema_version")
            return RowStamp(
                deletions: try deletions(),
                layout: try layout.step() ? layout.int64(at: 0) : 0
            )
        }
    }

    func size(_ kind: EmbeddedKind) throws -> KeptSize {
        try database.locked {
            let count = try database.prepare(
                kind == .moment
                    ? """
                    SELECT (SELECT count(*) FROM embedding_vectors) + count(*) - count(vector_id),
                           count(*), (SELECT coalesce(max(id), 0) FROM embedding_vectors)
                    FROM moment_embeddings
                    """
                    : "SELECT count(*), count(*), 0 FROM \(kind.table)"
            )
            guard try count.step() else { return KeptSize(vectors: 0, chunks: 0, lastID: 0) }
            return KeptSize(
                vectors: count.int(at: 0),
                chunks: count.int(at: 1),
                lastID: count.int(at: 2)
            )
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
