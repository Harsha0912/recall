import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let model = "test-model"
private let later = Date(timeIntervalSince1970: 1_900_000_000)

private func databaseWithOneMoment(_ text: String = "flight to new york") throws -> (
    RecallDatabase, PendingMoment
) {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment(text))
    let pending = try #require(
        try database.embeddings.pendingMoments(model: model, settledBefore: later, limit: 10).first
    )
    return (database, pending)
}

@Test func versionThreeFileUpgradesToTheLatestVersionAndKeepsItsRows() throws {
    let temp = try TempDatabase()
    let key = try temp.keyStore.loadOrCreateKey()
    let connection = try Database(url: temp.url, key: key)
    try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(3)))
    try connection.execute(
        """
        INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
        VALUES ('6F9619FF-8B86-D011-B42D-00C04FC964FF', 1000, 'Notes', 'com.apple.Notes',
                'Old', 'written by version three', 'accessibility')
        """
    )
    #expect(try Schema.version(of: connection) == 3)

    let upgraded = try temp.openDatabase()

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    #expect(try upgraded.moments.count() == 1)
    let pending = try upgraded.embeddings.pendingMoments(
        model: model,
        settledBefore: later,
        limit: 5
    )
    #expect(pending.map(\.moment.text) == ["written by version three"])
    #expect(try upgraded.embeddings.save([[1, 0]], for: pending[0], model: model))
    #expect(try upgraded.embeddings.vectorCount() == 1)
}

@Test func vectorsSurviveTheTripThroughSixteenBitFloats() {
    let vector: [Float] = [0.5, -0.25, 0.125, 0.0333]
    let back = VectorBlob.decode(VectorBlob.encode(vector))
    #expect(back.count == 4)
    for (original, decoded) in zip(vector, back) {
        #expect(abs(original - decoded) < 0.001)
    }
    #expect(VectorBlob.encode(vector).count == 8)
}

@Test func savedVectorsComeBackAndTheRowStopsBeingPending() throws {
    let (database, pending) = try databaseWithOneMoment()

    #expect(try database.embeddings.save([[1, 0], [0, 1]], for: pending, model: model))

    var seen: [StoredVector] = []
    try database.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) {
        seen.append($0)
    }
    #expect(seen.map(\.chunk) == [0, 1])
    #expect(seen.allSatisfy { $0.ownerID == pending.rowID })
    #expect(
        try database.embeddings.pendingMoments(model: model, settledBefore: later, limit: 5).isEmpty
    )
    let counts = try database.embeddings.counts(model: model)
    #expect(counts.indexedMoments == 1 && counts.pendingMoments == 0)
}

@Test func deletingAMomentDeletesItsVectors() throws {
    let (database, pending) = try databaseWithOneMoment()
    try database.embeddings.save([[1, 0]], for: pending, model: model)

    try database.moments.delete(from: .distantPast, to: .distantFuture)

    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func lateEmbeddingWorkCannotClaimAReusedMomentRow() throws {
    let (database, pending) = try databaseWithOneMoment()
    let store = database.embeddings
    try database.moments.delete(from: .distantPast, to: .distantFuture)
    let replacement = makeMoment(pending.moment.text, app: "Editor", bundleID: "test.editor")
    try database.moments.insert(replacement)
    #expect(try database.moments.rowID(for: replacement.id) == pending.rowID)
    #expect(replacement.id != pending.moment.id)

    let key = EmbeddingStore.chunkKey(model: model, text: "Notes | Untitled")
    let chunks = [ChunkVector(key: key, vector: [1, 0])]
    #expect(try store.save(chunks, for: pending, model: model) == false)
    #expect(try store.save([[1, 0]], for: pending, model: model) == false)
    #expect(try store.markFailed(pending, model: model) == false)

    let current = try #require(
        try store.pendingMoments(model: model, settledBefore: later, limit: 1).first
    )
    #expect(current.moment.id == replacement.id)
    #expect(try store.save([[0, 1]], for: current, model: model))
    #expect(try store.counts(model: model).indexedMoments == 1)
}

