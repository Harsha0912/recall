import Foundation
import RecallEmbeddings
import RecallTestSupport
import Testing

@testable import RecallKit

private func weakMatchService(transcript: String? = nil) async throws -> SearchService {
    let fixture = try MeaningFixture()
    try fixture.addMoment("the dentist moved my appointment")
    if let transcript { try fixture.addTranscript(transcript) }
    let engine = HashingEmbeddingEngine(modelID: EmbeddingModel.bgeSmallEnglish.id)
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })
    return fixture.service(engine: engine)
}

@Test(arguments: [SearchMode.hybrid, .meaning])
func aNonsenseQuerySaysItsMeaningHitsAreWeak(mode: SearchMode) async throws {
    let service = try await weakMatchService()

    let response = try await service.search(
        SearchRequest(query: "zxqvbn flurbleglorp", mode: mode)
    )

    #expect(response.items.map(\.text) == ["the dentist moved my appointment"])
    #expect(response.note == SearchService.weakMatchNote)
}

@Test func aCloseMeaningHitHasNoWeakMatchNote() async throws {
    let service = try await weakMatchService()

    let response = try await service.search(
        SearchRequest(query: "notes untitled dentist moved appointment", mode: .meaning)
    )

    #expect(response.items.map(\.text) == ["the dentist moved my appointment"])
    #expect(response.note == nil)
}

@Test func aKeywordHitInHybridHasNoWeakMatchNote() async throws {
    let service = try await weakMatchService()

    let hybrid = try await service.search(SearchRequest(query: "dentist"))
    let keyword = try await service.search(
        SearchRequest(query: "zxqvbn flurbleglorp", mode: .keyword)
    )

    #expect(hybrid.items.first?.foundBy.contains(.keyword) == true)
    #expect(hybrid.note == nil)
    #expect(keyword.items.isEmpty)
    #expect(keyword.note == nil)
}

@Test func onlyTheShippedModelsHaveAWeakMatchFloor() throws {
    let expected: [(EmbeddingModel, [Float])] = [
        (.potionBase8M, [0.25, 0.25, 0.262, 0.274, 0.286, 0.286]),
        (.bgeSmallEnglish, [0.558, 0.558, 0.582, 0.606, 0.63, 0.63]),
    ]
    for (model, floors) in expected {
        for (searched, floor) in zip([0, 20, 200, 2_000, 20_000, 2_000_000], floors) {
            let actual = try #require(
                MeaningSearch.weakMatchFloor(model: model.id, searched: searched)
            )
            #expect(abs(actual - floor) < 0.0001, "\(model.id) over \(searched)")
        }
    }
    #expect(MeaningSearch.weakMatchFloor(model: "hashing-test", searched: 20) == nil)
}

private struct PlacedEngine: EmbeddingEngine {
    let modelID: String
    let dimensions = 2
    let maxCharacters = 200

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        texts.map { text in
            guard purpose == .document else { return [1, 0] }
            let words = text.split(whereSeparator: \.isWhitespace)
            let similarity = words.compactMap { Float($0) }.first ?? 0
            return [similarity, (1 - similarity * similarity).squareRoot()]
        }
    }
}

private func note(
    model: EmbeddingModel,
    closest: String,
    others: Int,
    query: String = "zxqvbn flurbleglorp",
    until: Double? = nil
) async throws -> String? {
    let fixture = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let engine = PlacedEngine(modelID: model.id)
    try fixture.addTranscript(closest)
    for number in 0..<others {
        try fixture.addTranscript("0.1 remark \(number)", minutes: Double(number + 10))
    }
    try await EmbeddingIndexer(database: fixture.database, engine: engine, battery: .never)
        .indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })
    let response = try await fixture.service(engine: engine).search(
        SearchRequest(
            query: query,
            mode: .meaning,
            until: until.map { MeaningFixture.start.addingTimeInterval($0 * 60) }
        )
    )
    #expect(!response.items.isEmpty)
    return response.note
}

@Test(arguments: [
    (EmbeddingModel.bgeSmallEnglish, "0.567", "0.561"),
    (.bgeSmallEnglish, "0.585", "0.561"),
    (.bgeSmallEnglish, "0.597", "0.561"),
    (.potionBase8M, "0.262", "0.243"),
])
func aSmallHistoryKeepsGoodMatchesApartFromNonsense(
    model: EmbeddingModel,
    good: String,
    nonsense: String
) async throws {
    #expect(try await note(model: model, closest: good, others: 39) == nil)
    #expect(
        try await note(model: model, closest: nonsense, others: 39) == SearchService.weakMatchNote
    )
}

@Test func theSameMatchCountsForLessWhenMoreWasSearched() async throws {
    let model = EmbeddingModel.bgeSmallEnglish
    #expect(try await note(model: model, closest: "0.585", others: 19) == nil)
    #expect(
        try await note(model: model, closest: "0.585", others: 399) == SearchService.weakMatchNote
    )
    #expect(try await note(model: model, closest: "0.585", others: 399, until: 25) == nil)
}

@Test func sharedWordsMakeAMatchStronger() async throws {
    let model = EmbeddingModel.bgeSmallEnglish
    let closest = "0.5 amber lantern harbor"
    #expect(
        try await note(model: model, closest: closest, others: 19, query: "amber lantern zxqvbn")
            == nil
    )
    #expect(
        try await note(model: model, closest: closest, others: 19, query: "amber qwpz zxqvbn")
            == SearchService.weakMatchNote
    )
}

@Test func aCloseAudioMatchComesBeforeAWeakScreenResult() async throws {
    let query = "zxqvbn flurbleglorp"
    let service = try await weakMatchService(transcript: query)
    let one = try await service.search(SearchRequest(query: query, mode: .meaning, limit: 1))
    let both = try await service.search(SearchRequest(query: query, mode: .meaning, limit: 2))

    #expect(one.items.map(\.text) == [query])
    #expect(one.note == nil)
    #expect(both.items.map(\.text) == [query, "the dentist moved my appointment"])
    #expect(both.note == nil)
}
