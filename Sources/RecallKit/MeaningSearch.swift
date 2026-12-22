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
        if let found = try nearestDirectly(.moment, to: query, filter: filter, limit: limit) {
            return found
        }
        var matches = TopMatches(limit: limit)
        try store.forEachMomentVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
        }
        return matches.top()
    }

    func nearestTranscripts(to query: [Float], filter: VectorFilter, limit: Int) throws -> [Match] {
        if let found = try nearestDirectly(.transcript, to: query, filter: filter, limit: limit) {
            return found
        }
        var matches = TopMatches(limit: limit)
        try store.forEachTranscriptVector(model: model, filter: filter) { stored in
            matches.consider(stored, query: query)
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
        var shared: [Float] = []
        if kind == .moment {
            try store.forEachSharedVector { id, vector in
                guard id >= 0 else { return }
                let gap = Int(id) - shared.count
                if gap > 0 { shared.append(contentsOf: repeatElement(.nan, count: gap)) }
                shared.append(Self.similarity(vector, query))
            }
        }
        var matches = TopMatches(limit: limit)
        try store.forEachChunk(kind, model: model) { stored in
            let similarity: Float
            if let id = stored.sharedID {
                similarity = shared.indices.contains(Int(id)) ? shared[Int(id)] : .nan
            } else {
                similarity = Self.similarity(stored.vector ?? [], query)
            }
            matches.consider(
                Match(ownerID: stored.ownerID, chunk: stored.chunk, similarity: similarity)
            )
        }
        return try store.deletions() == deletions ? matches.top() : nil
    }

    private static func similarity(_ vector: [Float], _ query: [Float]) -> Float {
        vector.count == query.count ? VectorMath.dot(vector, query) : .nan
    }

    private struct TopMatches {
        let limit: Int
        private var best: [Int64: Match] = [:]
        private var cutoff: Match?

        init(limit: Int) {
            self.limit = limit
        }

        mutating func consider(_ stored: StoredVector, query: [Float]) {
            guard stored.vector.count == query.count else { return }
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
