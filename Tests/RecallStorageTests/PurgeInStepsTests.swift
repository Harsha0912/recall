import Foundation
import RecallCore
import Testing
import os

@testable import RecallStorage

private let start = 1_800_000_000.0
private let marker = "zqvorbexlumnatic"

private struct Stopped: Error {}

private struct Rig {
    let folder: URL
    let keyStore = InMemoryKeyStore()
    let database: RecallDatabase
    let url: URL

    init(_ name: String, kept: Int = 120) throws {
        folder = try makeTemporaryFolder(name)
        url = folder.appendingPathComponent(RecallDatabase.fileName)
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        for index in 0..<kept {
            try database.moments.insert(
                makeMoment(Self.text(index), at: start + Double(index) * 60)
            )
            try database.transcripts.insert(
                TranscriptRecord(
                    stream: .mic,
                    startedAt: Date(timeIntervalSince1970: start + Double(index) * 60),
                    endedAt: Date(timeIntervalSince1970: start + Double(index) * 60 + 4),
                    text: "spoken \(Self.text(index))"
                )
            )
        }
    }

    static func text(_ index: Int) -> String {
        (0..<150).map { "word\((index * 7_919 + $0 * 104_729) % 90_000)" }.joined(separator: " ")
            + " kept\(index)"
    }

    func insertSecret(_ words: String = marker) throws {
        try database.moments.insert(makeMoment("secret \(words)", at: start + 90_000))
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start + 90_000),
                endedAt: Date(timeIntervalSince1970: start + 90_004),
                text: "said \(words)"
            )
        )
    }

    func deleteSecretRows() throws {
        try database.inTransaction {
            let from = Date(timeIntervalSince1970: start + 89_000)
            let moments = try database.moments.delete(from: from, to: .distantFuture)
            let spoken = try database.transcripts.delete(from: from, to: .distantFuture)
            #expect(moments == 1)
            #expect(spoken == 1)
            try database.markPurgePending()
        }
    }

    func rewrites() -> [SearchIndexRewrite] {
        Schema.searchIndexes.map { SearchIndexRewrite(database: database.database, index: $0) }
    }

    func indexPages() throws -> Int {
        try Schema.searchIndexes.reduce(0) { total, index in
            let rows = try database.database.prepare("SELECT count(*) FROM \(index)_data")
            return try rows.step() ? total + rows.int(at: 0) : total
        }
    }

    func pages(with text: String) throws -> Int {
        let scanner = PageScanner(key: try #require(try keyStore.readKey()))
        let found = try scanner.pagesContaining(text, databaseURL: url)
        return found.database + found.wal
    }

    func journalBytes() throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path + "-wal")
        return try #require(attributes[.size] as? Int)
    }

    func checkIndexes(_ database: RecallDatabase) throws {
        for index in Schema.searchIndexes {
            try database.database.execute(
                "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)"
            )
        }
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func aPurgeInStepsRewritesEverySegmentWhileOthersSaveBetweenSteps() throws {
    let rig = try Rig("purge-steps")
    defer { rig.remove() }
    let other = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    other.database.setBusyTimeout(milliseconds: 0)
    try rig.insertSecret()
    try rig.deleteSecretRows()
    let old = try rig.rewrites().map { try $0.structure().segments }
    #expect(old.allSatisfy { !$0.isEmpty })
    let pages = try rig.indexPages()
    var steps = 0

    let finished = try rig.database.purgeText(pages: 1) { _ in
        steps += 1
        try other.moments.insert(
            makeMoment("during step\(steps)", app: "Other", at: start + 200_000 + Double(steps))
        )
        #expect(try rig.database.moments.search("kept7").count == 1)
    }

    #expect(finished)
    #expect(steps > 20)
    #expect(steps < pages * 2, "\(steps) steps for \(pages) pages")
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
    #expect(try rig.database.moments.search("during", limit: 10_000).count == steps)
    for index in 0..<120 {
        #expect(try rig.database.moments.search("kept\(index)").count == 1)
        #expect(try rig.database.transcripts.search("kept\(index)").count == 1)
    }
    try rig.checkIndexes(rig.database)
}

@Test(arguments: [1, 5, 15])
func aPurgeCutShortIsStillPendingAndFinishesAfterReopening(stopAfter: Int) throws {
    let rig = try Rig("purge-cut-short")
    defer { rig.remove() }
    try rig.insertSecret()
    try rig.deleteSecretRows()
    var steps = 0

    #expect(throws: Stopped.self) {
        _ = try rig.database.purgeText(pages: 1) { _ in
            steps += 1
            if steps == stopAfter { throw Stopped() }
        }
    }

    #expect(rig.database.hasPendingPurge)
    let reopened = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    #expect(try reopened.moments.search(marker).isEmpty)
    #expect(try reopened.moments.search("kept7").count == 1)
    #expect(try reopened.finishPendingPurge())
    #expect(!reopened.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
    try rig.checkIndexes(reopened)
}

