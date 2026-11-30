import Foundation
import RecallKit
import RecallStorage
import Testing

/// Deleting the data folder while the app runs must be noticed, so the app
/// stops and says so instead of "recording" into a deleted file.
@Test func aDeletedOrReplacedDatabaseFileIsNoticed() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-watch-tests-\(UUID().uuidString)")
    _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let watch = try #require(DatabaseFileWatch(dataDirectory: folder))
    #expect(watch.isStillThere())

    try FileManager.default.removeItem(at: folder)
    #expect(!watch.isStillThere())

    // A new folder with a new database is a different file.
    _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    #expect(!watch.isStillThere())
    try? FileManager.default.removeItem(at: folder)
}
