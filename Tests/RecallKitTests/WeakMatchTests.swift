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

@Test func onlyTheShippedModelsHaveAWeakMatchFloor() {
    #expect(MeaningSearch.weakMatchFloor(model: EmbeddingModel.potionBase8M.id) == 0.25)
    #expect(MeaningSearch.weakMatchFloor(model: EmbeddingModel.bgeSmallEnglish.id) == 0.6)
    #expect(MeaningSearch.weakMatchFloor(model: "hashing-test") == nil)
}

@Test func anAudioMatchBeyondThePageCannotHideAWeakScreenResult() async throws {
    let query = "zxqvbn flurbleglorp"
    let service = try await weakMatchService(transcript: query)
    let one = try await service.search(SearchRequest(query: query, mode: .meaning, limit: 1))
    let both = try await service.search(SearchRequest(query: query, mode: .meaning, limit: 2))

    #expect(one.items.map(\.text) == ["the dentist moved my appointment"])
    #expect(one.note == SearchService.weakMatchNote)
    #expect(both.items.map(\.text) == ["the dentist moved my appointment", query])
    #expect(both.note == nil)
}
