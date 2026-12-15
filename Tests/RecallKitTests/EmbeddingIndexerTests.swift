import Foundation
import RecallCore
import RecallEmbeddings
@testable import RecallKit
import RecallStorage
import RecallTestSupport
import Testing

@Test func indexerEmbedsNewMomentsAndTranscripts() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("quarterly budget spreadsheet")
    try fixture.addTranscript("we should book the flights today")

    let embedded = try await fixture.indexEverything()

    #expect(embedded == 2)
    let counts = try fixture.database.embeddings.counts(model: fixture.engine.modelID)
    #expect(counts.indexedMoments == 1 && counts.indexedTranscripts == 1)
    #expect(counts.pendingTotal == 0)
    #expect(try await fixture.indexEverything() == 0)
}

@Test func indexerSplitsLongMomentsIntoChunks() async throws {
    let fixture = try MeaningFixture()
    let long = (1...200).map { "word\($0)" }.joined(separator: " ")
    try fixture.addMoment(long)

    try await fixture.indexEverything()

    #expect(try fixture.database.embeddings.vectorCount() > 5)
}

@Test func indexerReembedsAMomentWhoseTextGrew() async throws {
    let fixture = try MeaningFixture()
    var moment = try fixture.addMoment("hello")
    try await fixture.indexEverything()

    moment.text = "hello and a much longer streaming reply about pottery classes"
    moment.updatedAt = moment.timestamp.addingTimeInterval(10)
    try fixture.database.moments.update(moment)
    #expect(
        try fixture.database.embeddings.counts(model: fixture.engine.modelID).pendingMoments == 1
    )

    #expect(try await fixture.indexEverything() == 1)
    let hits = try await fixture.service().search(SearchRequest(query: "pottery", mode: .meaning))
    #expect(hits.items.first?.text == moment.text)
}

@Test func indexerWaitsUntilAMomentStopsChanging() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("still streaming in")

    let tooSoon = try await fixture.indexer().indexAll(now: { MeaningFixture.start })

    #expect(tooSoon == 0)
}

@Test func deletedRowsTakeTheirVectorsWithThem() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("old note", minutes: -120)
    try fixture.addMoment("secret plan", minutes: 0)
    try fixture.addTranscript("say the secret out loud", minutes: 0)
    try await fixture.indexEverything()
    #expect(try fixture.database.embeddings.vectorCount() == 3)

    let deleter = RecentDeleter(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder)
    )
    try deleter.deleteLast(minutes: 5, now: MeaningFixture.start.addingTimeInterval(60))

    #expect(try fixture.database.embeddings.vectorCount() == 1)
    let hits = try await fixture.service().search(SearchRequest(query: "secret", mode: .meaning))
    #expect(hits.items.map(\.text) == ["old note"])
}

@Test func switchingModelsDropsTheOldVectors() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("budget")
    try await fixture.indexEverything()

    let newEngine = HashingEmbeddingEngine(modelID: "hashing-test-v2")
    let indexer = EmbeddingIndexer(database: fixture.database, engine: newEngine, battery: .never)
    try await indexer.indexAll(now: { MeaningFixture.start.addingTimeInterval(86_400) })

    #expect(try fixture.database.embeddings.vectorCount() == 1)
    #expect(try fixture.database.embeddings.counts(model: "hashing-test").indexedMoments == 0)
    #expect(try fixture.database.embeddings.counts(model: "hashing-test-v2").indexedMoments == 1)
}

@Test func anIndexerWithoutAnEngineSaysWhy() async throws {
    let fixture = try MeaningFixture()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: nil,
        unavailableReason: "needs macOS 15",
        battery: .never
    )

    try await indexer.start()

    #expect(await indexer.statusLine() == "off: needs macOS 15")
    await #expect(throws: SearchError.self) { try await indexer.indexAll() }
}

@Test func theRunningIndexerCatchesUpInTheBackground() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("written long ago", minutes: -600_000)
    let rests = IndexerRests()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: fixture.engine,
        battery: .never,
        idleSleep: .milliseconds(20),
        sleep: { await rests.sleep($0) }
    )

    try await indexer.start()
    try await rests.until { try fixture.database.embeddings.vectorCount() > 0 }
    await indexer.stop()

    #expect(try fixture.database.embeddings.vectorCount() == 1)
}

