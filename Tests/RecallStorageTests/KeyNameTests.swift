import Foundation
import Testing

@testable import RecallStorage

@Test func databaseAndMediaKeysAreSeparate() throws {
    let store = InMemoryKeyStore()

    let databaseKey = try store.loadOrCreateKey(named: .database)
    let mediaKey = try store.loadOrCreateKey(named: .media)

    #expect(databaseKey != mediaKey)
    #expect(try store.readKey() == databaseKey)
    #expect(try store.readKey(named: .media) == mediaKey)
}

@Test func theDatabaseKeyKeepsItsKeychainAccount() {
    #expect(KeyName.database.rawValue == "database-key")
    #expect(KeyName.media.rawValue == "media-key")
}
