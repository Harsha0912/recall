import CryptoKit
import Foundation
import RecallCore
import Testing

@testable import RecallStorage

func waitsForTheDriveAtEachMerge(_ database: Database) throws -> Bool {
    let statement = try database.prepare("PRAGMA checkpoint_fullfsync")
    try #require(try statement.step())
    return statement.int(at: 0) == 1
}

@Test func everyConnectionWaitsForTheDriveAtEachMerge() throws {
    let folder = try makeTemporaryFolder("journal-merge")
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
        #expect(try waitsForTheDriveAtEachMerge(database))
    }
}

@Test func deletingAndCleaningUpKeepTheSetting() throws {
    let folder = try makeTemporaryFolder("journal-merge")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.moments.insert(makeMoment("a note to delete"))
    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    #expect(try waitsForTheDriveAtEachMerge(database.database))
    #expect(try database.purgeDeletedContent())
    _ = try database.finishPendingPurge()
    #expect(try waitsForTheDriveAtEachMerge(database.database))
    try database.database.execute("VACUUM")
    #expect(try waitsForTheDriveAtEachMerge(database.database))
    _ = try? database.inTransaction { throw CancellationError() }
    #expect(try waitsForTheDriveAtEachMerge(database.database))
}

@Test func theSettingIsNotStoredAndAnOlderRecallStillReadsAndSaves() throws {
    let folder = try makeTemporaryFolder("journal-merge")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    func fingerprint() throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).description
    }
    func older() throws -> RecallDatabase {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.database.execute("PRAGMA checkpoint_fullfsync = OFF")
        return database
    }
    do {
        let database = try older()
        try database.moments.insert(makeMoment("saved before", at: 1_800_000_000))
        try database.database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    }
    let before = try fingerprint()
    do {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        #expect(try waitsForTheDriveAtEachMerge(database.database))
        #expect(try database.moments.search("before").count == 1)
    }
    #expect(try fingerprint() == before)
    do {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.moments.insert(makeMoment("saved with it", at: 1_800_000_060))
    }
    do {
        let database = try older()
        try database.moments.insert(makeMoment("saved after", at: 1_800_000_120))
        #expect(try database.moments.search("saved").count == 3)
    }
    let database = try RecallDatabase.open(in: folder, keyStore: keys)
    #expect(try database.moments.search("saved").count == 3)
    #expect(try database.moments.count() == 3)
}
