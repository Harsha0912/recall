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
