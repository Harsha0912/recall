import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let start = 1_800_000_000.0
private let word = "zqvorbexlumnatic"

private final class History {
    let folder: URL
    let keyStore: InMemoryKeyStore
    let database: RecallDatabase
    var url: URL { folder.appendingPathComponent(RecallDatabase.fileName) }

    init(kept: Int = 60) throws {
        folder = try makeTemporaryFolder("index-rewrite")
        keyStore = InMemoryKeyStore()
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        for index in 0..<kept {
            try save("kept\(index) " + Self.filler(index), at: Double(index) * 60)
        }
    }

    init(copying other: History, to copy: URL) throws {
        folder = copy
        keyStore = other.keyStore
        database = try RecallDatabase.open(in: copy, keyStore: other.keyStore)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func filler(_ index: Int) -> String {
        (0..<150).map { "word\((index * 7_919 + $0 * 104_729) % 90_000)" }.joined(separator: " ")
    }

    func save(_ text: String, at offset: Double, in database: RecallDatabase? = nil) throws {
        let database = database ?? self.database
        try database.moments.insert(makeMoment(text, at: start + offset))
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: Date(timeIntervalSince1970: start + offset),
                endedAt: Date(timeIntervalSince1970: start + offset + 4),
                text: "spoken \(text)"
            )
        )
    }

    func delete(at offset: Double, in database: RecallDatabase? = nil) throws -> DeletedRecords {
        try (database ?? self.database).deleteRecords(
            from: Date(timeIntervalSince1970: start + offset - 5),
            to: Date(timeIntervalSince1970: start + offset + 10)
        )
    }

    func deleteLeavingAnEmptyNote(at offset: Double) throws {
        let from = Date(timeIntervalSince1970: start + offset - 5)
        let to = Date(timeIntervalSince1970: start + offset + 10)
        try database.inTransaction {
            _ = try database.moments.delete(from: from, to: to)
            _ = try database.transcripts.delete(from: from, to: to)
        }
        #expect(FileManager.default.createFile(atPath: note.path, contents: Data()))
    }

    var note: URL { database.purgeMarker }

    func journalBytes() throws -> Int {
        try Data(contentsOf: URL(fileURLWithPath: url.path + "-wal")).count
    }

    func bothPieces() throws -> [Set<Int64>] { try Schema.searchIndexes.map(pieces) }

    func copied() throws -> History {
        let copy = FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-index-rewrite-copy-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: folder, to: copy)
        return try History(copying: self, to: copy)
    }

    func another() throws -> RecallDatabase {
        try RecallDatabase(databaseURL: url, keyStore: keyStore)
    }

    func pieces(of index: String) throws -> Set<Int64> {
        let rows = try database.database.prepare(
            "SELECT DISTINCT id >> 37 FROM \(index)_data WHERE id > 10"
        )
        var pieces: Set<Int64> = []
        while try rows.step() { pieces.insert(rows.int64(at: 0)) }
        return pieces
    }

    func pages(with text: String) throws -> Int {
        let scanner = PageScanner(key: try #require(try keyStore.readKey()))
        let found = try scanner.pagesContaining(text, databaseURL: url)
        return found.database + found.wal
    }

    func expectOnlyKeptText(without text: String, kept: Int = 60) throws {
        #expect(try pages(with: text) == 0)
        #expect(try database.moments.search(text).isEmpty)
        #expect(try database.moments.count() == kept)
        #expect(try database.moments.search("kept7").count == 1)
        for index in Schema.searchIndexes {
            try database.database.execute(
                "INSERT INTO \(index)(\(index), rank) VALUES ('integrity-check', 1)"
            )
        }
    }
}

@Test func aDeleteRewritesBothIndexesInFull() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    #expect(try history.database.purgeDeletedContent())
    let before = try Schema.searchIndexes.map { try history.pieces(of: $0) }
    #expect(before.allSatisfy { $0.count == 1 })

    #expect(try history.delete(at: 90_000).purged)

    for (index, old) in zip(Schema.searchIndexes, before) {
        let new = try history.pieces(of: index)
        #expect(new.count == 1)
        #expect(new.isDisjoint(with: old))
    }
    #expect(!history.database.hasPendingPurge)
    try history.expectOnlyKeptText(without: word)
}

