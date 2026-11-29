import Foundation
import Testing

@testable import RecallStorage

/// A made-up version 2, shaped like the planned `frames` table, used only to
/// prove that a new step upgrades a file that is already at version 1.
private let testOnlyVersion2 = """
    CREATE TABLE frames_test (
        id          INTEGER PRIMARY KEY,
        captured_at REAL NOT NULL,
        moment_id   INTEGER REFERENCES moments(rowid) ON DELETE SET NULL
    );
    """

@Test func migrationSlotTakesAnExtraStep() throws {
    let database = try TempDatabase()
    try database.open().insert(makeMoment("kept across the upgrade"))
    let key = try #require(try database.keyStore.readKey())
    let connection = try Database(url: database.url, key: key)
    #expect(try Schema.version(of: connection) == 1)

    try Schema.migrate(connection, steps: Schema.migrations + [testOnlyVersion2])

    #expect(try Schema.version(of: connection) == 2)
    try connection.execute("INSERT INTO frames_test (captured_at, moment_id) VALUES (1, 1)")
    let moments = try connection.prepare("SELECT count(*) FROM moments")
    #expect(try moments.step() && moments.int(at: 0) == 1)
}

@Test func newerFileThanThisBuildIsRefused() throws {
    let database = try TempDatabase()
    _ = try database.open()
    let key = try #require(try database.keyStore.readKey())
    let connection = try Database(url: database.url, key: key)
    try Schema.migrate(connection, steps: Schema.migrations + [testOnlyVersion2])

    #expect(throws: StorageError.unknownSchemaVersion(2)) {
        try Schema.migrate(connection)
    }
}
