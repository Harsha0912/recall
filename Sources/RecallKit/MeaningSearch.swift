import RecallEmbeddings
import RecallStorage

/// Finds the saved rows whose vectors point closest to a query's vector.
///
/// It compares the query with every stored vector that passes the filter,
/// one at a time (brute force). We measured 100,000 vectors at about a
/// quarter of a second on an M5 Max, and most of that is SQLCipher
/// decrypting pages. See DECISIONS.md for why this is not sqlite-vec.
struct MeaningSearch {
    /// The best chunk of one row and how close it is (cosine, -1 to 1).
    struct Match: Equatable {
        var ownerID: Int64
        var chunk: Int
        var similarity: Float
    }

    let store: EmbeddingStore
    let model: String

    /// The `limit` closest moments, closest first. A moment with several
    /// chunks counts once, with its best chunk.
    func nearestMoments(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        var best: [Int64: Match] = [:]
        try store.forEachMomentVector(model: model, filter: filter) { stored in
            keepBest(stored, query: query, in: &best)
        }
        return top(best, limit: limit)
    }

    /// The same for transcript segments.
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
        // Equal scores put the newer row (the higher ID) first, so the order
        // never depends on how the dictionary happens to store them.
        let sorted = best.values.sorted { left, right in
            left.similarity != right.similarity
                ? left.similarity > right.similarity : left.ownerID > right.ownerID
        }
        return Array(sorted.prefix(limit))
    }
}