@Test func aDeleteCutShortAfterItsCommitIsFinishedAtTheNextStart() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    let files = try EncryptedFileStore(
        dataDirectory: history.folder,
        key: DatabaseKey.random(),
        playbackFolder: history.folder.appendingPathComponent("playback")
    )
    let now = Date()
    let path = try files.write(
        Data([1, 2, 3]),
        kind: .audio,
        startedAt: now,
        fileExtension: "m4a"
    )
    let row = MediaRow.audio(
        AudioSegment(
            stream: .mic,
            file: path,
            startedAt: now,
            endedAt: now.addingTimeInterval(1),
            bytes: 3
        )
    )
    try PendingMediaRows.keep(row, in: files)
    for pending in [path, PendingMediaRows.sidecarPath(for: path)] {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: start + 90_000)],
            ofItemAtPath: history.folder.appendingPathComponent(pending).path
        )
    }
    let copy = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-index-rewrite-copy-\(UUID().uuidString)")

    let deleted = try history.database.deleteRecords(
        from: Date(timeIntervalSince1970: start + 80_000),
        to: .distantFuture,
        discardPendingIn: MediaFolder(dataDirectory: history.folder),
        removePending: { url in
            history.database.database.whenCommitted {
                if !FileManager.default.fileExists(atPath: copy.path) {
                    try? FileManager.default.copyItem(at: history.folder, to: copy)
                }
            }
            return try PendingMediaRows.unlinkPending(url)
        }
    )
    #expect(deleted.purged)
    #expect(FileManager.default.fileExists(atPath: copy.path))

    let restarted = try History(copying: history, to: copy)
    #expect(try restarted.database.moments.count() == 60)
    #expect(restarted.database.hasPendingPurge)
    #expect(try restarted.database.finishPendingPurge())
    #expect(!restarted.database.hasPendingPurge)
    try restarted.expectOnlyKeptText(without: word)
}

@Test func aFullDiskLeavesTheRewritePendingUntilThereIsRoom() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    #expect(try history.database.purgeDeletedContent())
    try history.database.database.execute("VACUUM")
    let size = try history.database.database.prepare("PRAGMA page_count")
    #expect(try size.step())
    let limit = size.int(at: 0) + 8
    try size.reset()
    try history.database.database.execute("PRAGMA max_page_count = \(limit)")

    let deleted = try history.delete(at: 90_000)

    #expect(deleted.moments == 1)
    #expect(!deleted.purged)
    #expect(history.database.hasPendingPurge)
    #expect(throws: (any Error).self) { try history.database.finishPendingPurge() }
    #expect(history.database.hasPendingPurge)
    #expect(try history.database.moments.search("kept7").count == 1)

    try history.database.database.execute("PRAGMA max_page_count = 1000000")
    #expect(try history.database.finishPendingPurge())
    #expect(!history.database.hasPendingPurge)
    try history.expectOnlyKeptText(without: word)
}

@Test func aBlockedDeleteStaysPendingAndRewritesOnlyOnce() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    let reader = try history.another()
    history.database.database.setBusyTimeout(milliseconds: 0)
    try reader.database.execute("BEGIN")
    let read = try reader.database.prepare("SELECT count(*) FROM moments")
    #expect(try read.step())

    #expect(try !history.delete(at: 90_000).purged)
    #expect(history.database.hasPendingPurge)
    let rewritten = try Schema.searchIndexes.map { try history.pieces(of: $0) }
    for _ in 0..<3 {
        #expect(try !history.database.finishPendingPurge())
        #expect(history.database.hasPendingPurge)
    }
    #expect(try Schema.searchIndexes.map { try history.pieces(of: $0) } == rewritten)

    let later = "ploxtravendiquor"
    try history.save(later, at: 95_000)
    #expect(try !history.delete(at: 95_000).purged)
    try read.reset()
    try reader.database.execute("COMMIT")

    #expect(try history.database.finishPendingPurge())
    #expect(!history.database.hasPendingPurge)
    try history.expectOnlyKeptText(without: word)
    try history.expectOnlyKeptText(without: later)
}

@Test func deletesFromTwoConnectionsAtOnceEachFinishBeforeTheyReport() async throws {
    let history = try History()
    let other = try history.another()
    let words = (0..<6).map { "\(word)\($0)" }
    for (index, text) in words.enumerated() {
        try history.save(text, at: 90_000 + Double(index) * 60)
    }

    try await withThrowingTaskGroup(of: Bool.self) { group in
        for index in words.indices {
            let database = index.isMultiple(of: 2) ? history.database : other
            let from = Date(timeIntervalSince1970: start + 90_000 + Double(index) * 60 - 5)
            group.addTask {
                let deleted = try BusyRetry.standard.run {
                    try database.deleteRecords(from: from, to: from.addingTimeInterval(20))
                }
                return deleted.moments == 1 && (deleted.purged || database.hasPendingPurge)
            }
        }
        for try await honest in group { #expect(honest) }
    }

    if history.database.hasPendingPurge { #expect(try history.database.finishPendingPurge()) }
    #expect(!history.database.hasPendingPurge)
    for text in words { try history.expectOnlyKeptText(without: text) }
}

@Test func aDeleteThatCannotNoteItsRewriteIsRolledBack() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    let marker = history.database.purgeMarker
    try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: true)
    try Data([1]).write(to: marker.appendingPathComponent("file"))

    #expect(throws: (any Error).self) { try history.delete(at: 90_000) }
    #expect(try history.database.moments.search(word).count == 1)

    try FileManager.default.removeItem(at: marker)
    #expect(try history.delete(at: 90_000).purged)
    try history.expectOnlyKeptText(without: word)
}

