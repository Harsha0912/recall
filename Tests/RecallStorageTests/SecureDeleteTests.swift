import Foundation
import RecallCore
import Testing

@testable import RecallStorage

/// "Delete the last 5 minutes" must leave no readable copy of the deleted
/// words anywhere in the database files, not just make search miss them.
/// The scan decrypts every page of `recall.db` and `recall.db-wal` with the
/// key, so it sees the FTS index segments, free pages and old WAL frames.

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

/// A meaning-search vector for the marker moment with an odd value no
/// other row has, stored as 16-bit floats, so the scan can look for it.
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

/// Rows that stay, so the deleted words share index segments and pages
/// with text that is kept, the way they would in a real history.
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