@Test func onlyOneProgramPurgesAtATime() throws {
    let rig = try Rig("purge-one-at-a-time")
    defer { rig.remove() }
    let other = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    try rig.insertSecret()
    try rig.deleteSecretRows()
    var steps = 0
    var finishedByOther = 0

    let finished = try rig.database.purgeText(pages: 1) { _ in
        steps += 1
        if try other.finishPendingPurge() { finishedByOther += 1 }
        if try other.purgeDeletedContent(textDeleted: false) { finishedByOther += 1 }
        #expect(other.hasPendingPurge)
    }

    #expect(finished)
    #expect(steps > 20)
    #expect(finishedByOther == 0)
    #expect(!other.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
    try rig.checkIndexes(other)
}

@Test func aDeleteInAnotherProgramWaitsForThePurgeUnderWay() throws {
    let rig = try Rig("purge-two-programs")
    defer { rig.remove() }
    let other = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    try rig.insertSecret("early")
    try rig.deleteSecretRows()
    let done = DispatchSemaphore(value: 0)
    let purged = OSAllocatedUnfairLock(initialState: false)
    var steps = 0

    _ = try rig.database.purgeText(pages: 1) { took in
        steps += 1
        if steps == 3 {
            try rig.insertSecret()
            Thread.detachNewThread {
                let report = try? other.deleteRecords(
                    from: Date(timeIntervalSince1970: start + 89_000),
                    to: .distantFuture
                )
                purged.withLock { $0 = report?.purged ?? false }
                done.signal()
            }
        }
        SearchIndexRewrite.letOthersIn(after: took)
        let isDone = purged.withLock { $0 }
        #expect(!isDone)
    }

    #expect(steps > 20)
    #expect(done.wait(timeout: .now() + 60) == .success)
    let isDone = purged.withLock { $0 }
    #expect(isDone)
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
    #expect(try rig.pages(with: "early") == 0)
    try rig.checkIndexes(rig.database)
}

