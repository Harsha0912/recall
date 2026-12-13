import Foundation
import RecallDrive
@testable import RecallKit
import RecallStorage
import Testing

private struct SyncFixture {
    let archive: ArchiveFixture
    let database: RecallDatabase
    let path: String
    let url: URL
    let contents: Data
    let listing: String
    let account = #"{"user":{"permissionId":"a"}}"#

    init(age: TimeInterval = 48 * 3600) throws {
        let fixture = try ArchiveFixture()
        archive = fixture
        database = try RecallDatabase.open(
            in: fixture.media.dataDirectory,
            keyStore: InMemoryKeyStore()
        )
        path = try fixture.write("recording")
        url = try fixture.media.url(for: path)
        contents = try Data(contentsOf: url)
        let end = Date().addingTimeInterval(-age)
        try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: end.addingTimeInterval(-10),
                endedAt: end,
                bytes: contents.count,
                width: 2,
                height: 2
            )
        )
        listing = #"{"files":[\#(try fixture.metadata(path, id: "b"))]}"#
    }

    func sync(
        _ transport: ScriptedDrive,
        accountID: String = "a",
        cache: DriveVerificationCache? = nil
    ) -> DriveSync {
        let store = archive.store
        return DriveSync(
            drive: DriveClient(transport: transport, accessToken: { "t" }),
            database: database,
            mediaFiles: LazyMediaFiles { store },
            accountID: accountID,
            verificationCache: cache
        )
    }

    func transport(download: Data? = nil) -> ScriptedDrive {
        ScriptedDrive(
            [(200, nil, account), (200, nil, listing), (200, nil, "download")],
            download: download
        )
    }
}

@Test func driveSyncRequiresVerifiedReadbackAndRestoresAfterRestart() async throws {
    let fixture = try SyncFixture()
    let transport = fixture.transport(download: fixture.contents)
    let report = try await fixture.sync(transport).run(freeSpace: true)
    #expect(report.freedBytes == Int64(fixture.contents.count))
    #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
    #expect(try fixture.database.video.segments(from: .distantPast, to: .distantFuture).count == 1)
    let directory = fixture.archive.media.dataDirectory
    let settings = DriveSettings(accountID: "a")
    #expect(DriveSync.hasReceipt(for: fixture.path, settings: settings, directory: directory))
    #expect(
        !DriveSync.hasReceipt(
            for: fixture.path,
            settings: DriveSettings(accountID: "other"),
            directory: directory
        )
    )
    let retry = fixture.transport()
    let repeated = try await fixture.sync(retry).run(freeSpace: true)
    #expect(repeated.alreadyThere == [fixture.path])
    #expect(repeated.freedBytes == 0)
    #expect(retry.calls == ["GET", "GET"])

    let wrong = ScriptedDrive([(200, nil, fixture.account), (200, nil, "damaged")])
    await #expect(throws: DriveError.uploadMismatch(name: fixture.path)) {
        try await fixture.sync(wrong).restore(fixture.path)
    }
    #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
    let restore = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, "download"), (200, nil, fixture.account)],
        download: fixture.contents
    )
    let count = try await fixture.sync(restore).restoreAll()
    #expect(count == 1)
    #expect(try fixture.archive.store.read(fixture.path) == Data("recording".utf8))
    #expect(!DriveSync.hasReceipt(for: fixture.path, settings: settings, directory: directory))
    let untouched = try await fixture.sync(restore).restoreAll()
    #expect(untouched == 0)
}

@Test(arguments: [false, true])
func driveSyncRestoreAllRejectsAReplacedLocalRecordingBeforeDisconnect(truncated: Bool) async throws
{
    let fixture = try SyncFixture()
    let offload = fixture.transport(download: fixture.contents)
    let report = try await fixture.sync(offload).run(freeSpace: true)
    try #require(report.freedBytes == Int64(fixture.contents.count))
    let restore = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, "download")],
        download: fixture.contents
    )
    try await fixture.sync(restore).restore(fixture.path)
    let replacement = try fixture.archive.write("different")
    let bytes = try Data(contentsOf: fixture.archive.media.url(for: replacement))
    try #require(bytes.count == fixture.contents.count)
    let damaged = truncated ? Data(fixture.contents.dropLast()) : bytes
    try damaged.write(to: fixture.url)
    let retry = fixture.transport()
    await #expect(throws: DriveError.uploadMismatch(name: fixture.path)) {
        try await fixture.sync(retry).restoreAll()
    }
    #expect(try Data(contentsOf: fixture.url) == damaged)
    #expect(retry.calls == ["GET"])
}

