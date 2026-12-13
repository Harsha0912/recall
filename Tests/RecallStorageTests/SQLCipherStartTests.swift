import Foundation
import Testing

@testable import RecallStorage

@Test func sqlCipherHasFinishedStartingBeforeAnyDatabaseOpens() throws {
    let database = try TempDatabase()

    _ = try Database(url: database.url, key: DatabaseKey.random())

    #expect(Database.sqlCipherStartStatus == 0)
}

extension ProcessRaceTests {
    @Test func freshProcessesOpeningManyDatabasesAtOnceAllUnlockThem() async throws {
        let root = try makeTemporaryFolder("sqlcipher-start-race")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let race = ProcessRace(dataDirectory: data, keysFolder: keys)

        let outputs = try await onGCDThread { try race.run("open-many-databases", copies: 8) }

        #expect(outputs == Array(repeating: "ok", count: 8))
    }
}
