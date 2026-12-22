import Foundation
import RecallCore
import Testing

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
            database.markPurgePending()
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

@Test func deletedWordsLeaveNoTraceInTheIndexEvenRightAfterAnotherPurge() throws {
    let rig = try Rig("purge-separators", kept: 0)
    defer { rig.remove() }
    let stem = "zqvorbexlumnaticploxtravendiquor"
    func words(_ last: ClosedRange<Int>) -> [String] {
        (1_000..<3_000).flatMap { number in last.map { "\(stem)\(number)\($0)" } }
    }
    try rig.database.moments.insert(
        makeMoment(words(0...0).joined(separator: " "), at: start)
    )
    let secret = words(1...9)
    try rig.database.moments.insert(
        makeMoment(secret.joined(separator: " "), at: start + 90_000)
    )
    #expect(try rig.database.purgeDeletedContent())

    let report = try rig.database.deleteRecords(
        from: Date(timeIntervalSince1970: start + 89_000),
        to: .distantFuture
    )

    #expect(report.moments == 1)
    #expect(report.purged)
    let entry = try rig.database.database.prepare("SELECT CAST(term AS BLOB) FROM moments_fts_idx")
    let deleted = Set(secret)
    var left: [String] = []
    while try entry.step() {
        let word = String(decoding: entry.data(at: 0).dropFirst(), as: UTF8.self)
        if deleted.contains(word) { left.append(word) }
    }
    #expect(left.isEmpty, "\(left.count) deleted words still in the index")
    #expect(try rig.pages(with: secret[left.isEmpty ? 0 : secret.firstIndex(of: left[0])!]) == 0)
    #expect(try rig.database.moments.search("\(stem)10000").count == 1)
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
    #expect(try rig.database.purgeText { _ in steps += 1 })
    #expect(steps == 0)
    #expect(!rig.database.hasPendingPurge)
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

    #expect(done.wait(timeout: .now() + 60) == .success)
    #expect(!database.hasPendingPurge)
    #expect(try rig.pages(with: marker) == 0)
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