@Test func savingTheSameResultTwiceDoesNotInterruptOtherIndexing() throws {
    let (database, pending) = try databaseWithOneMoment()
    let store = database.embeddings
    let keys = ["one", "two"].map { EmbeddingStore.chunkKey(model: model, text: $0) }
    let chunks = keys.map { ChunkVector(key: $0, vector: [1, 0]) }
    #expect(try store.save(chunks, for: pending, model: model))
    let before = try store.deletions()
    #expect(try store.save(chunks, for: pending, model: model))
    #expect(try store.deletions() == before)
    #expect(try store.vectorCount() == 2)

    #expect(try store.save([chunks[1]], for: pending, model: model))
    #expect(try store.deletions() > before)
    #expect(try store.vectorCount() == 1)
}

@Test func savingTheSameTranscriptResultTwiceDoesNotInterruptOtherIndexing() throws {
    let (database, _) = try databaseWithOneMoment()
    let store = database.embeddings
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let record = try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            speaker: "me",
            text: "flight to new york"
        )
    )
    let pending = PendingTranscript(record: record)
    #expect(try store.save([[1, 0]], for: pending, model: model))
    let before = try store.deletions()
    #expect(try store.save([[1, 0]], for: pending, model: model))
    #expect(try store.deletions() == before)
    #expect(try store.save([[0, 1]], for: pending, model: model))
    #expect(try store.deletions() > before)
}

@Test func changingTheTextDropsTheVectorsSoTheRowIsEmbeddedAgain() throws {
    let (database, pending) = try databaseWithOneMoment("first words")
    try database.embeddings.save([[1, 0]], for: pending, model: model)

    var grown = pending.moment
    grown.text = "first words and more"
    grown.updatedAt = grown.timestamp.addingTimeInterval(5)
    try database.moments.update(grown)

    #expect(try database.embeddings.vectorCount() == 0)
    let again = try database.embeddings.pendingMoments(model: model, settledBefore: later, limit: 5)
    #expect(again.map(\.moment.text) == ["first words and more"])
}

@Test func aMomentThatChangedWhileEmbeddingIsNotSaved() throws {
    let (database, pending) = try databaseWithOneMoment("old text")
    var grown = pending.moment
    grown.text = "new text"
    try database.moments.update(grown)

    #expect(try database.embeddings.save([[1, 0]], for: pending, model: model) == false)
    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func unsettledMomentsWaitForTheNextRound() throws {
    let (database, pending) = try databaseWithOneMoment()
    let justBefore = pending.moment.timestamp

    let waiting = try database.embeddings.pendingMoments(
        model: model,
        settledBefore: justBefore,
        limit: 5
    )

    #expect(waiting.isEmpty)
}

@Test func vectorsFromAnotherModelAreDeletedAndTheRowIsPendingAgain() throws {
    let (database, pending) = try databaseWithOneMoment()
    try database.embeddings.save([[1, 0]], for: pending, model: "old-model")

    #expect(
        try database.embeddings.pendingMoments(model: model, settledBefore: later, limit: 5).count
            == 1
    )
    #expect(try database.embeddings.deleteVectors(notFrom: model) == 1)
    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func transcriptVectorsFollowTheirSegment() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let record = try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start,
            endedAt: start.addingTimeInterval(4),
            speaker: "me",
            text: "let us ship on friday"
        )
    )
    try database.transcripts.insert(
        TranscriptRecord(stream: .mic, startedAt: start, endedAt: start, text: "   ")
    )
    let pending = try database.embeddings.pendingTranscripts(
        model: model,
        settledBefore: later,
        limit: 5
    )
    #expect(pending.map(\.record) == [record])
    try database.embeddings.save([[1, 0]], for: pending[0], model: model)

    var speakers: [Int64] = []
    try database.embeddings.forEachTranscriptVector(
        model: model,
        filter: VectorFilter(speaker: "ME")
    ) { speakers.append($0.ownerID) }
    #expect(speakers == [record.id])

    try database.transcripts.delete(from: .distantPast, to: .distantFuture)
    #expect(try database.embeddings.vectorCount() == 0)
}