@Test func aPurgeThatCannotTakeItsLockKeepsItsNoteAndEmptiesTheJournal() throws {
    let rig = try Rig("purge-no-lock", kept: 20)
    defer { rig.remove() }
    let lock = rig.folder.appendingPathComponent(ProcessLock.purge.fileName)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    try rig.insertSecret()

    let report = try rig.database.deleteRecords(
        from: Date(timeIntervalSince1970: start + 89_000),
        to: .distantFuture
    )

    #expect(report.moments == 1 && !report.purged)
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.journalBytes() == 0)
    try FileManager.default.removeItem(at: lock)
    try rig.insertSecret("later")
    #expect(try rig.journalBytes() > 0)
    try ProcessLock.purge.held(in: rig.folder) {
        let finished = try rig.database.purgeDeletedContent(textDeleted: false)
        #expect(!finished)
    }
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.journalBytes() == 0)
    #expect(try rig.database.finishPendingPurge())
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aSmallIndexThatWasOnceBiggerIsRewrittenInFull() throws {
    let rig = try Rig("purge-once-bigger", kept: 40)
    defer { rig.remove() }
    func delete(after seconds: Double) throws {
        let report = try rig.database.deleteRecords(
            from: Date(timeIntervalSince1970: start + seconds),
            to: .distantFuture
        )
        #expect(report.purged)
    }
    for _ in 0..<2 {
        try rig.insertSecret("early")
        try delete(after: 89_000)
    }
    try delete(after: -60)
    try rig.database.moments.insert(makeMoment("stays", at: start))
    let words = ["b", "d", "f", "h", "k", "m", "p", "r"].map { $0 + marker }
    try rig.insertSecret(words.joined(separator: " "))

    try delete(after: 89_000)

    for word in words { #expect(try rig.pages(with: word) == 0) }
    #expect(try rig.database.moments.search("stays").count == 1)
    try rig.checkIndexes(rig.database)
}

@Test func aDeleteDuringAPurgeKeepsItsOwnPurgePending() throws {
    let rig = try Rig("purge-newer-delete", kept: 20)
    defer { rig.remove() }
    try rig.insertSecret("early")
    try rig.deleteSecretRows()
    var deletedAgain = false

    _ = try rig.database.purgeText(pages: 1) { _ in
        guard !deletedAgain else { return }
        deletedAgain = true
        try rig.insertSecret()
        try rig.deleteSecretRows()
    }

    #expect(deletedAgain)
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.database.finishPendingPurge())
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aPurgeWaitingOnlyForAReaderDoesNotRewriteTheIndexAgain() throws {
    let rig = try Rig("purge-reader", kept: 20)
    defer { rig.remove() }
    let reader = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    rig.database.database.setBusyTimeout(milliseconds: 0)
    try rig.insertSecret()
    try rig.deleteSecretRows()

    try reader.database.execute("BEGIN")
    do {
        let read = try reader.database.prepare("SELECT count(*) FROM moments")
        _ = try read.step()
        #expect(try !rig.database.purgeText())
    }
    try reader.database.execute("COMMIT")

    #expect(rig.database.hasPendingPurge)
    var steps = 0
    #expect(try rig.database.purgeText(textDeleted: false) { _ in steps += 1 })
    #expect(steps == 0)
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aNoteWithoutAnIDGetsOneBeforeItsPurgeAndIsThenCleared() throws {
    let rig = try Rig("purge-empty-note", kept: 20)
    defer { rig.remove() }
    try rig.insertSecret("early")
    try rig.deleteSecretRows()
    try Data().write(to: rig.database.purgeMarker)
    var deletedAgain = false

    _ = try rig.database.purgeText(textDeleted: false, pages: 1) { _ in
        guard !deletedAgain else { return }
        deletedAgain = true
        try rig.insertSecret()
        try rig.deleteSecretRows()
    }

    #expect(deletedAgain)
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.database.finishPendingPurge())
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func anEmptyNoteOfANewerDeleteIsNotClearedByAnEarlierPurge() throws {
    let rig = try Rig("purge-newer-empty-note", kept: 20)
    defer { rig.remove() }
    func leaveNoteWithoutAnID() throws {
        try Data().write(to: rig.database.purgeMarker, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o400],
            ofItemAtPath: rig.database.purgeMarker.path
        )
    }
    try rig.insertSecret("early")
    try rig.deleteSecretRows()
    try leaveNoteWithoutAnID()
    var deletedAgain = false

    _ = try rig.database.purgeText(now: 1_000, pages: 1) { _ in
        guard !deletedAgain else { return }
        deletedAgain = true
        try rig.insertSecret()
        try rig.deleteSecretRows()
        try leaveNoteWithoutAnID()
    }

    #expect(deletedAgain)
    #expect(rig.database.hasPendingPurge)
    #expect(try !rig.database.finishPendingPurge(now: 1_059))
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.database.finishPendingPurge(now: 1_060))
    #expect(!rig.database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aDeleteRewritesAgainWhenAnEarlierOneStillWaitsForAReader() throws {
    let rig = try Rig("purge-after-blocked", kept: 20)
    defer { rig.remove() }
    let reader = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    rig.database.database.setBusyTimeout(milliseconds: 0)
    try rig.insertSecret("early")
    try rig.deleteSecretRows()
    try reader.database.execute("BEGIN")
    do {
        let read = try reader.database.prepare("SELECT count(*) FROM moments")
        _ = try read.step()
        #expect(try !rig.database.purgeText())
    }
    try reader.database.execute("COMMIT")

    try rig.insertSecret()
    let from = Date(timeIntervalSince1970: start + 89_000)
    _ = try rig.database.moments.delete(from: from, to: .distantFuture)
    _ = try rig.database.transcripts.delete(from: from, to: .distantFuture)
    var steps = 0
    #expect(try rig.database.purgeText { _ in steps += 1 })

    #expect(steps > 0)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aDeleteIsAlreadyPendingWhenItsRowsAreGoneButItsPurgeHasNotStarted() throws {
    let rig = try Rig("purge-mark-first", kept: 5)
    defer { rig.remove() }
    try rig.insertSecret()
    let reader = try RecallDatabase.open(in: rig.folder, keyStore: rig.keyStore)
    let done = DispatchSemaphore(value: 0)
    let database = rig.database

    database.purgeRunning.lock()
    var isHeld = true
    defer { if isHeld { database.purgeRunning.unlock() } }
    Thread.detachNewThread {
        _ = try? database.deleteRecords(
            from: Date(timeIntervalSince1970: start + 89_000),
            to: .distantFuture
        )
        done.signal()
    }
    let deadline = Date().addingTimeInterval(30)
    while try !reader.moments.search(marker).isEmpty, Date() < deadline { usleep(5_000) }
    #expect(try reader.moments.search(marker).isEmpty)
    #expect(reader.hasPendingPurge)
    database.purgeRunning.unlock()
    isHeld = false

    #expect(done.wait(timeout: .now() + 60) == .success)
    #expect(!database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
}

