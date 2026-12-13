import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

struct DriveSettingsTests {
    @Test func driveRequiresOptInAndStoresOnlyAnAccountFingerprint() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString
        )
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        #expect(try DriveSettings.load(in: folder) == nil)
        let id = "synthetic-account"
        try DriveSettings(accountID: id).save(in: folder)
        let settings = try #require(try DriveSettings.load(in: folder))
        #expect(!settings.freeSpace)
        #expect(!settings.paused)
        #expect(settings.matches(id))
        #expect(!settings.matches("another-account"))
        #expect(!settings.matches(""))
        let json = try String(
            contentsOf: folder.appendingPathComponent("drive-sync.json"),
            encoding: .utf8
        )
        #expect(!json.contains(id))
        try DriveSettings.remove(in: folder)
        #expect(try DriveSettings.load(in: folder) == nil)
    }

    @Test func retentionProtectsLocalMediaUntilDriveSettingsAreRemoved() throws {
        let fixture = try ArchiveFixture()
        let folder = fixture.media.dataDirectory
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let path = try fixture.write("synthetic video")
        let url = try fixture.media.url(for: path)
        let bytes = try Data(contentsOf: url)
        let now = Date()
        try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: now.addingTimeInterval(-10),
                endedAt: now,
                bytes: bytes.count,
                width: 2,
                height: 2
            )
        )
        let job = RetentionJob(
            database: database,
            mediaFolder: fixture.media,
            policy: RetentionPolicy(videoDays: 1, audioDays: 1)
        )
        let later = now.addingTimeInterval(2 * 86400)
        var settings = DriveSettings(accountID: "synthetic-account", freeSpace: true)
        for paused in [false, true] {
            settings.paused = paused
            try settings.save(in: folder)
            #expect(try job.run(now: later, dryRun: true).videoSegments.map(\.file) == [path])
            #expect(throws: DriveRetentionError.enabled) { try job.run(now: later) }
            #expect(try Data(contentsOf: url) == bytes)
        }

        try Data("{".utf8).write(to: folder.appendingPathComponent("drive-sync.json"))
        #expect(throws: DecodingError.self) { try job.run(now: later) }
        #expect(try Data(contentsOf: url) == bytes)
        try DriveSettings.remove(in: folder)
        #expect(try job.run(now: later).videoSegments.map(\.file) == [path])
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}
