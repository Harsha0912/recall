import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = 1_800_000_000.0

private struct Stopped: Error {}

private func fill(_ database: RecallDatabase, count: Int) throws {
    for index in 0..<count {
        let at = start + Double(index) * 60
        try database.moments.insert(makeMoment("screen word\(index) zqvorbex", at: at))
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: at),
                endedAt: Date(timeIntervalSince1970: at + 5),
                text: "spoken word\(index) zqvorbex"
            )
        )
    }
}

private func left(_ database: RecallDatabase, of count: Int) throws -> [Int] {
    try (0..<count).filter { index in
        let screen = try database.moments.search("word\(index)").count
        let speech = try database.transcripts.search("word\(index)").count
        #expect(screen == speech)
        return screen == 1
    }
}

@Test func cleanupInBatchesDeletesExactlyWhatIsOlderAndLetsSavesInBetween() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let other = try temp.openDatabase()
    other.database.setBusyTimeout(milliseconds: 0)
    try fill(database, count: 60)
    let cutoff = Date(timeIntervalSince1970: start + 40 * 60)
    var batches = 0

    let deleted = try database.deleteText(startedBefore: cutoff) { _ in
        batches += 1
        try other.moments.insert(makeMoment("during\(batches)", at: start + 100_000))
    }

    #expect(deleted == 80)
    #expect(batches > 2)
    #expect(try left(database, of: 60) == Array(40..<60))
    #expect(try database.moments.count() == 20 + batches)
    #expect(database.hasPendingPurge)
    #expect(try database.deleteText(startedBefore: cutoff) == 0)
}

@Test func cleanupCutShortKeepsItsPurgePendingAndTheNextOneFinishes() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60)
    let cutoff = Date(timeIntervalSince1970: start + 40 * 60)

    #expect(throws: Stopped.self) {
        _ = try database.deleteText(startedBefore: cutoff) { _ in throw Stopped() }
    }

    #expect(database.hasPendingPurge)
    let reopened = try temp.openDatabase()
    #expect(try reopened.moments.count() < 60)
    _ = try reopened.deleteText(startedBefore: cutoff)
    #expect(try left(reopened, of: 60) == Array(40..<60))
    #expect(try reopened.finishPendingPurge())
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let pages = try scanner.pagesContaining("word39", databaseURL: temp.url)
    #expect(pages.database + pages.wal == 0)
}

@Test func cleanupInBatchesFinishesWhenManyRowsShareOneTime() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    for index in 0..<40 {
        try database.moments.insert(makeMoment("same word\(index)", at: start))
    }
    try database.moments.insert(makeMoment("next", at: start + 1))

    #expect(try database.deleteText(startedBefore: Date(timeIntervalSince1970: start)) == 0)
    #expect(try database.deleteText(startedBefore: Date(timeIntervalSince1970: start + 1)) == 40)
    #expect(try database.moments.count() == 1)
    #expect(try database.moments.search("next").count == 1)
}

@Test func everyBatchLeavesItsOwnNoteEvenAfterAnotherPurgeClearedIt() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    let other = try temp.openDatabase()
    try fill(database, count: 60)
    let cutoff = Date(timeIntervalSince1970: start + 40 * 60)
    var notes: [Data] = []
    var flushes: [Int] = []
    var cleared = 0

    let deleted = try database.deleteText(startedBefore: cutoff) { _ in
        notes.append(try Data(contentsOf: database.purgeMarker))
        flushes.append(database.noteFlushes)
        if notes.count == 2 {
            #expect(try other.finishPendingPurge())
            #expect(!database.hasPendingPurge)
            cleared += 1
        }
    }

    #expect(deleted == 80 && cleared == 1)
    #expect(notes.count > 3 && Set(notes).count == notes.count)
    #expect(flushes == [1, 1] + Array(repeating: 2, count: notes.count - 2))
    #expect(notes.allSatisfy { !$0.isEmpty })
    #expect(database.hasPendingPurge)
    #expect(try database.finishPendingPurge())
    #expect(!database.hasPendingPurge)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let pages = try scanner.pagesContaining("word39", databaseURL: temp.url)
    #expect(pages.database + pages.wal == 0)
}

@Test func aPendingRewriteWaitsUntilTheBatchesAreDone() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 60)
    var waited = 0

    _ = try database.deleteText(startedBefore: Date(timeIntervalSince1970: start + 40 * 60)) { _ in
        let finished = try database.finishPendingPurge()
        #expect(!finished && database.hasPendingPurge)
        waited += 1
    }

    #expect(waited > 2)
    #expect(try database.finishPendingPurge())
    #expect(!database.hasPendingPurge)
}

@Test func cleanupWithNothingOldLeavesNoPurgePending() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try fill(database, count: 5)
    #expect(try database.deleteText(startedBefore: Date(timeIntervalSince1970: start)) == 0)
    #expect(!database.hasPendingPurge)
    #expect(try database.moments.count() == 5)
}

@Test func batchesShrinkWhenSlowAndGrowWhenFast() {
    var batch = CleanupBatch()
    batch.adjust(after: .milliseconds(1))
    #expect(batch.size == 10)
    batch.adjust(after: .milliseconds(60))
    #expect(batch.size == 10)
    for _ in 0..<10 { batch.adjust(after: .seconds(1)) }
    #expect(batch.size == 1)
    for _ in 0..<20 { batch.adjust(after: .zero) }
    #expect(batch.size == CleanupBatch.largest)
}
