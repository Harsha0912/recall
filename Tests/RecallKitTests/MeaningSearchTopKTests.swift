import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

struct MeaningSearchTopKTests {
    private let model = "synthetic-top-k"

    @Test func interleavedTranscriptChunksMatchAllOwners() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let search = MeaningSearch(store: fixture.database.embeddings, model: model)
        let owners = try (0..<97).map { index in
            let record = try fixture.addTranscript("row \(index)", speaker: index < 2 ? "A" : "B")
            return try #require(record.id)
        }
        let page = EmbeddingStore.vectorPageSize
        var random = SeededGenerator(seed: 0x5EED)
        var rows = (0...(2 * page)).map { index in
            let owner = Int.random(in: 2..<owners.count, using: &random)
            let score = Float(Int.random(in: -3...3, using: &random))
            return StoredVector(ownerID: owners[owner], chunk: 2 * page - index, vector: [score])
        }
        rows[0] = StoredVector(ownerID: owners[0], chunk: 0, vector: [-10])
        rows[1] = StoredVector(ownerID: owners[1], chunk: 0, vector: [-9])
        rows[page - 1] = StoredVector(ownerID: owners[1], chunk: 2, vector: [4])
        rows[page] = StoredVector(ownerID: owners[0], chunk: 2, vector: [4])
        rows[page + 1] = StoredVector(ownerID: owners[1], chunk: 1, vector: [4])
        rows[2 * page] = StoredVector(ownerID: owners[0], chunk: 1, vector: [5])
        var start = 0
        for end in [page - 1, page, page + 1, 2 * page, rows.count] {
            try insert(rows[start..<end], into: fixture.database)
            start = end
            let ranked = allOwners(Array(rows.prefix(end)))
            for limit in [0, 1, 2, 3, 7, 16, 32, 48, 49, 96, 97, 98, page, Int.max] {
                let actual = try search.nearestTranscripts(
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                )
                let expected = Array(ranked.prefix(limit))
                #expect(actual.matches == expected, "rows \(end), limit \(limit)")
            }
        }
        let filtered = try search.nearestTranscripts(
            to: [1],
            filter: VectorFilter(speaker: "b"),
            limit: 7
        )
        let speakerB = rows.filter { !owners.prefix(2).contains($0.ownerID) }
        #expect(filtered.searched == speakerB.count)
        #expect(filtered.matches == Array(allOwners(speakerB).prefix(7)))
    }

    private func insert(_ rows: ArraySlice<StoredVector>, into database: RecallDatabase) throws {
        try database.inTransaction {
            let insert = try database.database.prepare(
                """
                INSERT INTO transcript_embeddings (transcript_id, model, chunk, vector)
                VALUES (?, ?, ?, ?)
                """
            )
            for row in rows {
                try insert.reset()
                try insert.bind(row.ownerID, at: 1)
                try insert.bind(model, at: 2)
                try insert.bind(row.chunk, at: 3)
                try insert.bind(VectorBlob.encode(row.vector), at: 4)
                _ = try insert.step()
            }
        }
    }

    private func allOwners(_ rows: [StoredVector]) -> [MeaningSearch.Match] {
        var best: [Int64: MeaningSearch.Match] = [:]
        for row in rows {
            let score = row.vector[0]
            if score > best[row.ownerID]?.similarity ?? -.infinity {
                best[row.ownerID] = .init(ownerID: row.ownerID, chunk: row.chunk, similarity: score)
            }
        }
        return best.values.sorted { left, right in
            if left.similarity == right.similarity { return left.ownerID > right.ownerID }
            return left.similarity > right.similarity
        }
    }

    @Test func momentFiltersAndInvalidScoresPreserveTheFirstWinningChunk() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = fixture.database.embeddings
        let search = MeaningSearch(store: store, model: model)
        try fixture.addMoment("before", minutes: -1)
        try fixture.addMoment("winner")
        try fixture.addMoment("invalid")
        try fixture.addMoment("other app", app: "Mail")
        try fixture.addMoment("end", minutes: 1)
        let pending = try store.pendingMoments(
            model: model,
            settledBefore: .distantFuture,
            limit: 5
        )
        try #require(pending.count == 5)
        let winner = try #require(pending.first { $0.moment.text == "winner" })
        for item in pending {
            let vectors: [[Float]]
            switch item.moment.text {
            case "winner": vectors = [[-3], [-1], [-1], [.nan]]
            case "invalid": vectors = [[.nan], [-.infinity], [100, 100]]
            default: vectors = [[.infinity]]
            }
            try #require(try store.save(vectors, for: item, model: model))
        }
        let filter = VectorFilter(
            app: "notes",
            since: MeaningFixture.start,
            until: MeaningFixture.start.addingTimeInterval(60)
        )
        let nearest = try search.nearestMoments(to: [1], filter: filter, limit: .max)
        #expect(nearest.matches == [.init(ownerID: winner.rowID, chunk: 1, similarity: -1)])
        let all = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 1)
        let lastID = try #require(pending.first { $0.moment.text == "end" }?.rowID)
        #expect(all.matches == [.init(ownerID: lastID, chunk: 0, similarity: .infinity)])
    }
}
