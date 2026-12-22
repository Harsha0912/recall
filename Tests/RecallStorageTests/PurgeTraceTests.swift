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
