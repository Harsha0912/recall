import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func tableLinesCountRowsAndBytesWithoutShowingText() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let now = Date().timeIntervalSince1970
    try database.moments.insert(makeMoment("a secret line nobody should see", at: now))

    let lines = try database.tableLines()

    #expect(lines.contains("moments, updated  1  0"))
    #expect(lines.contains("moment blocks  1"))
    #expect(lines.contains("last 24 hours Notes  1"))
    #expect(lines.contains { $0.hasPrefix("bytes moments_fts_data  ") })
    #expect(!lines.contains { $0.contains("secret") })
}

private func insertIndexedPair(_ database: RecallDatabase, word: String, at seconds: TimeInterval)
    throws
{
    let moment = makeMoment(word, at: seconds)
    try database.moments.insert(moment)
    try database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: moment.timestamp,
            endedAt: moment.timestamp.addingTimeInterval(1),
            text: word
        )
    )
    let store = database.embeddings
    let model = "test"
    let screen = try #require(
        try store.pendingMoments(model: model, settledBefore: .distantFuture, limit: 1).first
    )
    let speech = try #require(
        try store.pendingTranscripts(model: model, settledBefore: .distantFuture, limit: 1).first
    )
    try #require(try store.save([[1, 0]], for: screen, model: model))
    try #require(try store.save([[0, 1]], for: speech, model: model))
}

private func indexCounts(_ database: RecallDatabase) throws -> [String: Int] {
    let lines = try database.tableLines()
    var counts: [String: Int] = [:]
    for line in lines
    where line.hasPrefix("rows ") || line.hasPrefix("segments ") || line.hasPrefix("term bytes ") {
        let fields = line.components(separatedBy: "  ")
        try #require(fields.count == 2)
        let count = try #require(Int(fields[1]))
        counts[fields[0]] = count
    }
    return counts
}

@Test func tableLinesReturnToEmptyIndexCountsAfterDeletion() throws {
    let temp = try TempDatabase()
    defer { try? FileManager.default.removeItem(at: temp.url.deletingLastPathComponent()) }
    let database = try temp.openDatabase()
    let empty = try indexCounts(database)
    try insertIndexedPair(database, word: "marigold", at: 1_000)
    try insertIndexedPair(database, word: "orchid", at: 2_000)
    #expect(try database.moments.search("marigold").count == 1)
    #expect(try database.transcripts.search("marigold").count == 1)
    let filled = try indexCounts(database)
    for index in ["moments_fts", "transcripts_fts"] {
        #expect(filled["rows \(index)_docsize"] == 2)
        for label in ["rows \(index)_idx", "segments \(index)_idx", "rows \(index)_data"] {
            let baseline = try #require(empty[label])
            let count = try #require(filled[label])
            #expect(count > baseline)
        }
    }
    #expect(filled["rows moment_embeddings"] == 2)
    #expect(filled["rows transcript_embeddings"] == 2)

    let deleted = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    #expect(deleted.purged)
    #expect(deleted.moments == 2)
    #expect(deleted.transcriptSegments == 2)
    #expect(try database.moments.search("marigold").isEmpty)
    #expect(try database.transcripts.search("marigold").isEmpty)
    let after = try indexCounts(database)
    #expect(after == empty)
}

@Test func tableLinesRetainIndexesForSurvivingRecords() throws {
    let temp = try TempDatabase()
    defer { try? FileManager.default.removeItem(at: temp.url.deletingLastPathComponent()) }
    let database = try temp.openDatabase()
    try insertIndexedPair(database, word: "violet", at: 1_000)
    try insertIndexedPair(database, word: "sunflower", at: 2_000)
    let deleted = try database.deleteRecords(
        from: Date(timeIntervalSince1970: 1_500),
        to: .distantFuture
    )
    #expect(deleted.purged)
    #expect(try database.moments.search("sunflower").isEmpty)
    #expect(try database.transcripts.search("sunflower").isEmpty)
    #expect(try database.moments.search("violet").count == 1)
    #expect(try database.transcripts.search("violet").count == 1)
    let counts = try indexCounts(database)
    #expect(counts["rows moments_fts_docsize"] == 1)
    #expect(counts["rows transcripts_fts_docsize"] == 1)
    #expect(counts["rows moment_embeddings"] == 1)
    #expect(counts["rows transcript_embeddings"] == 1)
}

@Test func tableLinesShowSplitTermsGoneAfterDeletingOneLargeRecord() throws {
    let temp = try TempDatabase()
    defer { try? FileManager.default.removeItem(at: temp.url.deletingLastPathComponent()) }
    let database = try temp.openDatabase()
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let marker = "aardvarkmarigoldabcdefghijklmn"
    let words = (0..<2_400).map { marker + String($0 * 179) }.joined(separator: " ")
    try insertIndexedPair(database, word: marker + " " + words, at: 1_000)
    let filled = try indexCounts(database)
    let before = try scanner.pagesContaining(marker, databaseURL: temp.url)
    #expect(before.database + before.wal > 0)
    for index in ["moments_fts", "transcripts_fts"] {
        let bytes = try #require(filled["term bytes \(index)_idx"])
        #expect(bytes > 0)
    }

    let deleted = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    #expect(deleted.purged)
    let remaining = try indexCounts(database)
    for index in ["moments_fts", "transcripts_fts"] {
        #expect(remaining["rows \(index)_docsize"] == 0)
        #expect(remaining["term bytes \(index)_idx"] == 0)
    }
    #expect(remaining["rows moment_embeddings"] == 0)
    #expect(remaining["rows transcript_embeddings"] == 0)
    #expect(try database.moments.search(marker).isEmpty)
    #expect(try database.transcripts.search(marker).isEmpty)
    let after = try scanner.pagesContaining(marker, databaseURL: temp.url)
    #expect(after.database + after.wal == 0)
}
