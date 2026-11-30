import Foundation
import RecallKit
import RecallStorage
import Testing

@Test func aDeletedOrReplacedDatabaseFileIsNoticed() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-watch-tests-\(UUID().uuidString)")
    _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let watch = try #require(DatabaseFileWatch(dataDirectory: folder))
    #expect(watch.isStillThere())

    try FileManager.default.removeItem(at: folder)
    #expect(!watch.isStillThere())

    _ = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    #expect(!watch.isStillThere())
    try? FileManager.default.removeItem(at: folder)
}