@Test func aCheckForAPendingPurgeNeverWaitsForABusyDatabase() throws {
    let rig = try Rig("purge-check-busy", kept: 5)
    defer { rig.remove() }
    try rig.insertSecret()
    try rig.deleteSecretRows()
    let database = rig.database
    let holding = DispatchSemaphore(value: 0)
    let checked = DispatchSemaphore(value: 0)
    let released = DispatchSemaphore(value: 0)
    let waited = OSAllocatedUnfairLock(initialState: false)
    Thread.detachNewThread {
        database.database.locked {
            holding.signal()
            let isChecked = checked.wait(timeout: .now() + 30) == .success
            waited.withLock { $0 = !isChecked }
        }
        released.signal()
    }
    #expect(holding.wait(timeout: .now() + 30) == .success)

    let isFirst = database.purgeRunning.try()
    let finished = try database.finishPendingPurge()
    checked.signal()
    if isFirst { database.purgeRunning.unlock() }

    #expect(released.wait(timeout: .now() + 60) == .success)
    let hadToWait = waited.withLock { $0 }
    #expect(isFirst && !finished && !hadToWait)
    #expect(try database.finishPendingPurge())
    #expect(!database.hasPendingPurge)
}

@Test func theStructureRecordMatchesTheSegmentsOnDiskWhileARewriteIsUnderWay() throws {
    let rig = try Rig("purge-structure", kept: 60)
    defer { rig.remove() }
    var checked = 0
    var underWay = 0
    var mismatches = 0

    let finished = try rig.database.purgeText(pages: 1) { _ in
        for rewrite in rig.rewrites() {
            let structure = try rewrite.structure()
            let rows = try rig.database.database.prepare(
                "SELECT DISTINCT id >> 37 FROM \(rewrite.index)_data WHERE id > 10"
            )
            var stored: Set<Int64> = []
            while try rows.step() { stored.insert(rows.int64(at: 0)) }
            if stored != structure.segments { mismatches += 1 }
            if !structure.merges.isEmpty { underWay += 1 }
            checked += 1
        }
    }

    #expect(finished)
    #expect(mismatches == 0)
    #expect(checked > 10)
    #expect(underWay > 5)
}

@Test(arguments: [
    Data(), Data([0, 0, 0, 1]), Data([0, 0, 0, 1, 1, 1, 0, 2, 1, 1, 1, 1]),
    Data([0, 0, 0, 1, 1, 2, 0, 0, 1, 1, 1, 1]), Data([0, 0, 0, 1, 1, 1, 0, 0, 1, 1, 1, 1, 9]),
])
func aStructureRecordThatDoesNotAddUpIsRefused(record: Data) {
    #expect(throws: StorageError.self) { _ = try SearchIndexStructure(record: record) }
}
