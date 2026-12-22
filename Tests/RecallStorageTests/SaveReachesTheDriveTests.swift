import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private let full = 2

private func synchronous(_ database: Database) throws -> Int {
    let statement = try database.prepare("PRAGMA synchronous")
    try #require(try statement.step())
    return statement.int(at: 0)
}

@Test func everyConnectionPushesEachSaveToTheDrive() throws {
    let folder = try makeTemporaryFolder("save-reaches-the-drive")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    let first = try RecallDatabase.open(in: folder, keyStore: keys)
    let second = try RecallDatabase.open(in: folder, keyStore: keys)
    let existing = try #require(try RecallDatabase.openExisting(in: folder, keyStore: keys))
    let other = try Database(
        url: folder.appendingPathComponent("other.db"),
        key: DatabaseKey.random()
    )
    for database in [first.database, second.database, existing.database, other] {
        #expect(try synchronous(database) == full)
    }
}

@Test func deletingAndCleaningUpKeepTheSetting() throws {
    let folder = try makeTemporaryFolder("save-reaches-the-drive")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.moments.insert(makeMoment("a note to delete"))
    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    #expect(try synchronous(database.database) == full)
    #expect(try database.purgeDeletedContent())
    _ = try database.finishPendingPurge()
    #expect(try synchronous(database.database) == full)
    try database.database.execute("VACUUM")
    #expect(try synchronous(database.database) == full)
    _ = try? database.inTransaction { throw CancellationError() }
    #expect(try synchronous(database.database) == full)
}
