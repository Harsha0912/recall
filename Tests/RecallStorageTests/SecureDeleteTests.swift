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

@Test func firstOpenVacuumsAnOldDatabaseOnceSoTextDeletedBeforeTheScrubIsGone() throws {
    let temp = try TempDatabase()
    try leaveDeletedText(oldMarker, in: temp, forgetScrub: true)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let before = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(before.database + before.wal > 0, "the old database must still hold the words")

    let reopened = try temp.openDatabase()

    let after = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(after.database == 0, "\(oldMarker) still in recall.db")
    #expect(after.wal == 0, "\(oldMarker) still in recall.db-wal")
    #expect(try reopened.moments.search("kept").count == 1)

    try leaveDeletedText(laterMarker, in: temp, forgetScrub: false)
    _ = try temp.openDatabase()
    let later = try scanner.pagesContaining(laterMarker, databaseURL: temp.url)
    #expect(later.database + later.wal > 0, "a second open must not VACUUM again")
}

private func leaveDeletedText(_ marker: String, in temp: TempDatabase, forgetScrub: Bool) throws {
    let database = try temp.openDatabase()
    try database.database.execute("PRAGMA secure_delete = OFF")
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
