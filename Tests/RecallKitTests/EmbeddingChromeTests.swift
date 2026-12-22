import Foundation
import RecallCore
import RecallEmbeddings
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

@Test func indexerRefreshesChromeAfterDeletion() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("Juniper approved")
    for index in 1...5 {
        try fixture.addMoment("Juniper approved\nnote \(index)", minutes: Double(index))
    }
    let indexer = fixture.indexer()
    let store = fixture.database.embeddings
    let model = fixture.engine.modelID
    let now = MeaningFixture.start.addingTimeInterval(420)
    let pending = try store.pendingMoments(model: model, settledBefore: now, limit: 5)
    let chrome = try await indexer.cachedChrome(for: pending, now: now)
    #expect(chrome == ["com.example.notes": ["Juniper approved"]])

    let deleted = try fixture.database.deleteRecords(
        from: MeaningFixture.start.addingTimeInterval(60),
        to: now
    )
    #expect(deleted.moments == 5)
    _ = try await indexer.indexAll { now }

    let full = EmbeddingStore.chunkKey(model: model, text: "Notes | Untitled\nJuniper approved")
    let header = EmbeddingStore.chunkKey(model: model, text: "Notes | Untitled")
    #expect(try store.storedChunkKeys([full, header]) == [full])
}

private actor DeletingNotesEngine: EmbeddingEngine {
    let modelID = "deleting-notes"
    let dimensions = 2
    let maxCharacters = 200
    let rejectHeader: Bool
    var remove: (@Sendable () throws -> Void)?

    init(rejectHeader: Bool, remove: @escaping @Sendable () throws -> Void) {
        self.rejectHeader = rejectHeader
        self.remove = remove
    }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) throws -> [[Float]] {
        try remove?()
        remove = nil
        if rejectHeader && texts == ["Notes | Untitled"] { return [] }
        return texts.map { _ in [1, 0] }
    }
}

@Test(arguments: [1, 16], [true, false])
func retainedNoteKeepsItsBodyWhenSimilarNotesVanishDuringIndexing(
    batch: Int,
    rejectHeader: Bool
) async throws {
    let fixture = try MeaningFixture()
    let database = fixture.database
    let now = MeaningFixture.start.addingTimeInterval(420)
    try fixture.addMoment("Juniper approved")
    for index in 1...5 {
        try fixture.addMoment("Juniper approved\nnote \(index)", minutes: Double(index))
    }
    let engine = DeletingNotesEngine(rejectHeader: rejectHeader) {
        _ = try database.deleteRecords(from: MeaningFixture.start.addingTimeInterval(60), to: now)
    }
    let indexer = EmbeddingIndexer(
        database: database,
        engine: engine,
        battery: .never,
        batchSize: batch
    )
    let count = try await indexer.indexAll { now }
    let key = EmbeddingStore.chunkKey(
        model: engine.modelID,
        text: "Notes | Untitled\nJuniper approved"
    )
    #expect(count == 1)
    #expect(try database.embeddings.storedChunkKeys([key]) == [key])
}

private actor InterruptedEngine: EmbeddingEngine {
    let modelID = "interrupted"
    let dimensions = 2
    let maxCharacters = 200
    private var interruptions: Int
    private let interrupt: @Sendable (Int) throws -> Void
    private(set) var calls = 0

    init(interruptions: Int, interrupt: @escaping @Sendable (Int) throws -> Void) {
        self.interruptions = interruptions
        self.interrupt = interrupt
    }

    func prepare() async throws {}

    func embed(_ texts: [String], as purpose: EmbeddingPurpose) throws -> [[Float]] {
        calls += 1
        if interruptions > 0 {
            try interrupt(interruptions)
            interruptions -= 1
        }
        return texts.map { _ in [1, 0] }
    }
}

private func interruptedIndex(interruptions: Int, batch: Int) async throws -> (
    indexed: Int, calls: Int
) {
    let fixture = try MeaningFixture()
    let database = fixture.database
    let start = MeaningFixture.start
    for index in 0..<6 {
        try fixture.addMoment("File\nEdit\nnote \(index)", minutes: Double(index))
    }
    for index in 0..<interruptions {
        try fixture.addMoment("mail \(index)", app: "Mail", minutes: Double(11 + index))
    }
    let engine = InterruptedEngine(interruptions: interruptions) { left in
        let mail = start.addingTimeInterval(Double(10 + left) * 60)
        _ = try database.deleteRecords(from: mail, to: mail.addingTimeInterval(1))
    }
    let indexer = EmbeddingIndexer(
        database: database,
        engine: engine,
        battery: .never,
        batchSize: batch
    )
    let indexed = try await indexer.indexAll { start.addingTimeInterval(420) }
    return (indexed, await engine.calls)
}

@Test func indexingEverythingGoesOnAfterSeveralInterruptions() async throws {
    let result = try await interruptedIndex(interruptions: 5, batch: 1)
    #expect(result.indexed == 6)
    #expect(result.calls == 11)
}

@Test func aBatchStopsEmbeddingOnceItsRepeatedLinesAreOutOfDate() async throws {
    let result = try await interruptedIndex(interruptions: 1, batch: 16)
    #expect(result.indexed == 6)
    #expect(result.calls == 7)
}

@Test func indexingEverythingGivesUpWhenItIsAlwaysInterrupted() async throws {
    let result = try await interruptedIndex(interruptions: 100, batch: 1)
    #expect(result.indexed == 0)
    #expect(result.calls == 2 * EmbeddingIndexer.mostInterruptions)
}
