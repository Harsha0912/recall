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
        for limit in [0, 1, 3, 20, 59, 60, 200] {
            let straight = try search.nearestMoments(
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            let filtered = try search.nearestOneByOne(
                .moment,
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            #expect(straight == filtered)
            #expect(straight.count == min(limit, 60))
            #expect(
                try search.nearestDirectly(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                ) == straight
            )
        }
    }

    @Test func aVectorIDReusedDuringAScanNeverLendsItsOldScore() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        try link(1, to: 1, chunk: 0, in: database)
        try link(2, to: 2, chunk: 0, in: database)
        let old = try link(9, to: 3, chunk: 0, in: database)
        let search = MeaningSearch(store: database.embeddings, model: model)

        let found = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 5) {
            _ = try database.moments.delete(
                from: MeaningFixture.start.addingTimeInterval(120),
                to: .distantFuture
            )
            #expect(try link(-5, to: 1, chunk: 1, in: database) == old)
        }

        #expect(
            found == [
                .init(ownerID: 2, chunk: 0, similarity: 2),
                .init(ownerID: 1, chunk: 0, similarity: 1),
            ]
        )
    }

    @discardableResult
    private func link(_ score: Float, to row: Int, chunk: Int, in database: RecallDatabase) throws
        -> Int64
    {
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

    @Test(arguments: [0, 1, 700])
    func aStraightScanReadsPastAFullPageOfSharedVectors(extra: Int) throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        let count = EmbeddingStore.chunkPageSize + extra
        try database.inTransaction {
            for chunk in 0..<count - 1 {
                try link(Float(chunk % 5), to: 1 + chunk % 2, chunk: chunk, in: database)
            }
            try link(9, to: 3, chunk: 0, in: database)
        }
        let search = MeaningSearch(store: database.embeddings, model: model)

        let straight = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 3)

        #expect(straight.first == .init(ownerID: 3, chunk: 0, similarity: 9))
        #expect(
            try straight
                == search.nearestOneByOne(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: 3
                )
        )
    }

    @Test func aMomentIndexedDuringAScanWaitsForTheNextSearch() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        try link(1, to: 1, chunk: 0, in: database)
        try link(2, to: 2, chunk: 0, in: database)
        let search = MeaningSearch(store: database.embeddings, model: model)
        let old: [MeaningSearch.Match] = [
            .init(ownerID: 2, chunk: 0, similarity: 2),
            .init(ownerID: 1, chunk: 0, similarity: 1),
        ]

        let during = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 5) {
            try link(9, to: 3, chunk: 0, in: database)
        }
        let next = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 5)

        #expect(during == old)
        #expect(next == [.init(ownerID: 3, chunk: 0, similarity: 9)] + old)
    }

    @Test func hiddenMomentsNeverUseUpPlacesInASearch() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        try fixture.addMoment("shown", app: "Notes")
        for index in 1...3 { try fixture.addMoment("kept back \(index)", app: "Vault") }
        for row in 1...4 { try link(Float(row), to: row, chunk: 0, in: database) }
        let hidden = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
        let search = MeaningSearch(store: hidden.embeddings, model: model)

        #expect(
            try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 1)
                == [.init(ownerID: 1, chunk: 0, similarity: 1)]
        )
    }

    @Test func recordingsOfRecallsOwnWindowsStayOutOfAStraightScan() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        let count = 1_200
        for index in 0..<count {
            let copied = index % 4 != 0
            try database.moments.insert(
                Moment(
                    timestamp: MeaningFixture.start.addingTimeInterval(Double(index) * 60),
                    appName: copied ? "Recall" : "Notes",
                    bundleID: copied ? OwnApp.bundleID : "com.example.notes",
                    windowTitle: "Page",
                    text: "moment \(index)",
                    source: .accessibility
                )
            )
        }
        var random = SeededGenerator(seed: 0xC0B1)
        try database.inTransaction {
            for row in 1...count {
                let copied = (row - 1) % 4 != 0
                let score = Float(Int.random(in: -9...9, using: &random)) + (copied ? 4 : 0)
                try link(score, to: row, chunk: 0, in: database)
            }
        }
        let search = MeaningSearch(store: database.embeddings, model: model)
        for limit in [0, 1, 10, 40, 120, 299, 300, 301, 2_000, Int.max] {
            let straight = try search.nearestMoments(
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            let filtered = try search.nearestOneByOne(
                .moment,
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            #expect(straight == filtered)
            #expect(straight.count == min(limit, 300))
            #expect(straight.allSatisfy { ($0.ownerID - 1) % 4 == 0 })
        }
        for limit in [2_000, Int.max] {
            #expect(
                try search.nearestDirectly(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                )?.count == 300
            )
        }
        try database.inTransaction {
            for row in 1...count where (row - 1) % 4 != 0 {
                try link(50, to: row, chunk: 1, in: database)
            }
        }
        #expect(
            try search.nearestDirectly(.moment, to: [1], filter: VectorFilter(), limit: 10) == nil
        )
        #expect(
            try search.nearestMoments(to: [1], filter: VectorFilter(), limit: 10)
                == search.nearestOneByOne(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: 10
                )
        )
    }

    @Test func aStraightScanWithHideRulesFindsExactlyWhatAFilteredOneDoes() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        var random = SeededGenerator(seed: 0xFEED)
        let count = 900
        for index in 0..<count {
            let app = ["Notes", "Vault", "Safari", "Vault", "Recall"][index % 5]
            let moment = Moment(
                timestamp: MeaningFixture.start.addingTimeInterval(Double(index) * 60),
                appName: app,
                bundleID: app == "Recall"
                    ? OwnApp.bundleID : "com.example.\(app.lowercased())",
                windowTitle: "Page",
                url: app == "Safari"
                    ? "https://\(index % 8 == 2 ? "bank" : "news").example/\(index)" : nil,
                text: "moment \(index)",
                source: .accessibility,
                updatedAt: MeaningFixture.start.addingTimeInterval(Double(index) * 60 + 30)
            )
            try database.moments.insert(moment)
        }
        try database.inTransaction {
            for index in 0..<3_000 {
                let row = 1 + Int.random(in: 0..<count, using: &random)
                let raised: Float = row % 4 == 2 ? 20 : 0
                let score = Float(Int.random(in: -9...9, using: &random)) + raised
                try link(score, to: row, chunk: index, in: database)
            }
        }
        let start = MeaningFixture.start
        let rules = [
            ShareFilter(bundleIDs: ["com.example.vault"], hosts: []),
            ShareFilter(bundleIDs: [], hosts: ["bank.example"]),
            ShareFilter(bundleIDs: ["com.example.vault", "com.example.notes"], hosts: ["example"]),
            ShareFilter(
                bundleIDs: [],
                hosts: [],
                intervals: [
                    .init(
                        bundleID: "com.example.notes",
                        start: start.addingTimeInterval(6_000),
                        end: start.addingTimeInterval(30_000)
                    )
                ]
            ),
        ]
        for rule in rules {
            let view = database.hiding(rule)
            let search = MeaningSearch(store: view.embeddings, model: model)
            for limit in [0, 1, 10, 30, 120, 400, 1_000] {
                let straight = try search.nearestMoments(
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                )
                let filtered = try search.nearestOneByOne(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                )
                #expect(straight == filtered)
            }
        }
    }

    @Test(arguments: [999, 1_000, 1_001])
    func howManyAreHiddenNeverShowsInWhichLimitsStartAgain(hidden: Int) throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        try database.inTransaction {
            for index in 0..<hidden + 400 {
                try fixture.addMoment(
                    "moment \(index)",
                    app: index < hidden ? "Vault" : "Notes",
                    minutes: Double(index)
                )
            }
            for row in 1...hidden + 400 {
                try link(Float(-row), to: row, chunk: 0, in: database)
            }
        }
        let view = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
        let search = MeaningSearch(store: view.embeddings, model: model)
        for limit in [1, 2, 30, 59, 60, 100, 299, 300] {
            let straight = try search.nearestDirectly(
                .moment,
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            #expect((straight == nil) == (hidden > 1_000))
            let found = try search.nearestMoments(to: [1], filter: VectorFilter(), limit: limit)
            #expect(found.map(\.ownerID) == (1...limit).map { Int64(hidden + $0) })
            #expect(straight == nil || straight == found)
        }
        for limit in [301, 400, 5_000, Int.max] {
            #expect(
                try search.nearestDirectly(
                    .moment,
                    to: [1],
                    filter: VectorFilter(),
                    limit: limit
                ) == nil
            )
            #expect(
                try search.nearestMoments(to: [1], filter: VectorFilter(), limit: limit).count
                    == min(limit, 400)
            )
        }
    }

    @Test func rightAnswersUnderHideRulesComeFromTheStraightScan() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        try fixture.addMoment("shown", app: "Notes")
        try fixture.addMoment("kept back", app: "Vault")
        try fixture.addMoment("also shown", app: "Notes")
        for row in 1...3 { try link(Float(row), to: row, chunk: 0, in: database) }
        let view = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
        let search = MeaningSearch(store: view.embeddings, model: model)

        let found = try search.nearestDirectly(
            .moment,
            to: [1],
            filter: VectorFilter(),
            limit: 5
        )
        #expect(found?.map(\.ownerID) == [3, 1])

        let during = try search.nearestDirectly(
            .moment,
            to: [1],
            filter: VectorFilter(),
            limit: 5
        ) {
            _ = try database.moments.delete(
                from: MeaningFixture.start,
                to: MeaningFixture.start.addingTimeInterval(1)
            )
        }
        #expect(during == nil)
    }

    @Test func recallsOwnWindowsStayOutUnderHideRulesEvenWhenTheyMayBeShared() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        try fixture.addMoment("original", app: "Notes")
        let copy = Moment(
            timestamp: MeaningFixture.start.addingTimeInterval(60),
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "Quick Search",
            text: "copy",
            source: .accessibility
        )
        try database.moments.insert(copy)
        for row in 1...2 { try link(Float(row), to: row, chunk: 0, in: database) }
        var rule = ShareFilter(bundleIDs: ["com.example.vault"], hosts: [])
        rule.windowCopies = WindowCopyRange(after: 1, through: 2, newest: copy.id)
        let search = MeaningSearch(store: database.hiding(rule).embeddings, model: model)

        let straight = try search.nearestDirectly(
            .moment,
            to: [1],
            filter: VectorFilter(),
            limit: 5
        )
        #expect(straight?.map(\.ownerID) == [1])
        #expect(
            try search.nearestDirectly(
                .moment,
                to: [1],
                filter: VectorFilter(since: .distantPast),
                limit: 5
            )?.map(\.ownerID) == [1]
        )
        #expect(
            try database.hiding(rule).embeddings.owners(.moment, since: .distantPast, until: nil)
                == [1]
        )
        #expect(
            try search.nearestOneByOne(
                .moment,
                to: [1],
                filter: VectorFilter(),
                limit: 5
            ).map(\.ownerID) == [1]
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
            let filtered = try search.nearestOneByOne(
                .transcript,
                to: [1],
                filter: VectorFilter(),
                limit: limit
            )
            #expect(straight == filtered)
        }
    }

    private func addTimedMoments(_ count: Int, to database: RecallDatabase, seed: UInt64) throws {
        var random = SeededGenerator(seed: seed)
        try database.inTransaction {
            for index in 0..<count {
                let app = ["Notes", "Vault", "Notes", "Safari", "Recall"][index % 5]
                let minute = Double((index * 7) % count / 2)
                try database.moments.insert(
                    Moment(
                        timestamp: MeaningFixture.start.addingTimeInterval(minute * 60),
                        appName: app,
                        bundleID: app == "Recall"
                            ? OwnApp.bundleID : "com.example.\(app.lowercased())",
                        windowTitle: "Page",
                        text: "moment \(index)",
                        source: .accessibility
                    )
                )
            }
            for chunk in 0..<count * 2 {
                let score = Float(Int.random(in: -9...9, using: &random))
                try link(score, to: 1 + chunk % count, chunk: chunk / count, in: database)
            }
        }
    }

    @Test func aStraightScanWithATimeLimitFindsExactlyWhatOneByOneDoes() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        try addTimedMoments(2_000, to: database, seed: 0xDA7E)
        func minute(_ value: Double) -> Date {
            MeaningFixture.start.addingTimeInterval(value * 60)
        }
        let ranges: [(since: Date?, until: Date?, isStraight: Bool)] = [
            (nil, minute(1_000), true), (nil, minute(700), true), (nil, minute(3), true),
            (nil, minute(0), true), (minute(0), nil, true), (minute(640), nil, true),
            (minute(997), nil, true), (minute(5_000), nil, true),
            (minute(100), minute(800), true), (minute(100.5), minute(799.5), true),
            (minute(100), minute(130), false), (.distantPast, .distantFuture, true),
            (minute(.nan), minute(500), true), (minute(500), minute(.nan), true),
            (minute(-.infinity), minute(.infinity), true),
            (Date(timeIntervalSince1970: -5), minute(500), true),
        ]
        let views = [
            database, database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: [])),
        ]
        for view in views {
            let search = MeaningSearch(store: view.embeddings, model: model)
            for range in ranges {
                let filter = VectorFilter(since: range.since, until: range.until)
                for limit in [1, 10, 100, 300] {
                    let straight = try search.nearestDirectly(
                        .moment,
                        to: [1],
                        filter: filter,
                        limit: limit
                    )
                    let slow = try search.nearestOneByOne(
                        .moment,
                        to: [1],
                        filter: filter,
                        limit: limit
                    )
                    let label = "\(filter), \(limit)"
                    #expect((straight != nil) == range.isStraight, "\(label)")
                    #expect(straight == nil || straight == slow, "\(label)")
                    #expect(
                        try search.nearestMoments(to: [1], filter: filter, limit: limit) == slow,
                        "\(label)"
                    )
                }
            }
            for filter in [
                VectorFilter(app: "Notes"), VectorFilter(app: "Notes", until: minute(900)),
                VectorFilter(speaker: "me", until: minute(900)),
            ] {
                #expect(
                    try search.nearestDirectly(.moment, to: [1], filter: filter, limit: 10) == nil
                )
            }
        }
    }

    @Test(arguments: [10, 1_000, 1_001, 1_600])
    func hiddenMomentsNeverMakeASearchWithATimeLimitStartAgain(hidden: Int) throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        let count = hidden + 400
        try database.inTransaction {
            for index in 0..<count + 1_500 {
                try fixture.addMoment(
                    "moment \(index)",
                    app: index < hidden || index >= count ? "Vault" : "Notes",
                    minutes: Double(index)
                )
                let score = index < count ? -index : index
                try link(Float(score), to: index + 1, chunk: 0, in: database)
            }
        }
        let view = database.hiding(ShareFilter(bundleIDs: ["com.example.vault"], hosts: []))
        let search = MeaningSearch(store: view.embeddings, model: model)
        let filter = VectorFilter(
            until: MeaningFixture.start.addingTimeInterval(Double(count) * 60)
        )
        for limit in [1, 100, 300] {
            let straight = try search.nearestDirectly(
                .moment,
                to: [1],
                filter: filter,
                limit: limit
            )
            #expect(straight?.map(\.ownerID) == (1...limit).map { Int64(hidden + $0) })
            #expect(
                try straight
                    == search.nearestOneByOne(.moment, to: [1], filter: filter, limit: limit)
            )
        }
    }

    @Test func aMomentThatBecomesHiddenDuringAScanWithATimeLimitIsLeftOut() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        for row in 1...3 { try link(Float(row), to: row, chunk: 0, in: database) }
        let hiddenFrom = MeaningFixture.start.addingTimeInterval(600)
        let rule = ShareFilter(
            intervals: [
                .init(
                    bundleID: "com.example.notes",
                    start: hiddenFrom,
                    end: hiddenFrom.addingTimeInterval(600)
                )
            ]
        )
        let search = MeaningSearch(store: database.hiding(rule).embeddings, model: model)
        let filter = VectorFilter(since: .distantPast)
        #expect(
            try search.nearestDirectly(.moment, to: [1], filter: filter, limit: 5)?
                .map(\.ownerID) == [3, 2, 1]
        )
        let during = try search.nearestDirectly(.moment, to: [1], filter: filter, limit: 5) {
            let grow = try database.database.prepare(
                "UPDATE moments SET updated_at = ? WHERE rowid = 3"
            )
            try grow.bind(hiddenFrom.addingTimeInterval(60), at: 1)
            _ = try grow.step()
        }
        #expect(during?.map(\.ownerID) == [2, 1])
    }

    @Test func aDeleteDuringAScanWithATimeLimitStartsItAgain() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        for index in 0..<3 { try fixture.addMoment("moment \(index)", minutes: Double(index)) }
        for row in 1...3 { try link(Float(row), to: row, chunk: 0, in: database) }
        let search = MeaningSearch(store: database.embeddings, model: model)
        let filter = VectorFilter(until: MeaningFixture.start.addingTimeInterval(600))
        #expect(
            try search.nearestDirectly(.moment, to: [1], filter: filter, limit: 5)?
                .map(\.ownerID) == [3, 2, 1]
        )
        let during = try search.nearestDirectly(.moment, to: [1], filter: filter, limit: 5) {
            _ = try database.moments.delete(
                from: MeaningFixture.start.addingTimeInterval(120),
                to: .distantFuture
            )
        }
        #expect(during == nil)
    }

    @Test func manyRecordsAtTheSameTimeAreAllListed() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let database = fixture.database
        let page = EmbeddingStore.chunkPageSize
        var times: [Double] = []
        for (time, count) in [(10.0, 3), (20, 2 * page + 5), (30, page - 1), (40, page), (50, 7)] {
            times += Array(repeating: time, count: count)
        }
        try database.inTransaction {
            let moment = try database.database.prepare(
                """
                INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
                VALUES (?1, ?2, 'Notes', 'com.example.notes', '', 'words', 'accessibility')
                """
            )
            let speech = try database.database.prepare(
                """
                INSERT INTO transcript_segments (stream, started_at, ended_at, text)
                VALUES ('mic', ?1, ?1 + 5, 'words')
                """
            )
            for (index, time) in times.enumerated() {
                try moment.reset()
                try moment.bind("moment-\(index)", at: 1)
                try moment.bind(time, at: 2)
                _ = try moment.step()
                try speech.reset()
                try speech.bind(time, at: 1)
                _ = try speech.step()
            }
        }
        func date(_ time: Double?) -> Date? { time.map(Date.init(timeIntervalSince1970:)) }
        for kind in EmbeddedKind.allCases {
            for (since, until) in [
                (10.0, nil), (nil, 50.0), (20, 40), (20, 20), (15, 30), (40, 41), (60, nil),
            ] as [(Double?, Double?)] {
                let found = try database.embeddings.owners(
                    kind,
                    since: date(since),
                    until: date(until)
                )
                let wanted = times.indices.filter {
                    times[$0] >= since ?? 0 && times[$0] < until ?? 100
                }
                #expect(found == Set(wanted.map { Int64($0 + 1) }))
            }
            #expect(try database.embeddings.owners(kind, since: nil, until: nil) == nil)
        }
    }

    @Test func aStraightSpeechScanWithATimeLimitFindsExactlyWhatOneByOneDoes() throws {
        let fixture = try MeaningFixture()
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let owners = try (0..<700).map {
            try #require(
                try fixture.addTranscript("row \($0)", minutes: Double($0 * 3 % 700)).id
            )
        }
        var random = SeededGenerator(seed: 0x5A1D)
        let rows = (0..<1_400).map { index in
            StoredVector(
                ownerID: owners[index % 700],
                chunk: index / 700,
                vector: [Float(Int.random(in: -4...4, using: &random))]
            )
        }
        try insert(rows[...], into: fixture.database)
        let search = MeaningSearch(store: fixture.database.embeddings, model: model)
        func minute(_ value: Double) -> Date {
            MeaningFixture.start.addingTimeInterval(value * 60)
        }
        for (since, until) in [
            (nil, minute(350)), (minute(350), nil), (minute(20), minute(690)),
        ] as [(Date?, Date?)] {
            let filter = VectorFilter(since: since, until: until)
            for limit in [1, 40, 1_000] {
                let straight = try search.nearestDirectly(
                    .transcript,
                    to: [1],
                    filter: filter,
                    limit: limit
                )
                #expect(straight?.isEmpty == false)
                #expect(
                    try straight
                        == search.nearestOneByOne(
                            .transcript,
                            to: [1],
                            filter: filter,
                            limit: limit
                        )
                )
            }
        }
    }
}
