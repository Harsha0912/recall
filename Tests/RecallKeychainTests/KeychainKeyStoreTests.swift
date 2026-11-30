import Foundation
import RecallStorage
import Security
import Testing

@testable import RecallKeychain

/// These tests never call the real Keychain. A test binary is unsigned, so
/// touching the Keychain from it can raise a password dialog for the person
/// running the tests. `FakeKeychain` stands in for the three SecItem calls.

@Test func addingAKeyThatIsNotThereSavesIt() throws {
    let keychain = FakeKeychain()
    let store = keychain.store()
    let key = DatabaseKey.random()

    #expect(try store.addKey(key, named: .database))

    #expect(try store.readKey(named: .database) == key)
    #expect(keychain.addedLabels == ["Recall database key"])
}

@Test func aDuplicateAddKeepsTheKeyThatIsAlreadyThere() throws {
    let keychain = FakeKeychain()
    let store = keychain.store()
    let winner = DatabaseKey.random()
    keychain.items["media-key"] = winner

    #expect(try store.addKey(DatabaseKey.random(), named: .media) == false)

    #expect(try store.readKey(named: .media) == winner)
}

@Test func losingTheRaceToAddReturnsTheWinnersKey() throws {
    // Another process adds its key between our read (nothing there) and
    // our add, so SecItemAdd says errSecDuplicateItem.
    let keychain = FakeKeychain()
    let winner = DatabaseKey.random()
    keychain.beforeAdd = { keychain.items["database-key"] = winner }

    let key = try keychain.store().loadOrCreateKey(named: .database)

    #expect(key == winner)
    #expect(keychain.items["database-key"] == winner)
}

@Test func otherKeychainErrorsAreThrown() {
    let keychain = FakeKeychain()
    keychain.addStatus = errSecInteractionNotAllowed

    #expect(throws: StorageError.keychain(status: errSecInteractionNotAllowed)) {
        try keychain.store().addKey(DatabaseKey.random(), named: .database)
    }
}

@Test func readingAMissingKeyReturnsNil() throws {
    #expect(try FakeKeychain().store().readKey(named: .database) == nil)
}

@Test func deletingRemovesOnlyThatKey() throws {
    let keychain = FakeKeychain()
    let store = keychain.store()
    keychain.items["database-key"] = DatabaseKey.random()
    keychain.items["media-key"] = DatabaseKey.random()

    try store.deleteKey(named: .database)
    try store.deleteKey(named: .database)

    #expect(try store.readKey(named: .database) == nil)
    #expect(try store.readKey(named: .media) != nil)
}

@Test func theDatabaseKeyKeepsItsKeychainAccount() {
    // The live database opens only while this account name stays the same.
    #expect(KeychainKeyStore.defaultAccount == "database-key")
}

@Test func keychainServiceFollowsTheEnvironmentOverride() {
    #expect(KeychainKeyStore.service(from: [:]) == "io.github.harsha0912.recall")
    #expect(
        KeychainKeyStore.service(from: ["RECALL_KEYCHAIN_SERVICE": ""])
            == "io.github.harsha0912.recall"
    )
    let throwaway = ["RECALL_KEYCHAIN_SERVICE": "io.github.harsha0912.recall.test-run"]
    #expect(KeychainKeyStore.service(from: throwaway) == "io.github.harsha0912.recall.test-run")
}