@Test func driveSyncRestoreAllRejectsAnUnreadableRestoredRecording() async throws {
    let fixture = try SyncFixture()
    let offload = fixture.transport(download: fixture.contents)
    let report = try await fixture.sync(offload).run(freeSpace: true)
    try #require(report.freedBytes == Int64(fixture.contents.count))
    try fixture.contents.write(to: fixture.url)
    let wrongKey = try EncryptedFileStore(
        dataDirectory: fixture.archive.media.dataDirectory,
        key: DatabaseKey.random()
    )
    let sync = DriveSync(
        drive: DriveClient(transport: fixture.transport(), accessToken: { "t" }),
        database: fixture.database,
        mediaFiles: LazyMediaFiles { wrongKey },
        accountID: "a"
    )
    await #expect(throws: EncryptedFileError.damaged) {
        try await sync.restoreAll()
    }
    #expect(try fixture.archive.store.read(fixture.path) == Data("recording".utf8))
}

@Test func driveSyncRestoreAllLeavesLocalOnlyRecordingsAlone() async throws {
    let fixture = try SyncFixture()
    let directory = fixture.archive.media.dataDirectory
    let transport = fixture.transport()
    let restored = try await fixture.sync(transport).restoreAll()
    #expect(restored == 0)
    #expect(transport.calls == ["GET"])
    #expect(try fixture.archive.store.read(fixture.path) == Data("recording".utf8))
    let receipts = directory.appendingPathComponent("drive-receipts")
    #expect(!FileManager.default.fileExists(atPath: receipts.path))
}

@Test func driveSyncKeepsRecentAndNonOptedInRecordings() async throws {
    for age: TimeInterval in [30, 3600, 48 * 3600] {
        let fixture = try SyncFixture(age: age)
        let transport = fixture.transport(download: fixture.contents)
        let report = try await fixture.sync(transport).run(freeSpace: age < 24 * 3600)
        #expect(report.errors.isEmpty)
        #expect(report.freedBytes == 0)
        #expect(try Data(contentsOf: fixture.url) == fixture.contents)
        #expect(transport.calls == (age < 60 ? [] : ["GET", "GET"]))
    }
}

@Test func driveSyncKeepsLocalBytesOnMismatchOfflineOrAccountChange() async throws {
    let fixture = try SyncFixture()
    var changed = fixture.contents
    changed[0] ^= 1
    let mismatch = try await fixture.sync(fixture.transport(download: changed)).run(freeSpace: true)
    #expect(mismatch.errors.count == 1)
    #expect(mismatch.freedBytes == 0)
    let incomplete = ScriptedDrive([
        (200, nil, fixture.account),
        (200, nil, #"{"files":[{"name":"\#(fixture.path)","id":"b"}]}"#),
    ])
    let unverified = try await fixture.sync(incomplete).run(freeSpace: true)
    #expect(unverified.errors.count == 1)
    #expect(incomplete.calls == ["GET", "GET"])
    await #expect(throws: DriveError.http(status: 503)) {
        try await fixture.sync(ScriptedDrive([(503, nil, "")])).run(freeSpace: true)
    }
    await #expect(throws: DriveError.signedOut) {
        try await fixture.sync(fixture.transport(), accountID: "other").run(freeSpace: true)
    }
    #expect(try Data(contentsOf: fixture.url) == fixture.contents)
}

@Test func driveSyncOnlyUploadsFinalizedRowsAndLeavesPendingAudioLocal() async throws {
    let fixture = try SyncFixture(age: 30)
    let end = Date().addingTimeInterval(-48 * 3600)
    let start = end.addingTimeInterval(-10)
    let file = try fixture.archive.store.write(
        Data("audio".utf8),
        kind: .audio,
        startedAt: start,
        fileExtension: "m4a"
    )
    let bytes = try Data(contentsOf: fixture.archive.media.url(for: file))
    let segment = try fixture.database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: file,
            startedAt: start,
            endedAt: end,
            bytes: bytes.count
        )
    )
    let transport = ScriptedDrive([
        (200, nil, fixture.account),
        (200, nil, #"{"files":[]}"#),
        (200, "https://www.googleapis.com/upload/drive/v3/files?upload_id=1", ""),
        (200, nil, try fixture.archive.metadata(file, id: "audio")),
    ])
    let pending = try await fixture.sync(transport).run(freeSpace: true)
    #expect(pending.uploaded.isEmpty)
    #expect(transport.calls.isEmpty)
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: segment.id,
            stream: .mic,
            startedAt: start,
            endedAt: end,
            text: "test"
        )
    )
    let saved = try await fixture.sync(transport).run()
    #expect(saved.uploaded == [file])
    #expect(saved.freedBytes == 0)
    #expect(try fixture.archive.store.read(file) == Data("audio".utf8))
}

