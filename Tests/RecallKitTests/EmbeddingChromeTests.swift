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