@Test func onLowBatteryTheIndexerWaits() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("written long ago", minutes: -600_000)
    let rests = IndexerRests()
    let indexer = EmbeddingIndexer(
        database: fixture.database,
        engine: fixture.engine,
        battery: BatteryCheck { true },
        idleSleep: .milliseconds(10),
        sleep: { await rests.sleep($0) }
    )

    try await indexer.start()
    await rests.until { await indexer.statusLine().hasPrefix("waiting: on battery") }
    let line = await indexer.statusLine()
    await indexer.stop()

    #expect(line.hasPrefix("waiting: on battery"))
    #expect(try fixture.database.embeddings.vectorCount() == 0)
}

private func runningIndexer(_ fixture: MeaningFixture, rests: IndexerRests) -> EmbeddingIndexer {
    EmbeddingIndexer(
        database: fixture.database,
        engine: fixture.engine,
        battery: .never,
        idleSleep: .milliseconds(20),
        sleep: { await rests.sleep($0) },
        now: { MeaningFixture.start.addingTimeInterval(86_400) }
    )
}

@Test func theRunningIndexerFindsANewRowAfterManyIndexedOnes() async throws {
    let fixture = try MeaningFixture()
    for offset in 0..<100 {
        try fixture.addMoment("old note \(offset)", minutes: Double(offset) - 1_000)
    }
    let rests = IndexerRests()
    let indexer = runningIndexer(fixture, rests: rests)
    try await indexer.start()
    await rests.until { await indexer.statusLine() == "100 indexed, 0 waiting, 0 failed" }

    try fixture.addMoment("a new note about pottery")
    try fixture.addTranscript("we talked about pottery")
    try await rests.until {
        try fixture.database.embeddings.counts(model: fixture.engine.modelID).pendingTotal == 0
    }
    await indexer.stop()

    let counts = try fixture.database.embeddings.counts(model: fixture.engine.modelID)
    #expect(counts.indexedMoments == 101 && counts.indexedTranscripts == 1)
}

@Test func theRunningIndexerReindexesAnOlderMomentWhoseTextChanged() async throws {
    let fixture = try MeaningFixture()
    var moment = try fixture.addMoment("hello")
    try fixture.addMoment("a later note", minutes: 5)
    let rests = IndexerRests()
    let indexer = runningIndexer(fixture, rests: rests)
    try await indexer.start()
    await rests.until { await indexer.statusLine() == "2 indexed, 0 waiting, 0 failed" }

    moment.text = "hello and a longer reply about pottery classes"
    moment.updatedAt = moment.timestamp.addingTimeInterval(10)
    try fixture.database.moments.update(moment)
    try await rests.until {
        try fixture.database.embeddings.counts(model: fixture.engine.modelID).indexedMoments == 2
    }
    await indexer.stop()

    let hits = try await fixture.service().search(SearchRequest(query: "pottery", mode: .meaning))
    #expect(hits.items.first?.text == moment.text)
}

@Test func theIndexerCountsFirstAfterWorkAndOnlyRarelyWhenIdle() {
    let counted = MeaningFixture.start
    let idle = IndexRound()
    #expect(EmbeddingIndexer.shouldCount(round: idle, countedAt: nil, now: counted))
    #expect(
        EmbeddingIndexer.shouldCount(
            round: IndexRound(embedded: 1),
            countedAt: counted,
            now: counted
        )
    )
    #expect(
        EmbeddingIndexer.shouldCount(
            round: IndexRound(failed: 1),
            countedAt: counted,
            now: counted
        )
    )
    #expect(
        !EmbeddingIndexer.shouldCount(
            round: idle,
            countedAt: counted,
            now: counted.addingTimeInterval(299)
        )
    )
    #expect(
        EmbeddingIndexer.shouldCount(
            round: idle,
            countedAt: counted,
            now: counted.addingTimeInterval(300)
        )
    )
}
