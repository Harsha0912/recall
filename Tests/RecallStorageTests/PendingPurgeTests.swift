import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func aPurgeThatCannotFinishIsMarkedAndFinishedLater() throws {
    let folder = try makeTemporaryFolder("pending-purge")
    defer { try? FileManager.default.removeItem(at: folder) }
    let keyStore = InMemoryKeyStore()
    let database = try RecallDatabase.open(in: folder, keyStore: keyStore)
    let reader = try RecallDatabase(
        databaseURL: folder.appendingPathComponent(RecallDatabase.fileName),
        keyStore: keyStore
    )
    database.database.setBusyTimeout(milliseconds: 0)
    try database.moments.insert(makeMoment("delete me", at: 1_800_000_000))

    try reader.database.execute("BEGIN")
    do {
        let read = try reader.database.prepare("SELECT count(*) FROM moments")
        _ = try read.step()
        let deleted = try database.deleteRecords(
            from: Date(timeIntervalSince1970: 1_799_999_000),
            to: Date(timeIntervalSince1970: 1_800_001_000)
        )
        #expect(deleted.moments == 1)
        #expect(!deleted.purged)
    }
    try reader.database.execute("COMMIT")

    let reopened = try RecallDatabase.open(in: folder, keyStore: keyStore)
    #expect(reopened.hasPendingPurge)
    #expect(try reopened.finishPendingPurge())
    #expect(!reopened.hasPendingPurge)
    #expect(!database.hasPendingPurge)
}
