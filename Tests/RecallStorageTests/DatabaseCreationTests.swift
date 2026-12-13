import Foundation
import Testing

@testable import RecallStorage

@Test func delayedDatabaseCreationPreservesTheCommittedMoment() throws {
    let folder = try makeTemporaryFolder("delayed-database-creation")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let key = DatabaseKey.random()
    let first = makeMoment("quartzledger first entry")
    weak var connection: Database?
    do {
        let writer = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key))
        connection = writer.database
        try writer.moments.insert(first)
    }
    try #require(connection == nil)
    let before = try FileManager.default.attributesOfItem(atPath: url.path)
    let inode = try #require(before[.systemFileNumber] as? NSNumber)

    try RecallDatabase.createDatabaseFileIfMissing(at: url)

    let after = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect((after[.systemFileNumber] as? NSNumber) == inode)
    #expect((after[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let reopened = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore(key: key))
    #expect(try reopened.schemaVersion() == Schema.latestVersion)
    #expect(try reopened.moments.count() == 1)
    #expect(try reopened.moments.search("quartzledger").map(\.moment) == [first])

    let second = makeMoment("cedarledger second entry", at: 1_800_000_001)
    try reopened.moments.insert(second)
    #expect(try reopened.moments.count() == 2)
    #expect(try reopened.moments.search("cedarledger").map(\.moment) == [second])
}

@Test func databaseCreationRequiresAParentAndCreatesAPrivateFile() throws {
    let folder = try makeTemporaryFolder("private-database-creation")
    defer { try? FileManager.default.removeItem(at: folder) }
    let parent = folder.appendingPathComponent("data")
    let url = parent.appendingPathComponent(RecallDatabase.fileName)

    #expect(throws: POSIXError.self) {
        try RecallDatabase.createDatabaseFileIfMissing(at: url)
    }
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    try RecallDatabase.createDatabaseFileIfMissing(at: url)

    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect((attributes[.size] as? NSNumber)?.intValue == 0)
}

@Test func aFailedSchemaLockLeavesTheNewDatabaseAndKeyUncreated() throws {
    let folder = try makeTemporaryFolder("first-database-lock")
    defer { try? FileManager.default.removeItem(at: folder) }
    let lock = folder.appendingPathComponent(ProcessLock.schema.fileName)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
    let store = InMemoryKeyStore()

    #expect(throws: StorageError.keyLockFailed(path: lock.path, errno: EISDIR)) {
        try RecallDatabase.open(in: folder, keyStore: store)
    }

    let database = folder.appendingPathComponent(RecallDatabase.fileName)
    #expect(!FileManager.default.fileExists(atPath: database.path))
    #expect(try store.readKey() == nil)
}

@Test func delayedDatabaseCreationRejectsADirectoryOrSymbolicLink() throws {
    let folder = try makeTemporaryFolder("first-database-path")
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent(RecallDatabase.fileName)
    let target = folder.appendingPathComponent("target")
    let original = Data("existing data".utf8)
    try original.write(to: target)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
    #expect(throws: POSIXError.self) {
        try RecallDatabase.createDatabaseFileIfMissing(at: url)
    }
    #expect(try Data(contentsOf: target) == original)

    try FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    #expect(throws: POSIXError.self) {
        try RecallDatabase.createDatabaseFileIfMissing(at: url)
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty)
}
