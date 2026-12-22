import RecallEmbeddings
import RecallStorage

struct MeaningSearch {
    struct Match: Equatable {
        var ownerID: Int64
        var chunk: Int
        var similarity: Float
    }

    static let mostWithHideRules = 300

    let store: EmbeddingStore
    let model: String
    var kept: KeptVectors?

    static func weakMatchFloor(model: String) -> Float? {
        switch model {
        case EmbeddingModel.potionBase8M.id: 0.25
        case EmbeddingModel.bgeSmallEnglish.id: 0.6
        default: nil
        }
    }

    func nearestMoments(
        to query: [Float],
        filter: VectorFilter,
        limit: Int,
        betweenPasses: () throws -> Void = {}
    ) throws -> [Match] {
        if let found = try nearestDirectly(
            .moment,
            to: query,
            filter: filter,
            limit: limit,
            betweenPasses: betweenPasses
        ) {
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

    func nearestDirectly(
        _ kind: EmbeddedKind,
        to query: [Float],
        filter: VectorFilter,
        limit: Int,
        betweenPasses: () throws -> Void = {}
    ) throws -> [Match]? {
        guard filter == VectorFilter() else { return nil }
        guard limit > 0 else { return [] }
        let hides = kind == .moment && store.hidesMoments
        guard !hides || limit <= Self.mostWithHideRules else { return nil }
        let deletions = try store.deletions()
        let few = kind == .moment ? max(limit, min(limit, 100_000) * 5 / 4 + 10) : limit
        if !store.hidesMoments,
            let close = try nearestKept(kind, to: query, limit: few),
            let found = try searchable(close, of: few, kind: kind, fewest: limit),
            try store.deletions() == deletions
        {
            return Array(found.prefix(limit))
        }
        let fewest = hides ? Self.mostWithHideRules : limit
        let wanted = kind == .moment ? max(fewest, min(fewest, 100_000) * 4 + 100) : limit
        var matches = TopMatches(limit: wanted)
        try store.scoreChunks(
            kind,
            model: model,
            score: { $0.count == query.count ? VectorMath.dot($0, query) : .nan },
            betweenPasses: betweenPasses,
            into: { found in
                matches.consider(
                    Match(ownerID: found.ownerID, chunk: found.chunk, similarity: found.score)
                )
            }
        )
        let found = try searchable(matches.top(), of: wanted, kind: kind, fewest: fewest)
        return try store.deletions() == deletions ? found.map { Array($0.prefix(limit)) } : nil
    }

    private func searchable(
        _ best: [Match],
        of wanted: Int,
        kind: EmbeddedKind,
        fewest: Int
    ) throws -> [Match]? {
        guard kind == .moment else { return best }
        let searchable = try store.searchableMoments(best.map(\.ownerID))
        let found = best.filter { searchable.contains($0.ownerID) }
        return best.count < wanted || found.count >= fewest ? found : nil
    }

    private func nearestKept(_ kind: EmbeddedKind, to query: [Float], limit: Int) throws -> [Match]?
    {
        guard let kept else { return nil }
        return try kept.use(kind, model: model, dimensions: query.count, in: store) { table in
            guard let bounds = table.bounds(near: query) else { return nil }
            var lowest = TopMatches(limit: limit)
            table.forEachChunk(bounds) { owner, chunk, _, low, _ in
                lowest.consider(Match(ownerID: owner, chunk: chunk, similarity: low))
            }
            let sure = lowest.top()
            let floor = sure.count == limit ? sure[limit - 1].similarity : -.infinity
            var close: [(match: Match, slot: Int)] = []
            table.forEachChunk(bounds) { owner, chunk, slot, _, high in
                guard high >= floor, close.count <= KeptVectors.mostCloseChunks else { return }
                close.append((Match(ownerID: owner, chunk: chunk, similarity: 0), slot))
            }
            guard close.count <= KeptVectors.mostCloseChunks else { return nil }
            let scores = try table.exactScores(of: Set(close.map(\.slot)), in: store) {
                $0.count == query.count ? VectorMath.dot($0, query) : .nan
            }
            guard let scores else { return nil }
            var matches = TopMatches(limit: limit)
            for (match, slot) in close {
                var match = match
                match.similarity = scores[slot] ?? .nan
                matches.consider(match)
            }
            return matches.top()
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
