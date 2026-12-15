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
        var best: [Int64: Match] = [:]
        try store.forEachMomentVector(model: model, filter: filter) { stored in
            keepBest(stored, query: query, in: &best)
        }
        return top(best, limit: limit)
    }

    func nearestTranscripts(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        var best: [Int64: Match] = [:]
        try store.forEachTranscriptVector(model: model, filter: filter) { stored in
            keepBest(stored, query: query, in: &best)
        }
        return top(best, limit: limit)
    }

    private func keepBest(_ stored: StoredVector, query: [Float], in best: inout [Int64: Match]) {
        guard stored.vector.count == query.count else { return }
        let similarity = VectorMath.dot(stored.vector, query)
        if similarity > best[stored.ownerID]?.similarity ?? -.infinity {
            best[stored.ownerID] = Match(
                ownerID: stored.ownerID,
                chunk: stored.chunk,
                similarity: similarity
            )
        }
    }

    private func top(_ best: [Int64: Match], limit: Int) -> [Match] {
        let sorted = best.values.sorted { left, right in
            left.similarity != right.similarity
                ? left.similarity > right.similarity : left.ownerID > right.ownerID
        }
        return Array(sorted.prefix(limit))
    }
}
