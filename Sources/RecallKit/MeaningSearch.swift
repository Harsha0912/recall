import Foundation
import RecallEmbeddings
import RecallStorage

struct MeaningSearch {
    struct Match: Equatable, Sendable {
        var ownerID: Int64
        var chunk: Int
        var similarity: Float
    }

    let store: EmbeddingStore
    let model: String
    var smallestPart = EmbeddingStore.smallestPart
    var parts: Int?

    static func weakMatchFloor(model: String) -> Float? {
        switch model {
        case EmbeddingModel.potionBase8M.id: 0.25
        case EmbeddingModel.bgeSmallEnglish.id: 0.6
        default: nil
        }
    }

    static let parts = 3
    static let rowsWorthSplitting = 400_000

    static func partCount(for store: EmbeddingStore) throws -> Int {
        try store.rowSpan() > rowsWorthSplitting ? parts : 1
    }

    func nearestMoments(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        try nearest(.moment, to: query, filter: filter, limit: limit)
    }

    func nearestTranscripts(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        try nearest(.transcript, to: query, filter: filter, limit: limit)
    }

    private func nearest(
        _ kind: EmbeddedKind,
        to query: [Float],
        filter: VectorFilter,
        limit: Int
    ) throws -> [Match] {
        if let found = try nearestDirectly(kind, to: query, filter: filter, limit: limit) {
            return found
        }
        var matches = TopMatches(limit: limit)
        switch kind {
        case .moment:
            try store.forEachMomentVector(model: model, filter: filter) { stored in
                matches.consider(stored, query: query)
            }
        case .transcript:
            try store.forEachTranscriptVector(model: model, filter: filter) { stored in
                matches.consider(stored, query: query)
            }
        }
        return matches.top()
    }

    private func nearestDirectly(
        _ kind: EmbeddedKind,
        to query: [Float],
        filter: VectorFilter,
        limit: Int
    ) throws -> [Match]? {
        guard store.canScanDirectly(filter) else { return nil }
        let deletions = try store.deletions()
        let count = try self.parts ?? Self.partCount(for: store)
        let rows = try store.vectorRows(kind, parts: count, smallestPart: smallestPart)
        let shared =
            kind == .moment ? try sharedScores(against: query, parts: count) : SharedScores()
        let parts = try inParts(rows) { rows, stopped in
            var matches = TopMatches(limit: limit)
            try store.forEachChunk(kind, model: model, rows: rows) { stored in
                if stopped() { throw CancellationError() }
                let similarity =
                    stored.sharedID.map { shared[$0] }
                    ?? Self.similarity(stored.vector ?? [], query)
                matches.consider(
                    Match(ownerID: stored.ownerID, chunk: stored.chunk, similarity: similarity)
                )
            }
            return matches.top()
        }
        guard try store.deletions() == deletions else { return nil }
        var merged = TopMatches(limit: limit)
        for match in parts.joined() { merged.consider(match) }
        return merged.top()
    }

    private func sharedScores(against query: [Float], parts: Int) throws -> SharedScores {
        let rows = try store.sharedVectorRows(parts: parts, smallestPart: smallestPart)
        let found = try inParts(rows) { rows, stopped in
            var scores = [Float](repeating: .nan, count: Int(rows.upperBound - rows.lowerBound) + 1)
            try store.forEachSharedVector(rows: rows) { id, vector in
                if stopped() { throw CancellationError() }
                scores[Int(id - rows.lowerBound)] = Self.similarity(vector, query)
            }
            return scores
        }
        return SharedScores(first: rows.first?.lowerBound ?? 0, scores: Array(found.joined()))
    }

    private static func similarity(_ vector: [Float], _ query: [Float]) -> Float {
        vector.count == query.count ? VectorMath.dot(vector, query) : .nan
    }

    private func inParts<Value>(
        _ rows: [ClosedRange<Int64>],
        _ body: (ClosedRange<Int64>, () -> Bool) throws -> Value
    ) throws -> [Value] {
        try Task.checkCancellation()
        let found = PartResults<Value>(count: rows.count)
        withUnsafeCurrentTask { task in
            let search = OwnedTask(task: task)
            withoutActuallyEscaping(body) { body in
                let work = PartWork(body: body)
                DispatchQueue.concurrentPerform(iterations: rows.count) { part in
                    found.set(part) { try work.body(rows[part]) { search.isCancelled } }
                }
            }
        }
        return try found.values()
    }

    private struct SharedScores: Sendable {
        var first: Int64 = 0
        var scores: [Float] = []

        subscript(id: Int64) -> Float {
            let index = id - first
            return index >= 0 && index < scores.count ? scores[Int(index)] : .nan
        }
    }

    private struct TopMatches {
        let limit: Int
        private var best: [Int64: Match] = [:]
        private var cutoff: Match?

        init(limit: Int) {
            self.limit = limit
        }

        mutating func consider(_ stored: StoredVector, query: [Float]) {
            guard limit > 0, stored.vector.count == query.count else { return }
            let similarity = VectorMath.dot(stored.vector, query)
            consider(Match(ownerID: stored.ownerID, chunk: stored.chunk, similarity: similarity))
        }

        mutating func consider(_ match: Match) {
            guard limit > 0 else { return }
            if let cutoff, !Self.ranksBefore(match, cutoff) { return }
            guard match.similarity > best[match.ownerID]?.similarity ?? -.infinity else { return }
            best[match.ownerID] = match

            if best.count / 2 >= limit {
                let winners = top()
                cutoff = winners.last
                best.removeAll(keepingCapacity: true)
                for winner in winners {
                    best[winner.ownerID] = winner
                }
            }
        }

        private static func ranksBefore(_ left: Match, _ right: Match) -> Bool {
            left.similarity != right.similarity
                ? left.similarity > right.similarity : left.ownerID > right.ownerID
        }

        func top() -> [Match] {
            let sorted = best.values.sorted(by: Self.ranksBefore)
            return Array(sorted.prefix(limit))
        }
    }
}

private struct OwnedTask: @unchecked Sendable {
    let task: UnsafeCurrentTask?

    var isCancelled: Bool { task?.isCancelled ?? false }
}

private struct PartWork<Value>: @unchecked Sendable {
    let body: (ClosedRange<Int64>, () -> Bool) throws -> Value
}

private final class PartResults<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<Value, any Error>?]

    init(count: Int) {
        results = Array(repeating: nil, count: count)
    }

    func set(_ part: Int, _ body: () throws -> Value) {
        let result = Result { try body() }
        lock.withLock { results[part] = result }
    }

    func values() throws -> [Value] {
        try lock.withLock { try results.compactMap { try $0?.get() } }
    }
}
