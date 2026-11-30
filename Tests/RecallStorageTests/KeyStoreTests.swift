import Foundation
import Testing

@testable import RecallStorage

@Test func firstLoadCreatesA256BitKey() throws {
    let store = InMemoryKeyStore()

    let key = try store.loadOrCreateKey()

    #expect(key.count == DatabaseKey.byteCount)
    #expect(try store.readKey() == key)
}

@Test func laterLoadsReturnTheSameKey() throws {
    let store = InMemoryKeyStore()

    let first = try store.loadOrCreateKey()
    let second = try store.loadOrCreateKey()

    #expect(first == second)
}

@Test func randomKeysDiffer() {
    #expect(DatabaseKey.random() != DatabaseKey.random())
}

@Test func aSavedKeyIsNeverReplaced() throws {
    let store = InMemoryKeyStore()
    let first = try store.loadOrCreateKey(named: .media)

    #expect(try store.addKey(DatabaseKey.random(), named: .media) == false)

    #expect(try store.readKey(named: .media) == first)
}

@Test func theKeyLockFileIsPrivateToThisUser() throws {
    let folder = try makeTemporaryFolder("key-lock")
    defer { try? FileManager.default.removeItem(at: folder) }

    try ProcessLock.keyCreation.held(in: folder) {}

    let path = folder.appendingPathComponent(ProcessLock.keyCreation.fileName).path
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
}
