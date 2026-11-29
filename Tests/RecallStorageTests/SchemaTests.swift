import Foundation
import Testing

@testable import RecallStorage

/// A made-up next version, shaped like the planned `frames` table, used only
/// to prove that a new step upgrades a file that is already up to date.
private let testOnlyNextStep = """
    CREATE TABLE frames_test (
        id          INTEGER PRIMARY KEY,
        captured_at REAL NOT NULL,
        moment_id   INTEGER REFERENCES moments(rowid) ON DELETE SET NULL
    );
    """

/// A connection to a fresh file that has been migrated to `version`, with one
/// moment written by hand, the way an older Recall would have left it.
private func fileAtVersion(_ version: Int) throws -> (TempDatabase, Database) {
    let database = try TempDatabase()
    let key = try database.keyStore.loadOrCreateKey()
    let connection = try Database(url: database.url, key: key)
    try Schema.migrate(connection, steps: Array(Schema.migrations.prefix(version)))
    try connection.execute(
        """
        INSERT INTO moments (id, timestamp, app_name, bundle_id, window_title, text, source)
        VALUES ('6F9619FF-8B86-D011-B42D-00C04FC964FF', 1000, 'Notes', 'com.apple.Notes',
                'Old', 'written by version one', 'accessibility')
        """
    )
    return (database, connection)
}

@Test func versionOneFileUpgradesToTheLatestVersionAndKeepsItsMoments() throws {
    let (database, connection) = try fileAtVersion(1)
    #expect(try Schema.version(of: connection) == 1)

    let store = try database.open()

    #expect(try Schema.version(of: connection) == Schema.latestVersion)
    let hit = try #require(try store.search("version").first)
    #expect(hit.moment.text == "written by version one")
    #expect(hit.moment.updatedAt == nil)
}

@Test func versionTwoFileUpgradesToVersionThreeInPlace() throws {
    let (database, connection) = try fileAtVersion(2)
    #expect(try Schema.version(of: connection) == 2)

    let upgraded = try database.openDatabase()

    #expect(try upgraded.schemaVersion() == Schema.latestVersion)
    #expect(try upgraded.moments.search("version").first?.moment.text == "written by version one")
    let segment = try upgraded.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: "media/video/x.mov.enc",
            startedAt: Date(timeIntervalSince1970: 0),
            endedAt: Date(timeIntervalSince1970: 300),
            bytes: 10,
            width: 4,
            height: 3
        )
    )
    let rowID = try #require(
        try upgraded.moments.rowID(atOrBefore: Date(timeIntervalSince1970: 2_000))
    )
    let frame = try upgraded.video.insertFrame(
        FrameRecord(
            capturedAt: Date(timeIntervalSince1970: 1_000),
            displayID: 1,
            videoSegmentID: try #require(segment.id),
            offsetMilliseconds: 0,
            momentRowID: rowID
        )
    )
    #expect(try upgraded.video.frames(forMomentRowID: rowID) == [frame])
}

@Test func foreignKeysAreOn() throws {
    let database = try TempDatabase().openDatabase()
    let orphan = FrameRecord(
        capturedAt: Date(),
        displayID: 1,
        videoSegmentID: 999,
        offsetMilliseconds: 0
    )

    #expect(throws: StorageError.self) { try database.video.insertFrame(orphan) }
}

@Test func migrationSlotTakesAnExtraStep() throws {
    let (_, connection) = try fileAtVersion(Schema.latestVersion)

    try Schema.migrate(connection, steps: Schema.migrations + [testOnlyNextStep])

    #expect(try Schema.version(of: connection) == Schema.latestVersion + 1)
    try connection.execute("INSERT INTO frames_test (captured_at, moment_id) VALUES (1, 1)")
    let moments = try connection.prepare("SELECT count(*) FROM moments")
    #expect(try moments.step() && moments.int(at: 0) == 1)
}

@Test func newerFileThanThisBuildIsRefused() throws {
    let (_, connection) = try fileAtVersion(Schema.latestVersion)
    try Schema.migrate(connection, steps: Schema.migrations + [testOnlyNextStep])

    #expect(throws: StorageError.unknownSchemaVersion(Schema.latestVersion + 1)) {
        try Schema.migrate(connection)
    }
}
