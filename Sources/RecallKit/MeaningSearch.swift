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

    static func weakMatchFloor(model: String) -> Float? {
        switch model {
        case EmbeddingModel.potionBase8M.id: 0.25
        case EmbeddingModel.bgeSmallEnglish.id: 0.6
        default: nil
        }
    }

    func nearestMoments(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        var matches = TopMatches(limit: limit)
        try store.forEachMomentVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
        }
        return matches.top()
    }

    func nearestTranscripts(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        var matches = TopMatches(limit: limit)
        try store.forEachTranscriptVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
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
