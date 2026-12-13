import Foundation
import RecallCore
@testable import RecallKit
import RecallStorage
import Testing

private func screen(_ text: String) -> Moment {
    Moment(
        timestamp: MeaningFixture.start,
        appName: "Notes",
        bundleID: "com.example.notes",
        windowTitle: "Untitled",
        text: text,
        source: .accessibility
    )
}

@Test func chunksLeaveOutChromeLines() {
    let moment = screen("File\nEdit\nThe pottery class moved to Friday\n  Reload  ")

    let chunks = EmbeddingText.chunks(
        of: moment,
        maxCharacters: 1_200,
        chrome: ["File", "Edit", "Reload"]
    )

    #expect(chunks == ["Notes | Untitled\nThe pottery class moved to Friday"])
}

@Test func chunksWithoutChromeAreUnchanged() {
    let moment = screen("File\nEdit\nThe pottery class moved to Friday")

    let plain = EmbeddingText.chunks(of: moment, maxCharacters: 1_200)

    #expect(EmbeddingText.chunks(of: moment, maxCharacters: 1_200, chrome: []) == plain)
    #expect(plain == ["Notes | Untitled\nFile\nEdit\nThe pottery class moved to Friday"])
}

@Test func aScreenOfOnlyChromeKeepsTheHeader() {
    let chunks = EmbeddingText.chunks(
        of: screen("File\nEdit"),
        maxCharacters: 1_200,
        chrome: ["File", "Edit"]
    )

    #expect(chunks == ["Notes | Untitled"])
}

@Test func indexerEmbedsMomentsWithoutTheirAppsChrome() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<6 {
        try fixture.addMoment("File\nEdit\nnote number \(index)", minutes: Double(index))
    }

    try await fixture.indexEverything()

    let model = fixture.engine.modelID
    let stripped = EmbeddingStore.chunkKey(model: model, text: "Notes | Untitled\nnote number 0")
    let full = EmbeddingStore.chunkKey(
        model: model,
        text: "Notes | Untitled\nFile\nEdit\nnote number 0"
    )
    #expect(try fixture.database.embeddings.storedChunkKeys([stripped]) == [stripped])
    #expect(try fixture.database.embeddings.storedChunkKeys([full]).isEmpty)
}

@Test func chromeIsFoundPerAppFromItsRecentMoments() throws {
    let fixture = try MeaningFixture()
    for index in 0..<6 {
        try fixture.addMoment("File\nEdit\nnote number \(index)", minutes: Double(index))
        try fixture.addMoment("Inbox\nmail number \(index)", app: "Mail", minutes: Double(index))
    }
    let pending = try fixture.database.embeddings.pendingMoments(
        model: fixture.engine.modelID,
        settledBefore: .distantFuture,
        limit: 20
    )

    let chrome = try EmbeddingIndexer.chromeByApp(
        for: pending,
        moments: fixture.database.moments
    )

    #expect(chrome == ["com.example.notes": ["File", "Edit"], "com.example.mail": ["Inbox"]])
}

@Test func chromeByAppTakesMomentsKeyedLikePendingRows() throws {
    let fixture = try MeaningFixture()
    var shown: [Moment] = []
    for index in 0..<6 {
        let text = "File\nEdit\nnote number \(index)"
        shown.append(try fixture.addMoment(text, minutes: Double(index)))
    }

    let chrome = try EmbeddingIndexer.chromeByApp(for: shown, moments: fixture.database.moments)

    #expect(chrome == ["com.example.notes": ["File", "Edit"]])
}

@Test func snippetFallsBackToTheFirstChunk() {
    let chunks = ["Notes | Untitled\nfirst piece", "Notes | Untitled\nsecond piece"]

    #expect(SearchService.snippet(chunks, 1) == "second piece")
    #expect(SearchService.snippet(chunks, 5) == "first piece")
    #expect(SearchService.snippet(chunks, -1) == "first piece")
    #expect(SearchService.snippet([], 0) == "")
}

@Test func meaningSnippetsLeaveOutTheAppsChrome() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<6 {
        try fixture.addMoment("File\nEdit\nnote number \(index)", minutes: Double(index))
    }
    try await fixture.indexEverything()

    let response = try await fixture.service().search(
        SearchRequest(query: "note number 3", mode: .meaning)
    )

    #expect(!response.items.isEmpty)
    #expect(response.items.allSatisfy { $0.snippet.hasPrefix("note number") })
}

@Test func indexerReusesAnAppsChromeForTenMinutes() async throws {
    let fixture = try MeaningFixture()
    for index in 0..<6 {
        try fixture.addMoment("File\nEdit\nnote number \(index)", minutes: Double(index))
    }
    let indexer = fixture.indexer()
    let model = fixture.engine.modelID
    let pending = try fixture.database.embeddings.pendingMoments(
        model: model,
        settledBefore: .distantFuture,
        limit: 20
    )
    let start = MeaningFixture.start

    let first = try await indexer.cachedChrome(for: pending, now: start)
    for index in 6..<30 {
        try fixture.addMoment("View\nnote number \(index)", minutes: Double(index))
    }
    let cached = try await indexer.cachedChrome(for: pending, now: start.addingTimeInterval(599))
    let fresh = try await indexer.cachedChrome(for: pending, now: start.addingTimeInterval(600))

    #expect(first == ["com.example.notes": ["File", "Edit"]])
    #expect(cached == first)
    #expect(fresh == ["com.example.notes": ["View"]])
}
