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

    static func weakMatchFloor(model: String) -> Float? {
        switch model {
        case EmbeddingModel.potionBase8M.id: 0.25
        case EmbeddingModel.bgeSmallEnglish.id: 0.6
        default: nil
        }
    }

    static let parts = 3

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
        let bounded = filter.since != nil && filter.until != nil
        let ranges =
            try bounded
            ? [] : store.vectorRows(kind, parts: Self.parts, smallestPart: smallestPart)
        guard ranges.count > 1 else {
            return try scan(kind, nil, to: query, filter: filter, limit: limit) { false }
        }
        var merged = TopMatches(limit: limit)
        let found = PartResults<[Match]>(count: ranges.count)
        withUnsafeCurrentTask { task in
            let search = OwnedTask(task: task)
            DispatchQueue.concurrentPerform(iterations: ranges.count) { part in
                found.set(part) {
                    try scan(kind, ranges[part], to: query, filter: filter, limit: limit) {
                        search.isCancelled
                    }
                }
            }
        }
        for match in try found.values().joined() { merged.consider(match) }
        return merged.top()
    }

    private func scan(
        _ kind: EmbeddedKind,
        _ rows: ClosedRange<Int64>?,
        to query: [Float],
        filter: VectorFilter,
        limit: Int,
        stopped: () -> Bool
    ) throws -> [Match] {
        var matches = TopMatches(limit: limit)
        switch kind {
        case .moment:
            try store.forEachMomentVector(model: model, filter: filter, rows: rows) { stored in
                if stopped() { throw CancellationError() }
                matches.consider(stored, query: query)
            }
        case .transcript:
            try store.forEachTranscriptVector(model: model, filter: filter, rows: rows) { stored in
                if stopped() { throw CancellationError() }
                matches.consider(stored, query: query)
            }
        }
        return matches.top()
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
