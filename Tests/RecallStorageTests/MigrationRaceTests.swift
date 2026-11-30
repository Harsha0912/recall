import Foundation
import Testing

@testable import RecallStorage

/// After an update that adds a schema step, the app and a CLI process
/// (for example `recall mcp`, started at login) can open the old file at
/// the same moment. Both must end up on the latest schema. Real processes,
/// with keys in a file-backed key store, never the Keychain.

private let copies = 3

extension ProcessRaceTests {
    @Test func processesOpeningAVersionTwoDatabaseTogetherAllUpgradeIt() async throws {
        let root = try makeTemporaryFolder("migration-race")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let key = DatabaseKey.random()
        try key.write(to: keys.appendingPathComponent(KeyName.database.rawValue))
        try makeDatabase(atVersion: 2, in: data, key: key)
        let race = ProcessRace(dataDirectory: data, keysFolder: keys)

        let outputs = try await onGCDThread { try race.run("open-database", copies: copies) }

        #expect(outputs == Array(repeating: "ok", count: copies))
        let database = try RecallDatabase.open(in: data, keyStore: InMemoryKeyStore(key: key))
        #expect(try database.schemaVersion() == Schema.latestVersion)
        #expect(try database.moments.count() == copies)
    }

    @Test func processesOpeningABrandNewDatabaseTogetherAllSucceed() async throws {
        let root = try makeTemporaryFolder("new-database-race")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appendingPathComponent("data")
        let keys = try makeKeysFolder(in: root)
        let race = ProcessRace(dataDirectory: data, keysFolder: keys)

        let outputs = try await onGCDThread { try race.run("open-database", copies: copies) }

        #expect(outputs == Array(repeating: "ok", count: copies))
        let key = try Data(contentsOf: keys.appendingPathComponent(KeyName.database.rawValue))
        let database = try RecallDatabase.open(in: data, keyStore: InMemoryKeyStore(key: key))
        #expect(try database.schemaVersion() == Schema.latestVersion)
        #expect(try database.moments.count() == copies)
    }
}

/// A file the way an older Recall left it: migrated to `version` only.
private func makeDatabase(atVersion version: Int, in data: URL, key: Data) throws {
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    let connection = try Database(
        url: data.appendingPathComponent(RecallDatabase.fileName),
        key: key
    )
    try connection.execute("PRAGMA journal_mode = WAL")
    try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(version)))
}

/// Without the process lock: two connections in one process migrating the
/// same version 2 file together. The re-read inside the transaction alone
/// must keep the second from running a step twice.
@Test func twoConnectionsMigratingTogetherBothSucceed() async throws {
    let root = try makeTemporaryFolder("migrate-two-connections")
    defer { try? FileManager.default.removeItem(at: root) }
    let key = DatabaseKey.random()
    try makeDatabase(atVersion: 2, in: root, key: key)
    let url = root.appendingPathComponent(RecallDatabase.fileName)

    let results = try await withThrowingTaskGroup(of: Int.self) { group in
        for _ in 0..<2 {
            group.addTask {
                try await onGCDThread {
                    let connection = try Database(url: url, key: key)
                    try Schema.migrate(connection)
                    return try Schema.version(of: connection)
                }
            }
        }
        return try await group.reduce(into: []) { $0.append($1) }
    }

    #expect(results == [Schema.latestVersion, Schema.latestVersion])
}
