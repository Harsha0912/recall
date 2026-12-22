import CryptoKit
import Foundation
import RecallCore
import Testing

@testable import RecallStorage

struct DriveSettings: Equatable {
    static let safe = DriveSettings(synchronous: 2, checkpointFullSync: 1)

    var synchronous: Int
    var checkpointFullSync: Int

    init(synchronous: Int, checkpointFullSync: Int) {
        self.synchronous = synchronous
        self.checkpointFullSync = checkpointFullSync
    }

    init(_ database: Database) throws {
        func value(_ name: String) throws -> Int {
            let statement = try database.prepare("PRAGMA \(name)")
            try #require(try statement.step())
            return statement.int(at: 0)
        }
        synchronous = try value("synchronous")
        checkpointFullSync = try value("checkpoint_fullfsync")
    }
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
        #expect(try DriveSettings(database) == .safe)
    }
}

@Test func deletingAndCleaningUpKeepTheSettings() throws {
    let folder = try makeTemporaryFolder("save-reaches-the-drive")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try database.moments.insert(makeMoment("a note to delete"))
    _ = try database.deleteRecords(from: .distantPast, to: .distantFuture)
    #expect(try DriveSettings(database.database) == .safe)
    #expect(try database.purgeDeletedContent())
    _ = try database.finishPendingPurge()
    #expect(try DriveSettings(database.database) == .safe)
    try database.database.execute("VACUUM")
    #expect(try DriveSettings(database.database) == .safe)
    _ = try? database.inTransaction { throw CancellationError() }
    #expect(try DriveSettings(database.database) == .safe)
}

@Test func theSettingsAreNotStoredAndAnOlderRecallStillReadsAndSaves() throws {
    let folder = try makeTemporaryFolder("save-reaches-the-drive")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keys = InMemoryKeyStore()
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    func fingerprint() throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).description
    }
    func older() throws -> RecallDatabase {
        let database = try RecallDatabase.open(in: folder, keyStore: keys)
        try database.database.execute("PRAGMA synchronous = NORMAL")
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
        #expect(try DriveSettings(database.database) == .safe)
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
