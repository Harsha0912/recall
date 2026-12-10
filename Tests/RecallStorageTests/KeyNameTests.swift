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
    // The live database opens only while this account name stays the same.
    #expect(KeyName.database.rawValue == "database-key")
    #expect(KeychainKeyStore.defaultAccount == "database-key")
    #expect(KeyName.media.rawValue == "media-key")
}
