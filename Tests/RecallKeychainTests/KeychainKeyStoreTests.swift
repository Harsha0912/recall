import Foundation
import LocalAuthentication
import RecallStorage
import Security
import Testing

@testable import RecallKeychain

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

@Test func aStoreThatMayNotAskReadsWithInteractionTurnedOff() throws {
    let keychain = FakeKeychain()

    _ = try keychain.store(allowsInteraction: false).readKey(named: .database)
    _ = try keychain.store().readKey(named: .database)

    let quiet = keychain.queries[0][kSecUseAuthenticationContext] as? LAContext
    #expect(quiet?.interactionNotAllowed == true)
    #expect(keychain.queries[1][kSecUseAuthenticationContext] == nil)
}
