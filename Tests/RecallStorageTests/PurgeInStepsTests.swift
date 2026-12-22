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