@Test func driveSyncCancellationDuringReadbackPreservesTheLocalRecording() async throws {
    let fixture = try SyncFixture()
    let transport = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, fixture.listing), (200, nil, "download")],
        download: fixture.contents,
        cancelOnDownload: true
    )
    let sync = fixture.sync(transport)
    let task = Task { try await sync.run(freeSpace: true) }
    await #expect(throws: CancellationError.self) {
        try await task.value
    }
    #expect(try Data(contentsOf: fixture.url) == fixture.contents)
}

@Test func driveSyncRestoreDoesNotClaimSuccessForMissingFilesWithoutReceipts() async throws {
    let fixture = try SyncFixture()
    let end = Date()
    let file = fixture.archive.media.newRelativePath(kind: .video, date: end, fileExtension: "mp4")
    try fixture.database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: file,
            startedAt: end.addingTimeInterval(-10),
            endedAt: end,
            bytes: 12,
            width: 2,
            height: 2
        )
    )
    let transport = fixture.transport()
    await #expect(throws: CocoaError.self) {
        try await fixture.sync(transport).restoreAll()
    }
    #expect(transport.calls == ["GET"])
}

@Test func driveReceiptsPreventReplacementOfAMissingMediaKey() throws {
    let fixture = try ArchiveFixture()
    let directory = fixture.media.dataDirectory
    let receipts = directory.appendingPathComponent("drive-receipts")
    try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)
    let keys = InMemoryKeyStore()
    #expect(throws: EncryptedFileError.self) {
        try EncryptedFileStore.open(in: directory, keyStore: keys)
    }
    #expect(try keys.readKey(named: .media) == nil)
}

@Test func driveSyncReusesOnlyUnchangedFilesForTheSameAccountAndRemote() async throws {
    let fixture = try SyncFixture()
    let cache = DriveVerificationCache()
    let first = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(first.alreadyThere == [fixture.path])
    #expect(cache.reusedCount == 0)
    let second = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(second == first)
    #expect(cache.reusedCount == 1)

    let other = #"{"user":{"permissionId":"other"}}"#
    let changedAccount = ScriptedDrive([(200, nil, other), (200, nil, fixture.listing)])
    let sameFile = try await fixture.sync(changedAccount, accountID: "other", cache: cache).run()
    #expect(sameFile == first)
    #expect(cache.reusedCount == 0)

    let metadata = try fixture.archive.metadata(fixture.path, id: "new")
    let changedID = ScriptedDrive([(200, nil, other), (200, nil, #"{"files":[\#(metadata)]}"#)])
    let replaced = try await fixture.sync(changedID, accountID: "other", cache: cache).run()
    #expect(replaced == first)
    #expect(cache.reusedCount == 0)

    let md5 = try DriveClient.md5(of: fixture.url)
    let damaged = metadata.replacingOccurrences(of: md5, with: "bad")
    let changedBytes = ScriptedDrive([(200, nil, other), (200, nil, #"{"files":[\#(damaged)]}"#)])
    let mismatch = try await fixture.sync(changedBytes, accountID: "other", cache: cache).run()
    #expect(mismatch.errors.count == 1)
    #expect(mismatch.alreadyThere.isEmpty)
    #expect(cache.reusedCount == 0)
}

@Test func driveSyncDetectsSameLengthEditsEvenWithRestoredModificationDate() async throws {
    let fixture = try SyncFixture()
    let cache = DriveVerificationCache()
    let original = Date(timeIntervalSince1970: 1_700_000_000)
    let manager = FileManager.default
    try manager.setAttributes([.modificationDate: original], ofItemAtPath: fixture.url.path)
    _ = try await fixture.sync(fixture.transport(), cache: cache).run()
    let handle = try FileHandle(forWritingTo: fixture.url)
    try handle.write(contentsOf: Data([fixture.contents[0] ^ 1]))
    try handle.close()
    try manager.setAttributes([.modificationDate: original], ofItemAtPath: fixture.url.path)
    let edited = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(edited.errors.count == 1)
    #expect(edited.alreadyThere.isEmpty)
    #expect(cache.reusedCount == 0)
}

@Test func driveSyncBypassesCacheForOffloadAndAfterRestore() async throws {
    let fixture = try SyncFixture()
    let cache = DriveVerificationCache()
    _ = try await fixture.sync(fixture.transport(), cache: cache).run()
    let offload = fixture.transport(download: fixture.contents)
    let report = try await fixture.sync(offload, cache: cache).run(freeSpace: true)
    #expect(report.freedBytes == Int64(fixture.contents.count))
    #expect(cache.reusedCount == 0)
    #expect(offload.calls == ["GET", "GET", "GET"])
    let restore = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, "download")],
        download: fixture.contents
    )
    try await fixture.sync(restore, cache: cache).restore(fixture.path)
    let restored = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(restored.alreadyThere == [fixture.path])
    #expect(cache.reusedCount == 0)
}

@Test func driveSyncRejectsHardLinksEvenWhenTheRecordingWasVerified() async throws {
    let fixture = try SyncFixture()
    let cache = DriveVerificationCache()
    let first = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(first.alreadyThere == [fixture.path])
    let link = fixture.archive.media.dataDirectory.appendingPathComponent("link")
    try FileManager.default.linkItem(at: fixture.url, to: link)
    let linked = try await fixture.sync(fixture.transport(), cache: cache).run()
    #expect(linked.alreadyThere.isEmpty)
    #expect(linked.errors.count == 1)
    #expect(cache.reusedCount == 0)
}

@Test(arguments: [false, true])
func restoreAllKeepsGoingAfterOneDamagedRecordingAndStillBlocksDisconnect(
    malformedReceipt: Bool
) async throws {
    let fixture = try SyncFixture()
    let second = try fixture.archive.write("second video")
    let secondURL = try fixture.archive.media.url(for: second)
    try fixture.contents.write(to: secondURL)
    let end = Date().addingTimeInterval(-36 * 3600)
    try fixture.database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: second,
            startedAt: end.addingTimeInterval(-10),
            endedAt: end,
            bytes: fixture.contents.count,
            width: 2,
            height: 2
        )
    )
    let firstCopy = try fixture.archive.metadata(fixture.path, id: "first")
    let secondCopy = try fixture.archive.metadata(second, id: "second")
    let listing = #"{"files":[\#(firstCopy),\#(secondCopy)]}"#
    let offload = ScriptedDrive(
        [
            (200, nil, fixture.account), (200, nil, listing),
            (200, nil, "download"), (200, nil, "download"),
        ],
        download: fixture.contents
    )
    let report = try await fixture.sync(offload).run(freeSpace: true)
    try #require(report.freedBytes == Int64(2 * fixture.contents.count))
    let damaged = malformedReceipt ? fixture.contents : Data(fixture.contents.dropLast())
    if malformedReceipt {
        let folder = fixture.archive.media.dataDirectory.appendingPathComponent("drive-receipts")
        let receipts = try FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil
        )
        let first = try #require(
            try receipts.first {
                let record =
                    try JSONSerialization.jsonObject(with: Data(contentsOf: $0)) as? [String: Any]
                return record?["id"] as? String == "first"
            }
        )
        try Data("{".utf8).write(to: first)
    }
    try damaged.write(to: fixture.url)
    let restore = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, "download")],
        download: fixture.contents
    )
    await #expect(throws: DriveError.uploadMismatch(name: fixture.path)) {
        try await fixture.sync(restore).restoreAll()
    }
    #expect(try Data(contentsOf: fixture.url) == damaged)
    #expect(try Data(contentsOf: secondURL) == fixture.contents)
}

