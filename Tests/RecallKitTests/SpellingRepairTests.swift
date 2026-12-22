import Foundation
import RecallCore
import RecallEmbeddings
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private struct SpellingEngine: EmbeddingEngine {
    private let base = HashingEmbeddingEngine()
    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }
    var maxCharacters: Int { base.maxCharacters }
    var known: Set<String>? = ["road", "read", "budget", "budgets", "permission", "form", "from"]
    var embedding = true

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) async throws -> [[Float]] {
        guard embedding else { throw EmbeddingWorkerError.failed("made up") }
        return try await base.embed(texts, as: purpose)
    }

    func knownWords(_ words: [String]) async throws -> Set<String>? {
        known.map { $0.intersection(words) }
    }
}

private func filled(_ texts: [String]) async throws -> MeaningFixture {
    let fixture = try MeaningFixture()
    for (index, text) in texts.enumerated() {
        try fixture.addMoment(text, title: "Page \(index)", minutes: Double(index) * 10)
    }
    try await fixture.indexEverything()
    return fixture
}

private let pages = [
    "the permission dialog appears twice",
    "budget review for the garden",
    "lunch menu with soup",
]

@Test(arguments: ["permisson", "Permisson", "permisison", "permossion", "ermission", "permission?"])
func aMisspelledWordFindsWhatWasMeant(typed: String) async throws {
    let fixture = try await filled(pages)

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: typed))

    #expect(answer.items.first?.text == pages[0])
    #expect(answer.items.first?.foundBy.contains(.keyword) == true)
}

@Test func theAnswerSaysWhichWordItUsed() async throws {
    let fixture = try await filled(pages)
    let service = fixture.service(engine: SpellingEngine())

    let fixed = try await service.search(SearchRequest(query: "permisson dialog"))
    let exact = try await service.search(SearchRequest(query: "permission dialog"))

    #expect(fixed.note == "No “permisson” found. Showing “permission”.")
    #expect(fixed.respelledQuery == "permission dialog")
    #expect(exact.note == nil)
    #expect(exact.respelledQuery == nil)
}

@Test func twoMisspelledWordsAreBothFixed() async throws {
    let fixture = try await filled(pages)

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "budgte reviw"))

    #expect(answer.items.first?.text == pages[1])
    #expect(answer.respelledQuery == "budget review")
    #expect(answer.note == "No “budgte”, “reviw” found. Showing “budget”, “review”.")
}

@Test func twoWordsRunTogetherAreTakenApart() async throws {
    let fixture = try await filled(pages)

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "budgetreview"))

    #expect(answer.items.first?.text == pages[1])
    #expect(answer.respelledQuery == "budget review")
}

@Test func aRealWordIsNeverChanged() async throws {
    let fixture = try await filled(["read the letter", "read the news", "read the map"])

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "road"))

    #expect(answer.respelledQuery == nil)
    #expect(answer.items.allSatisfy { !$0.foundBy.contains(.keyword) })
}

@Test func aWordWithNothingCloseStaysAsTyped() async throws {
    let fixture = try await filled(pages)

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "zxqvbn"))

    #expect(answer.respelledQuery == nil)
}

@Test func exactMatchesComeFirstEvenWhenTheWordIsRare() async throws {
    let typed = "the permisson dialog as someone typed it"
    let many = (0..<25).map { "permission number \($0) was granted" }
    let fixture = try await filled(many + [typed])

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "permisson"))

    #expect(answer.items.first?.text == typed)
    #expect(answer.items.dropFirst().first?.text.hasPrefix("permission number") == true)
    #expect(answer.note == "Also showing “permission”.")
}

@Test func aRareWordIsNotReplacedByAnotherRareWord() async throws {
    let fixture = try await filled(["Marta called", "Marty called", "lunch"])

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "marta"))

    #expect(answer.respelledQuery == nil)
}

@Test func theOtherWordsDecideBetweenTwoLikelyFixes() async throws {
    let fixture = try await filled([
        "the snow tyre is in the garage", "a snore in the night", "a snore again", "one more snore",
        "another snore", "snore number five", "tyre shop", "garage door",
        "garage light", "garage sale",
    ])

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "snoe garage"))

    #expect(answer.respelledQuery == "snow garage")
}

@Test func anUnfinishedLastWordIsNotCalledMisspelled() async throws {
    let fixture = try await filled(pages)
    let service = fixture.service(engine: SpellingEngine())
    var typing = SearchRequest(query: "permiss")
    typing.matchLastWordPrefix = true
    var wrong = SearchRequest(query: "permisson")
    wrong.matchLastWordPrefix = true

    #expect(try await service.search(typing).respelledQuery == nil)
    #expect(try await service.search(wrong).respelledQuery == "permission")
}

@Test func spellingIsLeftAloneWhenSomeoneAsksForExactWords() async throws {
    let fixture = try await filled(pages)
    let service = fixture.service(engine: SpellingEngine())
    var phrase = SearchRequest(query: "permisson")
    phrase.phrase = true

    #expect(try await service.search(phrase).items.isEmpty)
    #expect(
        try await service.search(SearchRequest(query: "permisson", mode: .keyword)).items.isEmpty
    )
    let meaning = try await service.search(SearchRequest(query: "permisson", mode: .meaning))
    #expect(meaning.respelledQuery == nil)
}

@Test func aModelWithoutAWordListChangesNothing() async throws {
    let fixture = try await filled(pages)
    var engine = SpellingEngine()
    engine.known = nil

    let answer = try await fixture.service(engine: engine).search(SearchRequest(query: "permisson"))

    #expect(answer.respelledQuery == nil)
}

@Test func aFailedMeaningSearchDropsTheFixToo() async throws {
    let fixture = try await filled(pages)
    var engine = SpellingEngine()
    engine.embedding = false

    let answer = try await fixture.service(engine: engine).search(SearchRequest(query: "permisson"))

    #expect(answer.items.isEmpty)
    #expect(answer.mode == .keyword)
    #expect(answer.respelledQuery == nil)
}

@Test func aHiddenMomentNeverOffersItsWords() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("the zanzibar plan", app: "Secret")
    try fixture.addMoment("lunch menu with soup", app: "Notes", minutes: 10)
    try await fixture.indexEverything()
    let hidden = fixture.database.hiding(ShareFilter(bundleIDs: ["com.example.secret"]))
    let request = SearchRequest(query: "zanzibr")

    let shared = try await SearchService(database: hidden, engine: SpellingEngine()).search(request)
    let own = try await SearchService(database: fixture.database, engine: SpellingEngine())
        .search(request)

    #expect(shared.respelledQuery == nil)
    #expect(shared.note?.contains("zanzibar") != true)
    #expect(shared.items.allSatisfy { !$0.text.contains("zanzibar") })
    #expect(own.respelledQuery == "zanzibar")
}

@Test func aSpokenWordCanBeTheFix() async throws {
    let fixture = try MeaningFixture()
    let said = try fixture.addTranscript("we moved the rehearsal to Friday")
    try await fixture.indexEverything()

    let answer = try await fixture.service(engine: SpellingEngine())
        .search(SearchRequest(query: "rehersal"))

    #expect(answer.items.first?.text == said.text)
    #expect(answer.respelledQuery == "rehearsal")
}
