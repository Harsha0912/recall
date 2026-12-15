import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let screenMarker = "zqvorbexlumnatic"
private let speechMarker = "ploxtravendiquor"

@Test func deletedWordsAreGoneFromEveryPageOfTheDatabaseFiles() throws {
    let folder = try makeTemporaryFolder("secure-delete")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let scanner = PageScanner(key: try #require(try keyStore.readKey()))
    let kept = Date(timeIntervalSince1970: 1_800_000_000)
    let deleted = kept.addingTimeInterval(3_600)
    try seedOtherHistory(database, around: kept)
    try database.moments.insert(
        makeMoment("results \(screenMarker) oncology", at: deleted.timeIntervalSince1970)
    )
    try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: deleted,
            endedAt: deleted.addingTimeInterval(4),
            speaker: "me",
            text: "the doctor said \(speechMarker) today"
        )
    )
    try saveMarkerVector(database)
    let before = try scanner.pagesContaining(screenMarker, databaseURL: url)
    #expect(before.database + before.wal > 0, "the scan must see the words before the delete")
    let vectorBefore = try scanner.pagesContaining(markerVectorBytes, databaseURL: url)
    #expect(vectorBefore.database + vectorBefore.wal > 0, "the scan must see the vector too")

    let report = try database.deleteRecords(
        from: deleted.addingTimeInterval(-60),
        to: deleted.addingTimeInterval(60)
    )

    #expect(report.moments == 1)
    #expect(report.transcriptSegments == 1)
    for marker in [screenMarker, speechMarker] {
        let after = try scanner.pagesContaining(marker, databaseURL: url)
        #expect(after.database == 0, "\(marker) still in recall.db")
        #expect(after.wal == 0, "\(marker) still in recall.db-wal")
    }
    let vectorPages = try scanner.pagesContaining(markerVectorBytes, databaseURL: url)
    #expect(
        vectorPages.database + vectorPages.wal == 0,
        "the deleted moment's vector is still there"
    )
    #expect(try database.moments.search(screenMarker).isEmpty)
    #expect(try database.moments.count() == 50)
}

private let markerVector = [Float](repeating: 0.4271, count: 32)
private let markerVectorBytes = markerVector.map { Float16($0) }.withUnsafeBytes { Data($0) }

private func saveMarkerVector(_ database: RecallDatabase) throws {
    let pending = try database.embeddings.pendingMoments(
        model: "test-model",
        settledBefore: .distantFuture,
        limit: 100
    )
    let marker = try #require(pending.first { $0.moment.text.contains(screenMarker) })
    _ = try database.embeddings.save([markerVector], for: marker, model: "test-model")
}

private func seedOtherHistory(_ database: RecallDatabase, around start: Date) throws {
    for index in 0..<50 {
        let at = start.addingTimeInterval(Double(index))
        try database.moments.insert(
            makeMoment("kept note number \(index) results", at: at.timeIntervalSince1970)
        )
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: at,
                endedAt: at.addingTimeInterval(1),
                text: "kept speech \(index)"
            )
        )
    }
}

private let oldMarker = "vexquorbalintide"
private let laterMarker = "drumplestavikon"

@Test func scrubVacuumsAnOldDatabaseOnceSoTextDeletedBeforeTheScrubIsGone() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try leaveDeletedText(oldMarker, in: database, forgetScrub: true)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let before = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(before.database + before.wal > 0, "the old database must still hold the words")

    #expect(try database.scrubFreePagesOnceIfDue() == .done(checkpointBusy: false))

    let after = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(after.database == 0, "\(oldMarker) still in recall.db")
    #expect(after.wal == 0, "\(oldMarker) still in recall.db-wal")
    #expect(try database.moments.search("kept").count == 1)

    try leaveDeletedText(laterMarker, in: database, forgetScrub: false)
    #expect(try database.scrubFreePagesOnceIfDue() == .alreadyDone)
    let later = try scanner.pagesContaining(laterMarker, databaseURL: temp.url)
    #expect(later.database + later.wal > 0, "a second call must not VACUUM again")
}

@Test func aNewDatabaseIsMarkedScrubbedWithoutAVacuum() throws {
    let database = try TempDatabase().openDatabase()
    #expect(try database.scrubFreePagesOnceIfDue() == .alreadyDone)
}

@Test func scrubWaitsWhenTheDiskHasLessThanTwiceTheDatabaseFree() throws {
    let database = try TempDatabase().openDatabase()
    try database.database.execute("DROP TABLE free_pages_scrubbed")

    let skipped = try database.scrubFreePagesOnceIfDue(availableBytes: { _ in 0 })

    guard case .notEnoughSpace(let needed, 0) = skipped else {
        Issue.record("expected a skip, got \(skipped)")
        return
    }
    #expect(needed > 0)
    #expect(try database.scrubFreePagesOnceIfDue() == .done(checkpointBusy: false))
}

private func leaveDeletedText(
    _ marker: String,
    in database: RecallDatabase,
    forgetScrub: Bool
) throws {
    try database.database.execute("PRAGMA secure_delete = OFF")
    defer { try? database.database.execute("PRAGMA secure_delete = ON") }
    let filler = String(repeating: "filler words ", count: 80)
    for index in 0..<40 {
        try database.moments.insert(
            makeMoment("\(marker) note \(index) \(filler)", at: 1_800_000_000 + Double(index))
        )
    }
    if forgetScrub {
        try database.moments.insert(makeMoment("kept note", at: 1_700_000_000))
        try database.database.execute("DROP TABLE free_pages_scrubbed")
    }
    try database.moments.delete(
        from: Date(timeIntervalSince1970: 1_800_000_000),
        to: .distantFuture
    )
    try database.purgeDeletedContent()
}

@Test(arguments: [0, -1])
func invalidDeletionRangePreservesSpanningSpeechAndBackups(endOffset: Int) throws {
    let folder = try makeTemporaryFolder("invalid-delete-range")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: start.addingTimeInterval(-2),
            endedAt: start.addingTimeInterval(2),
            text: speechMarker
        )
    )
    let backup = folder.appendingPathComponent("recall.db-backup-20270115-080000")
    try Data([1, 2, 3]).write(to: backup)

    #expect(throws: StorageError.invalidDeletionRange) {
        try database.deleteRecords(from: start, to: start.addingTimeInterval(Double(endOffset)))
    }
    #expect(try database.transcripts.search(speechMarker).count == 1)
    #expect(FileManager.default.fileExists(atPath: backup.path))
}
