import Foundation
import Testing

@testable import RecallStorage

@Test func anEmptyKeyIsRejectedBeforeTheDatabaseIsOpened() throws {
    let database = try TempDatabase()
    let emptyKeys = InMemoryKeyStore(key: Data())

    #expect(throws: StorageError.badKeyLength(0)) {
        try RecallDatabase(databaseURL: database.url, keyStore: emptyKeys)
    }
    #expect(!FileManager.default.fileExists(atPath: database.url.path))
}

@Test func anEmptyKeyIsRejectedByTheLowLevelOpenToo() throws {
    let database = try TempDatabase()

    #expect(throws: StorageError.badKeyLength(0)) {
        try Database(url: database.url, key: Data())
    }
    #expect(!FileManager.default.fileExists(atPath: database.url.path))
}

@Test func anEmptyKeyErrorSaysTheKeyIsEmpty() {
    let message = StorageError.badKeyLength(0).description

    #expect(message.contains("empty"))
    #expect(StorageError.badKeyLength(16).description.contains("16 bytes"))
}

@Test func aRefusedKeyErrorSaysTheKeyWasNotEmpty() {
    let message = StorageError.keyNotAccepted(code: 1, message: "from SQLCipher").description

    #expect(message.contains("32-byte"))
    #expect(message.contains("SQLite error 1: from SQLCipher"))
}