@Test func vectorFiltersUseTheMomentsAppAndTime() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("a", app: "Safari", at: 1_000))
    try database.moments.insert(makeMoment("b", app: "Notes", at: 2_000))
    for pending in try database.embeddings.pendingMoments(
        model: model,
        settledBefore: later,
        limit: 5
    ) {
        try database.embeddings.save([[1, 0]], for: pending, model: model)
    }

    func owners(_ filter: VectorFilter) throws -> [String] {
        var ids: [Int64] = []
        try database.embeddings.forEachMomentVector(model: model, filter: filter) {
            ids.append($0.ownerID)
        }
        return try database.moments.moments(rowIDs: ids).values.map(\.text).sorted()
    }

    #expect(try owners(VectorFilter(app: "safari")) == ["a"])
    #expect(try owners(VectorFilter(since: Date(timeIntervalSince1970: 1_500))) == ["b"])
    #expect(try owners(VectorFilter(until: Date(timeIntervalSince1970: 1_500))) == ["a"])
}

@Test func pendingMomentsSkipUnsettledRowsAndKeepNewestFirst() throws {
    let database = try TempDatabase().openDatabase()
    let cutoff = Date(timeIntervalSince1970: 1_800_000_100)
    for offset in 0..<5 {
        try database.moments.insert(
            makeMoment("settled \(offset)", at: 1_800_000_000 + Double(offset))
        )
    }
    for offset in 0..<20 {
        try database.moments.insert(
            makeMoment("fresh \(offset)", at: 1_800_000_200 + Double(offset))
        )
    }
    var grown = makeMoment("grown", at: 1_799_999_000)
    try database.moments.insert(grown)
    grown.updatedAt = Date(timeIntervalSince1970: 1_800_000_300)
    try database.moments.update(grown)

    let pending = try database.embeddings.pendingMoments(
        model: model,
        settledBefore: cutoff,
        limit: 3
    )

    #expect(pending.map(\.moment.text) == ["settled 4", "settled 3", "settled 2"])
}

@Test func manyUnsettledRowsAboveASettledBacklogDoNotHideIt() throws {
    let database = try TempDatabase().openDatabase()
    let cutoff = Date(timeIntervalSince1970: 1_800_000_100)
    for offset in 0..<4 {
        try database.moments.insert(
            makeMoment("settled \(offset)", at: 1_800_000_000 + Double(offset))
        )
    }
    for offset in 0..<600 {
        try database.moments.insert(
            makeMoment("ahead \(offset)", at: 1_800_001_000 + Double(offset))
        )
    }

    let pending = try database.embeddings.pendingMoments(
        model: model,
        settledBefore: cutoff,
        limit: 3
    )

    #expect(pending.map(\.moment.text) == ["settled 3", "settled 2", "settled 1"])
}

@Test func aVectorScanReadsEveryPage() throws {
    let (database, pending) = try databaseWithOneMoment()
    let total = EmbeddingStore.vectorPageSize * 2 + 3
    #expect(
        try database.embeddings.save(
            Array(repeating: [1, 0], count: total),
            for: pending,
            model: model
        )
    )

    var chunks: [Int] = []
    try database.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) {
        chunks.append($0.chunk)
    }
    #expect(chunks == Array(0..<total))
}

@Test func aWriteFromAnotherThreadFinishesWhileAVectorScanRuns() throws {
    let (database, pending) = try databaseWithOneMoment()
    #expect(try database.embeddings.save([[1, 0], [0, 1]], for: pending, model: model))

    var writes: [DispatchTimeoutResult] = []
    try database.embeddings.forEachMomentVector(model: model, filter: VectorFilter()) { _ in
        guard writes.isEmpty else { return }
        let done = DispatchSemaphore(value: 0)
        let writer = Thread {
            try? database.moments.insert(makeMoment("written during the scan"))
            done.signal()
        }
        writer.start()
        writes.append(done.wait(timeout: .now() + 30))
    }
    #expect(writes == [.success])
    #expect(try database.moments.count() == 2)
}
