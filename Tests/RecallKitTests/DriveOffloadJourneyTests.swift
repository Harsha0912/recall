import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallDrive
@testable import RecallKit

private struct Journey {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-drive-journey-\(UUID().uuidString)")
    let database: RecallDatabase
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let bytes = "an old screen recording"
    let file: String

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let start = now.addingTimeInterval(-120 * 24 * 60 * 60)
        let media = MediaFolder(dataDirectory: folder)
        file = media.newRelativePath(kind: .video, date: start, fileExtension: "mov")
        let url = try media.url(for: file)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(bytes.utf8).write(to: url)
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: start,
                endedAt: start.addingTimeInterval(60),
                bytes: bytes.utf8.count,
                width: 2,
                height: 2
            )
        )
        try database.moments.insert(
            Moment(
                timestamp: start,
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Plan",
                text: "quarterly offsite plan",
                source: .accessibility
            )
        )
    }

    var media: MediaFolder { MediaFolder(dataDirectory: folder) }

    var job: RetentionJob {
        RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(videoDays: 90, audioDays: 90)
        )
    }

    var isOnThisMac: Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(file).path)
    }

    func isListed() throws -> Bool {
        try database.video.segments(from: .distantPast, to: now).count == 1
    }

    func driveCopy() throws -> String {
        let md5 = try DriveClient.md5(of: try media.url(for: file))
        let size = bytes.utf8.count
        return #"{"id":"f1","name":"\#(file)","size":"\#(size)","md5Checksum":"\#(md5)"}"#
    }

    func offload() async throws -> ArchiveReport {
        let copy = try driveCopy()
        let drive = ScriptedDrive([
            (200, nil, #"{"files":[]}"#),
            (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
            (200, nil, copy),
            (200, nil, #"{"files":[\#(copy)]}"#),
        ])
        let archiver = MediaArchiver(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            mediaFolder: media
        )
        return try await archiver.offload(job, now: now).archive
    }

    func restorer(copy: String) -> MediaRestorer {
        let drive = ScriptedDrive([(200, nil, #"{"files":[\#(copy)]}"#), (200, nil, bytes)])
        return MediaRestorer(
            drive: DriveClient(transport: drive, accessToken: { "t" }),
            mediaFolder: media
        )
    }
}

@Test func aFourMonthOldRecordingGoesToDriveStaysSearchableAndComesBack() async throws {
    let journey = try Journey()
    let copy = try journey.driveCopy()

    #expect(try await journey.offload().offloaded == [journey.file])
    #expect(!journey.isOnThisMac)
    #expect(try journey.isListed())
    #expect(try journey.database.moments.search("offsite").count == 1)

    #expect(try await journey.restorer(copy: copy).restore(journey.file))
    let url = try journey.media.url(for: journey.file)
    #expect(try Data(contentsOf: url) == Data(journey.bytes.utf8))
    #expect(try journey.isListed())
}

@Test func deletingAnOffloadedRecordingWhileItIsRestoredWins() async throws {
    let journey = try Journey()
    let copy = try journey.driveCopy()
    _ = try await journey.offload()
    let restorer = journey.restorer(copy: copy)
    let offloaded = OffloadedMedia(mediaFolder: journey.media) { file in
        _ = try journey.database.video.deleteSegments(endedBefore: journey.now)
        _ = try await restorer.restore(file)
    }

    await #expect(throws: CocoaError.self) {
        try await offloaded.ensure(journey.file) { try journey.isListed() }
    }
    #expect(!journey.isOnThisMac)
}
