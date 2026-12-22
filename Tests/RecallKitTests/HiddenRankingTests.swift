import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private let rules = ShareFilter(bundleIDs: ["com.example.vault"], hosts: ["bank.example"])

private func save(
    _ text: String,
    bundleID: String,
    url: String? = nil,
    at offset: Double,
    in fixture: MeaningFixture
) throws {
    try fixture.database.moments.insert(
        Moment(
            timestamp: MeaningFixture.start.addingTimeInterval(offset),
            appName: "App",
            bundleID: bundleID,
            windowTitle: "Page",
            url: url,
            text: text,
            source: .accessibility
        )
    )
}

@Test(arguments: [(40, 130), (900, 600), (1_250, 130)])
func hiddenAndDeletedMomentsStayOutOfTheRankingForAIApps(hidden: Int, visible: Int) async throws {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.database.inTransaction {
        for index in 0..<hidden {
            let text = "secret Porto venue eighty \(index)"
            let at = Double(index) * 20
            if index.isMultiple(of: 2) {
                try save(text, bundleID: "com.example.vault", at: at, in: fixture)
            } else {
                let url = "https://bank.example/\(index)"
                try save(text, bundleID: "com.example.web", url: url, at: at, in: fixture)
            }
        }
        for index in 0..<visible {
            let text = "shown Porto trip \(index) with trains and hotels"
            try save(text, bundleID: "com.example.notes", at: 30_000 + Double(index), in: fixture)
        }
        let answer = "shown The Porto venue only holds eighty people"
        try save(answer, bundleID: "com.example.notes", at: 40_000, in: fixture)
        try save("copy Porto venue eighty", bundleID: OwnApp.bundleID, at: 50_000, in: fixture)
        try save(
            "deleted Porto venue eighty",
            bundleID: "com.example.notes",
            at: 60_000,
            in: fixture
        )
    }
    try fixture.addTranscript("shown we said the Porto venue holds eighty", minutes: 700)
    let engine = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })
    try fixture.database.moments.deleteMoments(
        since: MeaningFixture.start.addingTimeInterval(59_000)
    )

    let view = fixture.database.hiding(rules)
    let words = try #require(try await engine.embed(["Porto venue"], as: .query).first)
    let search = MeaningSearch(store: view.embeddings, model: engine.modelID)
    for limit in [1, 42, 160, 300] {
        let oneByOne = try search.nearestOneByOne(
            .moment,
            to: words,
            filter: VectorFilter(),
            limit: limit
        )
        #expect(!oneByOne.isEmpty)
        for filter in [VectorFilter(), VectorFilter(since: .distantPast)] {
            let straight = try search.nearestDirectly(
                .moment,
                to: words,
                filter: filter,
                limit: limit
            )
            #expect((straight == nil) == (hidden > 1_000 && filter.since == nil))
            #expect(straight == nil || straight == oneByOne)
        }
    }

    let everything = try await fixture.service(engine: engine).search(
        SearchRequest(query: "Porto vennue eighty", limit: 5)
    )
    #expect(everything.items.contains { $0.text.hasPrefix("secret") })

    let shared = SearchService(database: view, engine: engine)
    let searches: [(query: String, mode: SearchMode, isWeak: Bool?)] = [
        ("Porto vennue eighty", .hybrid, nil), ("Porto venue eighty", .hybrid, false),
        ("Porto venue eighty", .meaning, false), ("zxqvbn flurbleglorp", .hybrid, true),
    ]
    for (query, mode, isWeak) in searches {
        for limit in [1, 5, 40, 100] {
            var request = SearchRequest(query: query, mode: mode, limit: limit)
            let fast = try await shared.search(request)
            request.since = .distantPast
            let dated = try await shared.search(request)
            let label = "\(query), \(mode), \(limit)"
            #expect(fast == dated, "\(label)")
            if let isWeak {
                #expect((fast.note == SearchService.weakMatchNote) == isWeak, "\(label)")
            }
            #expect(!fast.items.isEmpty, "\(label)")
            #expect(fast.items.allSatisfy { $0.text.hasPrefix("shown") }, "\(label)")
            #expect(
                !fast.items.contains { item in
                    ["secret", "copy", "deleted"].contains { item.snippet.contains($0) }
                },
                "\(label)"
            )
        }
    }
}