@Test func startupPreservesTheIndexForADamagedRestoredRecording() async throws {
    let fixture = try SyncFixture()
    let directory = fixture.archive.media.dataDirectory
    let store = fixture.archive.store
    let files = LazyMediaFiles { store }
    var settings = DriveSettings(accountID: "a")
    try settings.save(in: directory)
    let report = try await fixture.sync(fixture.transport(download: fixture.contents))
        .run(freeSpace: true)
    #expect(report.freedBytes == Int64(fixture.contents.count))
    let remote = ScriptedDrive(
        [(200, nil, fixture.account), (200, nil, "download"), (200, nil, fixture.account)],
        download: fixture.contents
    )
    try await fixture.sync(remote).restore(fixture.path)
    let partial = Data(fixture.contents.prefix(10))
    try partial.write(to: fixture.url, options: .atomic)

    func checkPreserved() throws {
        let result = try CaptureContext.sweepOnStartup(
            database: fixture.database,
            directory: directory,
            mediaFiles: files
        )
        #expect(result.lost == 0)
        let rows = try fixture.database.video.segments(from: .distantPast, to: .distantFuture)
        #expect(rows.map(\.file) == [fixture.path])
        #expect(try Data(contentsOf: fixture.url) == partial)
    }

    try checkPreserved()
    settings.paused = true
    try settings.save(in: directory)
    try checkPreserved()
    try DriveSettings.holdCleanup(in: directory)
    try DriveSettings.remove(in: directory)
    try checkPreserved()
    try DriveSettings.resumeCleanup(in: directory)
    try Data("invalid".utf8).write(to: directory.appendingPathComponent("drive-sync.json"))
    try checkPreserved()
    try DriveSettings.remove(in: directory)
    let result = try CaptureContext.sweepOnStartup(
        database: fixture.database,
        directory: directory,
        mediaFiles: files
    )
    #expect(result.lost == 1)
    #expect(!FileManager.default.fileExists(atPath: fixture.url.path))
}
