import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func aSearchDoesNotWaitForAWriteInProgressAndSeesItOnceSaved() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.moments.insert(makeMoment("violet"))
    let searched = DispatchSemaphore(value: 0)
    let counts = Counts()

    try database.inTransaction {
        try database.moments.insert(makeMoment("violet two", at: 1_800_000_100))
        #expect(try database.moments.search("violet").count == 2)
        Thread.detachNewThread {
            counts.set((try? database.moments.search("violet").count) ?? -1)
            searched.signal()
        }
        #expect(searched.wait(timeout: .now() + 20) == .success)
        #expect(counts.value == 1)
    }

    #expect(try database.moments.search("violet").count == 2)
}

@Test func aDeleteIsGoneFromTheNextSearchAndItsPurgeStillFinishes() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    try database.moments.insert(makeMoment("violet", at: 1_800_000_000))
    #expect(try database.moments.search("violet").count == 1)
    #expect(try database.moments.appNames(limit: 5) == ["Notes"])

    let deleted = try database.deleteRecords(from: .distantPast, to: .distantFuture)

    #expect(deleted.purged)
    #expect(try database.moments.search("violet").isEmpty)
    #expect(try database.moments.appNames(limit: 5).isEmpty)
    let scanner = PageScanner(key: try #require(try temp.keyStore.readKey()))
    let pages = try scanner.pagesContaining("violet", databaseURL: temp.url)
    #expect(pages.database + pages.wal == 0)
}

@Test func aReadConnectionCannotWriteOrCreateADatabase() throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    #expect(throws: StorageError.self) {
        try database.database.reading { try $0.execute("DELETE FROM moments") }
    }
    let key = try #require(try temp.keyStore.readKey())
    let missing = temp.url.deletingLastPathComponent().appendingPathComponent("missing.db")
    #expect(throws: StorageError.self) { _ = try Database(url: missing, key: key, queryOnly: true) }
    #expect(!FileManager.default.fileExists(atPath: missing.path))
}

@Test func moreReadersThanConnectionsAllGetTheirTurn() async throws {
    let temp = try TempDatabase()
    let database = try temp.openDatabase()
    for index in 0..<50 {
        try database.moments.insert(makeMoment("violet \(index)", at: 1_800_000_000 + Double(index)))
    }
    let found = try await withThrowingTaskGroup(of: Int.self) { group in
        for _ in 0..<40 {
            group.addTask { try database.moments.search("violet", limit: 100).count }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }
    #expect(found == Array(repeating: 50, count: 40))
}

private final class Counts: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var value: Int { lock.withLock { stored } }
    func set(_ count: Int) { lock.withLock { stored = count } }
}
