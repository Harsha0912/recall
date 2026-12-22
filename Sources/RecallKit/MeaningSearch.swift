import Foundation
import RecallEmbeddings
import RecallStorage

struct MeaningSearch {
    struct Match: Equatable {
        var ownerID: Int64
        var chunk: Int
        var similarity: Float
    }

    let store: EmbeddingStore
    let model: String

    struct Nearest {
        var matches: [Match]
        var searched: Int
    }

    nonisolated(unsafe) static var tried: (small: Float, perTenfold: Float)?
    nonisolated(unsafe) static var plain = false

    static func weakMatchFloor(model: String, searched: Int) -> Float? {
        var small: Float
        var perTenfold: Float
        switch model {
        case EmbeddingModel.potionBase8M.id: (small, perTenfold) = (0.25, 0.012)
        case EmbeddingModel.bgeSmallEnglish.id: (small, perTenfold) = (0.558, 0.024)
        default: return nil
        }
        if let tried { (small, perTenfold) = tried }
        let measured = min(max(searched, 20), 20_000)
        return small + perTenfold * log10(Float(measured) / 20)
    }

    func nearestMoments(to query: [Float], filter: VectorFilter, limit: Int) throws -> Nearest {
        var matches = TopMatches(limit: limit)
        try store.forEachMomentVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
        }
        return Nearest(matches: matches.top(), searched: matches.searched)
    }

    func nearestTranscripts(
        to query: [Float],
        filter: VectorFilter,
        limit: Int
    ) throws -> Nearest {
        var matches = TopMatches(limit: limit)
        try store.forEachTranscriptVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
        }
        return Nearest(matches: matches.top(), searched: matches.searched)
    }

    private struct TopMatches {
        let limit: Int
        private var best: [Int64: Match] = [:]
        private var cutoff: Match?
        private(set) var searched = 0

        init(limit: Int) {
            self.limit = limit
        }

        mutating func consider(_ stored: StoredVector, query: [Float]) {
            guard limit > 0, stored.vector.count == query.count else { return }
            searched += 1
            let similarity = VectorMath.dot(stored.vector, query)
            let match = Match(ownerID: stored.ownerID, chunk: stored.chunk, similarity: similarity)
            if let cutoff, !Self.ranksBefore(match, cutoff) { return }
            guard similarity > best[match.ownerID]?.similarity ?? -.infinity else { return }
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
