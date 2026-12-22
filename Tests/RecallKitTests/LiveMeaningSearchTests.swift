import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

private let environment = ProcessInfo.processInfo.environment
private let liveModels = environment["RECALL_LIVE_EMBEDDINGS"] == "1"
private let liveBench = environment["RECALL_LIVE_BENCH"] == "1"

private func labelledFixture() throws -> MeaningFixture {
    let fixture = try MeaningFixture()
    for (index, passage) in MeaningSearchSamples.passages.enumerated() {
        try fixture.addMoment(
            passage.text,
            app: passage.app,
            title: passage.title,
            minutes: Double(index) * 60
        )
    }
    return fixture
}

private func rank(of expected: Int, in response: SearchResponse) -> Int? {
    let text = MeaningSearchSamples.passages[expected].text
    return response.items.firstIndex { $0.text == text }.map { $0 + 1 }
}

@Test(.enabled(if: liveModels), arguments: [HardwareTier.light, .heavy])
func liveRecallOnTheLabelledSet(tier: HardwareTier) async throws {
    let engine = try #require(EmbeddingEngines.engine(for: tier, folder: .standard()))
    let fixture = try labelledFixture()
    let started = Date()
    let indexed = try await EmbeddingIndexer(
        database: fixture.database,
        engine: engine,
        battery: .never
    ).indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400 * 60) })
    let indexSeconds = Date().timeIntervalSince(started)
    let service = SearchService(database: fixture.database, engine: engine)

    var lines = ["\(engine.modelID): indexed \(indexed) passages in \(indexSeconds) s"]
    for mode in SearchMode.allCases {
        var atOne = 0
        var atFive = 0
        for question in MeaningSearchSamples.questions {
            let request = SearchRequest(query: question.query, mode: mode, kind: .screen, limit: 5)
            let place = rank(of: question.expected, in: try await service.search(request))
            atOne += place == 1 ? 1 : 0
            atFive += place != nil ? 1 : 0
        }
        let total = MeaningSearchSamples.questions.count
        lines.append("  \(mode.rawValue): recall@1 \(atOne)/\(total), recall@5 \(atFive)/\(total)")
    }
    print(lines.joined(separator: "\n"))
    #expect(indexed == MeaningSearchSamples.passages.count)
}

@Test(.enabled(if: liveModels), arguments: [HardwareTier.light, .heavy])
func liveQueriesKeywordMissesAndMeaningFinds(tier: HardwareTier) async throws {
    let engine = try #require(EmbeddingEngines.engine(for: tier, folder: .standard()))
    let fixture = try labelledFixture()
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400 * 60) })
    let service = SearchService(database: fixture.database, engine: engine)
    let utc = try #require(TimeZone(identifier: "UTC"))

    for query in [
        "when does my plane leave for New York", "teeth cleaning appointment", "power bill amount",
    ] {
        let keyword = try await service.search(
            SearchRequest(query: query, mode: .keyword, limit: 1)
        )
        let meaning = try await service.search(
            SearchRequest(query: query, mode: .meaning, limit: 1)
        )
        print("\n$ recall search \"\(query)\" --mode keyword --limit 1")
        print(SearchItemFormatter.text(keyword, timeZone: utc))
        print("$ recall search \"\(query)\" --mode meaning --limit 1")
        print(SearchItemFormatter.text(meaning, timeZone: utc))
        #expect(keyword.items.isEmpty)
        #expect(!meaning.items.isEmpty)
    }
}

@Test(.enabled(if: liveModels), arguments: [HardwareTier.light, .heavy])
func liveWeakMatchNoteSplitsLabelledQuestionsFromNonsense(tier: HardwareTier) async throws {
    let engine = try #require(EmbeddingEngines.engine(for: tier, folder: .standard()))
    let fixture = try labelledFixture()
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400 * 60) })
    let service = SearchService(database: fixture.database, engine: engine)

    var flagged: [String] = []
    for question in MeaningSearchSamples.questions {
        let request = SearchRequest(query: question.query, mode: .meaning, kind: .screen, limit: 5)
        if try await service.search(request).note != nil {
            flagged.append(question.query)
        }
    }
    var unwarned: [String] = []
    for query in ["zxqvbn flurbleglorp", "qwpz vrrkl mmnt", "blorptastic znarf"] {
        let request = SearchRequest(query: query, mode: .meaning, kind: .screen, limit: 5)
        if try await service.search(request).note == nil { unwarned.append(query) }
    }
    #expect(
        flagged == (tier == .light ? ["model is overfitting"] : []),
        "\(engine.modelID) called these weak: \(flagged)"
    )
    #expect(
        unwarned == (tier == .light ? ["qwpz vrrkl mmnt"] : []),
        "\(engine.modelID) gave these no note: \(unwarned)"
    )
}

@Test(.enabled(if: liveModels), arguments: [HardwareTier.light, .heavy])
func liveEmbeddingSpeed(tier: HardwareTier) async throws {
    let engine = try #require(EmbeddingEngines.engine(for: tier, folder: .standard()))
    try await engine.prepare()
    let passages = MeaningSearchSamples.passages.map(\.text)
    let texts = (0..<256).map { index in
        var text = ""
        var next = index
        while text.count < 500 {
            text += passages[next % passages.count] + " "
            next += 7
        }
        return String(text.prefix(500))
    }

    let started = Date()
    for batch in stride(from: 0, to: texts.count, by: 16) {
        _ = try await engine.embed(Array(texts[batch..<batch + 16]), as: .document)
    }
    let perSecond = Double(texts.count) / Date().timeIntervalSince(started)

    print("\(engine.modelID): \(Int(perSecond)) texts of 500 characters per second")
    #expect(perSecond > 1)
}

@Test(.enabled(if: liveBench))
func liveBruteForceSearchOverOneHundredThousandVectors() async throws {
    let fixture = try MeaningFixture()
    let engine = HashingEmbeddingEngine(modelID: "bench", dimensions: 384, maxCharacters: 2_000)
    let words = ["budget", "flight", "dentist", "invoice", "kyoto", "pottery", "server", "rent"]
    for number in 0..<100_000 {
        let text = (0..<12).map { (position: Int) -> String in
            let pick: Int = (position * 7 + number * 13 + position * number) % words.count
            return words[pick]
        }
        try fixture.addMoment(text.joined(separator: " ") + " \(number)", minutes: -Double(number))
    }
    try await EmbeddingIndexer(
        database: fixture.database,
        engine: engine,
        battery: .never,
        batchSize: 500
    ).indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })
    let service = SearchService(database: fixture.database, engine: engine)

    var times: [Double] = []
    for _ in 0..<3 {
        let started = Date()
        _ = try await service.search(SearchRequest(query: "kyoto pottery", mode: .meaning))
        times.append(Date().timeIntervalSince(started) * 1_000)
    }
    print("100,000 vectors of 384 numbers: meaning search took \(times.map { Int($0) }) ms")
    #expect(try fixture.database.embeddings.vectorCount() == 100_000)
}
