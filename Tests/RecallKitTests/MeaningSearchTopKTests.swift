import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

struct MeaningSearchTopKTests {
    private let model = "synthetic-top-k"

    @Test(arguments: [1, EmbeddingStore.smallestPart])
    func interleavedTranscriptChunksMatchAllOwners(smallestPart: Int) throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let search = MeaningSearch(
            store: fixture.database.embeddings,
            model: model,
            smallestPart: smallestPart,
            parts: 3
        )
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
                #expect(actual == Array(ranked.prefix(limit)), "rows \(end), limit \(limit)")
            }
        }
        let filtered = try search.nearestTranscripts(
            to: [1],
            filter: VectorFilter(speaker: "b"),
            limit: 7
        )
        let speakerB = rows.filter { !owners.prefix(2).contains($0.ownerID) }
        #expect(filtered == Array(allOwners(speakerB).prefix(7)))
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

    @Test(arguments: [1, EmbeddingStore.smallestPart])
    func momentFiltersAndInvalidScoresPreserveTheFirstWinningChunk(smallestPart: Int) throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = fixture.database.embeddings
        let search = MeaningSearch(store: store, model: model, smallestPart: smallestPart, parts: 3)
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
        let matches = try search.nearestMoments(to: [1], filter: filter, limit: .max)
        #expect(matches == [.init(ownerID: winner.rowID, chunk: 1, similarity: -1)])
        let all = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 1)
        let lastID = try #require(pending.first { $0.moment.text == "end" }?.rowID)
        #expect(all == [.init(ownerID: lastID, chunk: 0, similarity: .infinity)])
    }

    @Test func vectorsAreSplitIntoPartsThatCoverEveryRowOnce() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let store = fixture.database.embeddings
        #expect(try store.vectorRows(.transcript, parts: 3).isEmpty)
        let owner = try #require(try fixture.addTranscript("row").id)
        let rows = (0..<100).map { StoredVector(ownerID: owner, chunk: $0, vector: [1]) }
        try insert(rows[...], into: fixture.database)

        let parts = try store.vectorRows(.transcript, parts: 3, smallestPart: 1)

        #expect(parts.count == 3)
        #expect(parts.flatMap(Array.init) == Array(1...100))
        #expect(try store.vectorRows(.transcript, parts: 3) == [1...100])
    }

    @Test func aCancelledSearchStopsInEveryPart() async throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let owner = try #require(try fixture.addTranscript("row").id)
        let rows = (0..<100).map { StoredVector(ownerID: owner, chunk: $0, vector: [1]) }
        try insert(rows[...], into: fixture.database)
        let search = MeaningSearch(
            store: fixture.database.embeddings,
            model: model,
            smallestPart: 1,
            parts: 3
        )

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try search.nearestTranscripts(to: [1], filter: VectorFilter(), limit: 5)
        }

        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
