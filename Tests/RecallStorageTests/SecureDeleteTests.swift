import Foundation
import RecallCore
import SQLCipher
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

    #expect(try database.scrubFreePagesOnceIfDue() == .done)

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
    #expect(try database.scrubFreePagesOnceIfDue() == .done)
}

@Test func scrubWaitsWhenTheTemporaryFolderIsShortOfSpace() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.database.execute("DROP TABLE free_pages_scrubbed")
    let other = URL(fileURLWithPath: "/another-disk")

    let skipped = try database.scrubFreePagesOnceIfDue(
        temporaryFolder: other,
        availableBytes: { $0 == other ? 0 : .max }
    )

    guard case .notEnoughSpace(_, 0) = skipped else {
        Issue.record("expected a skip, got \(skipped)")
        return
    }
    #expect(try !Schema.hasScrubbedFreePages(database.database))
}

@Test func scrubGivesBackTheJournalBeforeItChecksForSpace() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try leaveDeletedText(oldMarker, in: database, forgetScrub: true)
    try database.moments.insert(makeMoment("kept later", at: 1_700_000_100))
    let journal = temp.url.path + "-wal"
    let size = {
        (try? FileManager.default.attributesOfItem(atPath: journal)[.size] as? Int) ?? 0
    }
    #expect(size() > 0)
    var atCheck: Int?

    _ = try database.scrubFreePagesOnceIfDue(availableBytes: { _ in
        atCheck = atCheck ?? size()
        return 0
    })

    #expect(atCheck == 0)
    #expect(try database.moments.search("kept").count == 2)
}

@Test func scrubIsNotDoneUntilTheOldPagesLeaveTheFile() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try leaveDeletedText(oldMarker, in: database, forgetScrub: true)
    database.database.setBusyTimeout(milliseconds: 20)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let reader = try temp.openDatabase()
    try reader.database.execute("BEGIN")
    #expect(try reader.moments.count() == 1)

    #expect(try database.scrubFreePagesOnceIfDue() == .waitingForReaders)
    #expect(try !Schema.hasScrubbedFreePages(database.database))
    #expect(try scanner.pagesContaining(oldMarker, databaseURL: temp.url).database > 0)
    #expect(try database.scrubFreePagesOnceIfDue(rewritten: true) == .waitingForReaders)

    try reader.database.execute("COMMIT")
    #expect(try database.scrubFreePagesOnceIfDue(rewritten: true) == .done)
    let after = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(after.database + after.wal == 0)
    #expect(try database.moments.search("kept").count == 1)
    #expect(try database.scrubFreePagesOnceIfDue() == .alreadyDone)
}

@Test func aFailedScrubKeepsEverythingAndRunsAgain() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try leaveDeletedText(oldMarker, in: database, forgetScrub: true)
    try database.database.execute(Schema.freePagesScrubbedTable)
    database.database.setBusyTimeout(milliseconds: 20)
    let writer = try temp.openDatabase()
    try writer.database.execute("BEGIN IMMEDIATE")

    #expect(throws: StorageError.self) { try database.scrubFreePagesOnceIfDue() }

    try writer.database.execute("ROLLBACK")
    #expect(try temporaryStore(of: database) == 0)
    #expect(try database.moments.search("kept").count == 1)
    #expect(try !Schema.hasScrubbedFreePages(database.database))
    #expect(try database.scrubFreePagesOnceIfDue() == .done)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let after = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(after.database + after.wal == 0)
}

@Test func aRewriteThatRunsOutOfSpaceGivesItBackAndRunsAgain() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try leaveDeletedText(oldMarker, in: database, forgetScrub: true)
    let journal = temp.url.path + "-wal"
    let size = {
        (try? FileManager.default.attributesOfItem(atPath: journal)[.size] as? Int) ?? 0
    }
    var grown = 0

    #expect(throws: StorageError.sqlite(code: SQLITE_FULL, message: "full")) {
        try database.scrubFreePagesOnceIfDue(rewrite: { connection in
            try connection.execute("BEGIN IMMEDIATE")
            try connection.execute("PRAGMA cache_spill = 1")
            try connection.execute("CREATE TABLE half_copied (body BLOB)")
            try connection.execute(
                """
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 16)
                INSERT INTO half_copied SELECT randomblob(1048576) FROM n
                """
            )
            grown = size()
            try connection.execute("ROLLBACK")
            throw StorageError.sqlite(code: SQLITE_FULL, message: "full")
        })
    }

    #expect(grown > 1_048_576)
    #expect(size() == 0)
    #expect(try temporaryStore(of: database) == 0)
    #expect(try !Schema.hasScrubbedFreePages(database.database))
    #expect(try database.moments.search("kept").count == 1)
    #expect(try database.scrubFreePagesOnceIfDue() == .done)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let after = try scanner.pagesContaining(oldMarker, databaseURL: temp.url)
    #expect(after.database + after.wal == 0)
}

@Test func scrubKeepsItsCopyOutOfMemory() throws {
    let database = try TempDatabase().openDatabase()
    try database.database.execute(
        """
        CREATE TABLE filler (body BLOB);
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 64)
        INSERT INTO filler SELECT randomblob(1048576) FROM n;
        DROP TABLE free_pages_scrubbed;
        """
    )
    let before = sqlite3_memory_used()
    #expect(before > 0, "SQLite must be counting its memory")
    _ = sqlite3_memory_highwater(1)

    #expect(try database.scrubFreePagesOnceIfDue() == .done)

    #expect(sqlite3_memory_highwater(0) - before < 32 * 1_048_576)
    #expect(try temporaryStore(of: database) == 0)
}

private func temporaryStore(of database: RecallDatabase) throws -> Int? {
    let statement = try database.database.prepare("PRAGMA temp_store")
    return try statement.step() ? statement.int(at: 0) : nil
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
