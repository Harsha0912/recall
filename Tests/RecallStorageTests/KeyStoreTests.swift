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

@Test func waitingForAHeldKeyLockEndsWithAnErrorNamingTheFile() throws {
    let folder = try makeTemporaryFolder("key-lock-held")
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent(ProcessLock.keyCreation.fileName).path
    let holder = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    try #require(holder >= 0)
    defer { close(holder) }
    try #require(flock(holder, LOCK_EX | LOCK_NB) == 0)
    var waited = false
    var ran = false
    let start = Date()

    var caught: StorageError?
    do {
        try ProcessLock.keyCreation.held(
            in: folder,
            timeout: 0.2,
            whileWaiting: { waited = true }
        ) { ran = true }
    } catch let error as StorageError {
        caught = error
    }

    #expect(caught == .lockWaitTimedOut(path: path, seconds: 0.2))
    #expect(Date().timeIntervalSince(start) < 5)
    #expect(waited)
    #expect(!ran)
    #expect(caught.map { String(describing: $0) }?.contains(path) == true)
}