@Test func aRewriteLeavesANoteThatChangedWhileItRan() throws {
    let history = try History()
    let other = try history.another()
    try history.database.markPurgePending()

    let finished = try history.database.purgeDeletedContent(textDeleted: true) {
        try other.markPurgePending()
    }

    #expect(finished)
    #expect(other.hasPendingPurge)
    let before = try Schema.searchIndexes.map { try history.pieces(of: $0) }
    #expect(try history.database.finishPendingPurge())
    #expect(!other.hasPendingPurge)
    for (index, old) in zip(Schema.searchIndexes, before) {
        #expect(try history.pieces(of: index).isDisjoint(with: old))
    }
}

@Test func anEmptyNoteIsRewrittenOnceWhileAReaderHoldsTheJournal() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    try history.deleteLeavingAnEmptyNote(at: 90_000)
    #expect(try history.pages(with: word) > 0)
    let reader = try history.another()
    history.database.database.setBusyTimeout(milliseconds: 0)
    try reader.database.execute("BEGIN")
    let read = try reader.database.prepare("SELECT count(*) FROM moments")
    #expect(try read.step())

    #expect(try !history.database.finishPendingPurge())
    let rewritten = try history.bothPieces()
    let journal = try history.journalBytes()
    #expect(try !Data(contentsOf: history.note).isEmpty)
    for _ in 0..<5 {
        #expect(try !history.database.finishPendingPurge())
        #expect(history.database.hasPendingPurge)
        #expect(try history.journalBytes() == journal)
    }
    #expect(try history.bothPieces() == rewritten)

    let restarted = try history.copied()
    #expect(restarted.database.hasPendingPurge)
    #expect(try restarted.database.finishPendingPurge())
    #expect(!restarted.database.hasPendingPurge)
    try restarted.expectOnlyKeptText(without: word)

    try read.reset()
    try reader.database.execute("COMMIT")
    #expect(try history.database.finishPendingPurge())
    #expect(!history.database.hasPendingPurge)
    #expect(try history.bothPieces() == rewritten)
    try history.expectOnlyKeptText(without: word)
}

@Test func anEmptyNoteThatCannotBeNamedIsRetriedLessAndLessOften() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    try history.deleteLeavingAnEmptyNote(at: 90_000)
    try FileManager.default.setAttributes(
        [.posixPermissions: 0o400],
        ofItemAtPath: history.note.path
    )
    let reader = try history.another()
    history.database.database.setBusyTimeout(milliseconds: 0)
    try reader.database.execute("BEGIN")
    let read = try reader.database.prepare("SELECT count(*) FROM moments")
    #expect(try read.step())

    var rewrites: [TimeInterval] = []
    var last = try history.bothPieces()
    for second in stride(from: 1_000.0, through: 1_600, by: 5) {
        #expect(try !history.database.finishPendingPurge(now: second))
        let pieces = try history.bothPieces()
        if pieces != last { rewrites.append(second) }
        last = pieces
    }
    #expect(rewrites == [1_000, 1_060, 1_180, 1_420])
    #expect(try Data(contentsOf: history.note).isEmpty)

    try read.reset()
    try reader.database.execute("COMMIT")
    #expect(try !history.database.finishPendingPurge(now: 1_895))
    #expect(history.database.hasPendingPurge)
    #expect(try history.database.finishPendingPurge(now: 1_900))
    #expect(!history.database.hasPendingPurge)
    try history.expectOnlyKeptText(without: word)
}

@Test func aRewriteOfAnEmptyNoteThatFailsIsFinishedAtTheNextStart() throws {
    let history = try History()
    try history.save(word, at: 90_000)
    try history.deleteLeavingAnEmptyNote(at: 90_000)
    try history.database.database.execute("VACUUM")
    let size = try history.database.database.prepare("PRAGMA page_count")
    #expect(try size.step())
    let limit = size.int(at: 0) + 8
    try size.reset()
    try history.database.database.execute("PRAGMA max_page_count = \(limit)")

    #expect(throws: (any Error).self) { try history.database.finishPendingPurge() }
    #expect(history.database.hasPendingPurge)

    let restarted = try history.copied()
    #expect(restarted.database.hasPendingPurge)
    #expect(try restarted.database.finishPendingPurge())
    #expect(!restarted.database.hasPendingPurge)
    try restarted.expectOnlyKeptText(without: word)
}

@Test func theWaitForAnUnnamedNoteStopsGrowingAtAnHour() {
    var retry = UnnamedNoteRetry()
    var waits: [TimeInterval] = []
    for _ in 0..<9 {
        retry.postpone(from: 10)
        waits.append(retry.due - 10)
    }
    #expect(waits == [60, 120, 240, 480, 960, 1_920, 3_600, 3_600, 3_600])
}
