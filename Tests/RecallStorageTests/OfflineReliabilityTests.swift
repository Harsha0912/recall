import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func offlineRestoreSearchesOnlyTheSavedCopy() throws {
    let original = try TempDatabase()
    let source = original.url.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: source) }
    let restored = try makeTemporaryFolder("restored-copy")
    defer { try? FileManager.default.removeItem(at: restored) }

    let saved = makeMoment("timberline lantern", at: 1_800_000_000)
    try original.open().insert(saved)
    try original.openDatabase().database.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    let backup = DatabaseUpgrade(now: { saved.timestamp }, freeBytes: { _ in nil })
    try backup.makeBackup(of: original.url)
    let copy = try #require(try DatabaseUpgrade.listBackups(in: source).first)
    try original.open().insert(makeMoment("afterglow harbour", at: 1_800_000_010))
    let newer = try original.open().search("afterglow")
    try #require(newer.count == 1)

    let destination = restored.appendingPathComponent(RecallDatabase.fileName)
    try FileManager.default.copyItem(
        at: source.appendingPathComponent(copy.name),
        to: destination
    )
    let key = try #require(try original.keyStore.readKey(named: .database))
    let recovered = try #require(
        try RecallDatabase.openExisting(in: restored, keyStore: InMemoryKeyStore(key: key))
    )
    let matches = try recovered.moments.search("timberline")
    let later = try recovered.moments.search("afterglow")
    let exact = matches.filter { $0.moment == saved }.count
    let observations = [
        "sourceLater": newer.count, "hits": matches.count, "exact": exact, "later": later.count,
    ]
    let data = try JSONEncoder().encode(observations)
    print("RELIABILITY_V1 " + String(decoding: data, as: UTF8.self))
    #expect(matches.map(\.moment) == [saved])
    #expect(later.isEmpty)
}
