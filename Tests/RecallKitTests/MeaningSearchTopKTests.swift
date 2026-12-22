import Foundation
import RecallCore
import RecallEmbeddings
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
        let matches = try search.nearestMoments(to: [1], filter: filter, limit: .max)
        #expect(matches == [.init(ownerID: winner.rowID, chunk: 1, similarity: -1)])
        let all = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 1)
        let lastID = try #require(pending.first { $0.moment.text == "end" }?.rowID)
        #expect(all == [.init(ownerID: lastID, chunk: 0, similarity: .infinity)])
    }

    @Test func aStraightScanRanksExactlyLikeAFilteredOne() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<60 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        var random = SeededGenerator(seed: 0xCAFE)
        try database.inTransaction {
            let shared = try database.database.prepare(
                "INSERT INTO embedding_vectors (id, chunk_key, vector) VALUES (?, randomblob(16), ?)"
            )
            let chunk = try database.database.prepare(
                """
                INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
                SELECT rowid, ?2, ?3, coalesce(?4, zeroblob(0)), ?5 FROM moments ORDER BY rowid LIMIT 1 OFFSET ?1
                """
            )
            for id in 1...6_000 where id % 7 != 0 {
                let size = id % 11 == 0 ? 2 : 1
                let score = id % 17 == 0 ? .nan : Float(Int.random(in: -4...4, using: &random))
                try shared.reset()
                try shared.bind(id * 3, at: 1)
                try shared.bind(VectorBlob.encode(Array(repeating: score, count: size)), at: 2)
                _ = try shared.step()
                let inline = id % 5 == 0
                try chunk.reset()
                try chunk.bind(Int.random(in: 0..<60, using: &random), at: 1)
                try chunk.bind(id % 13 == 0 ? "another model" : model, at: 2)
                try chunk.bind(id, at: 3)
                try chunk.bind(inline ? VectorBlob.encode([score]) : Data(), at: 4)
                try chunk.bind(inline ? nil : Int64(id * 3), at: 5)
                _ = try chunk.step()
            }
        }
        let search = MeaningSearch(store: database.embeddings, model: model)
        let everything = VectorFilter(since: .distantPast)
        #expect(database.embeddings.canScanDirectly(VectorFilter()))
        #expect(!database.embeddings.canScanDirectly(everything))
        for limit in [0, 1, 3, 20, 59, 60, 200] {
            let straight = try search.nearestMoments(
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            let filtered = try search.nearestMoments(to: [1], filter: everything, limit: limit)
            #expect(straight == filtered)
            #expect(straight.count == min(limit, 60))
        }
    }

    @Test func aVectorIDReusedDuringAScanNeverLendsItsOldScore() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        func link(_ score: Float, to row: Int, chunk: Int) throws -> Int64 {
            let vector = try database.database.prepare(
                "INSERT INTO embedding_vectors (chunk_key, vector) VALUES (randomblob(16), ?)"
            )
            try vector.bind(VectorBlob.encode([score]), at: 1)
            _ = try vector.step()
            let id = database.database.lastInsertRowID
            let link = try database.database.prepare(
                """
                INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
                VALUES (?, ?, ?, zeroblob(0), ?)
                """
            )
            try link.bind(row, at: 1)
            try link.bind(model, at: 2)
            try link.bind(chunk, at: 3)
            try link.bind(id, at: 4)
            _ = try link.step()
            return id
        }
        _ = try link(1, to: 1, chunk: 0)
        _ = try link(2, to: 2, chunk: 0)
        let old = try link(9, to: 3, chunk: 0)
        let search = MeaningSearch(store: database.embeddings, model: model)

        let found = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 5) {
            _ = try database.moments.delete(
                from: MeaningFixture.start.addingTimeInterval(120),
                to: .distantFuture
            )
            #expect(try link(-5, to: 1, chunk: 1) == old)
        }

        #expect(
            found == [
                .init(ownerID: 2, chunk: 0, similarity: 2),
                .init(ownerID: 1, chunk: 0, similarity: 1),
            ]
        )
    }

    @Test func aStraightSpeechScanRanksExactlyLikeAFilteredOne() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let owners = try (0..<40).map {
            try #require(try fixture.addTranscript("row \($0)", minutes: Double($0)).id)
        }
        var random = SeededGenerator(seed: 0xBEEF)
        let rows = (0..<1_500).map { index in
            let score = index % 17 == 0 ? .nan : Float(Int.random(in: -4...4, using: &random))
            return StoredVector(
                ownerID: owners[Int.random(in: 0..<owners.count, using: &random)],
                chunk: index,
                vector: Array(repeating: score, count: index % 11 == 0 ? 2 : 1)
            )
        }
        try insert(rows[...], into: fixture.database)
        let search = MeaningSearch(store: fixture.database.embeddings, model: model)
        for limit in [1, 7, 39, 40, 200] {
            let straight = try search.nearestTranscripts(
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            let filtered = try search.nearestTranscripts(
                to: [1],
                filter: VectorFilter(since: .distantPast),
                limit: limit
            )
            #expect(straight == filtered)
        }
    }

    @Test func keptVectorsFindExactlyWhatAFullScanFinds() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<200 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        let owners = try (0..<50).map {
            try #require(try fixture.addTranscript("row \($0)", minutes: Double($0)).id)
        }
        var random = SeededGenerator(seed: 0xD00D)
        func unit() -> [Float] {
            VectorMath.normalized((0..<48).map { _ in Float.random(in: -1...1, using: &random) })
        }
        let pool = (0..<300).map { _ in unit() }
        func fill(_ range: Range<Int>) throws {
            try database.inTransaction {
                for index in range {
                    var vector = Bool.random(using: &random) ? unit() : pool[index % 300]
                    if index % 97 == 0 { vector[3] = .nan }
                    if index % 101 == 0 { vector[5] = .infinity }
                    if index % 89 == 0 { vector = [1] }
                    let shared = try database.database.prepare(
                        """
                        INSERT INTO embedding_vectors (chunk_key, vector)
                        VALUES (randomblob(16), ?)
                        """
                    )
                    try shared.bind(VectorBlob.encode(vector), at: 1)
                    _ = try shared.step()
                    let id = database.database.lastInsertRowID
                    let own = index % 5 == 0
                    let link = try database.database.prepare(
                        """
                        INSERT INTO moment_embeddings (moment_rowid, model, chunk, vector, vector_id)
                        VALUES (?, ?, ?, ?, ?)
                        """
                    )
                    try link.bind(Int.random(in: 1...200, using: &random), at: 1)
                    try link.bind(index % 13 == 0 ? "another model" : model, at: 2)
                    try link.bind(index, at: 3)
                    try link.bind(own ? VectorBlob.encode(vector) : Data(), at: 4)
                    try link.bind(own ? nil : id, at: 5)
                    _ = try link.step()
                }
            }
            let speech = range.map { index in
                StoredVector(
                    ownerID: owners[Int.random(in: 0..<50, using: &random)],
                    chunk: index,
                    vector: index % 3 == 0 ? pool[index % 300] : unit()
                )
            }
            try insert(speech[...], into: database)
        }
        let plain = MeaningSearch(store: database.embeddings, model: model)
        let vectors = KeptVectors()
        var kept = plain
        kept.kept = vectors
        let small = KeptVectors(mostBytes: 1_000)
        var tooSmall = plain
        tooSmall.kept = small
        func compare() throws {
            for limit in [1, 5, 40, 199, 200, 500] {
                let query = Bool.random(using: &random) ? unit() : pool[limit % 300]
                for search in [kept, tooSmall] {
                    #expect(
                        try search.nearestMoments(to: query, filter: VectorFilter(), limit: limit)
                            == plain.nearestMoments(
                                to: query,
                                filter: VectorFilter(),
                                limit: limit
                            )
                    )
                    #expect(
                        try search.nearestTranscripts(
                            to: query,
                            filter: VectorFilter(),
                            limit: limit
                        )
                            == plain.nearestTranscripts(
                                to: query,
                                filter: VectorFilter(),
                                limit: limit
                            )
                    )
                }
            }
        }
        try fill(0..<2_000)
        try compare()
        #expect(!vectors.isEmpty)
        #expect(small.isEmpty)
        try fill(2_000..<2_700)
        try compare()
        _ = try database.moments.delete(
            from: MeaningFixture.start.addingTimeInterval(150 * 60),
            to: .distantFuture
        )
        try compare()
        vectors.forget()
        #expect(vectors.isEmpty)
        try compare()
    }
}
