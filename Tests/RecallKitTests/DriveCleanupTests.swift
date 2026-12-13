import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test(arguments: [false, true])
func driveCleanupExpiresTextAndBackupsWithoutTouchingMedia(paused: Bool) throws {
    let fixture = try ArchiveFixture()
    let folder = fixture.media.dataDirectory
    let manager = FileManager.default
    defer { try? manager.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    var settings = DriveSettings(accountID: "synthetic-account", freeSpace: true)
    settings.paused = paused
    try settings.save(in: folder)

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let old = now.addingTimeInterval(-10 * 86_400)
    let end = old.addingTimeInterval(10)
    let audio = try fixture.store.write(
        Data([1]),
        kind: .audio,
        startedAt: old,
        fileExtension: "m4a"
    )
    let segment = try database.audioSegments.insert(
        AudioSegment(stream: .mic, file: audio, startedAt: old, endedAt: end, bytes: 1)
    )
    let video = try fixture.write("synthetic video")
    try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: video,
            startedAt: old,
            endedAt: end,
            bytes: 15,
            width: 2,
            height: 2
        )
    )
    let orphan = try fixture.media.url(for: fixture.write("unindexed video"))
    try manager.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-2 * MediaSweep.minimumAge)],
        ofItemAtPath: orphan.path
    )
    for date in [old, now] {
        try database.moments.insert(
            Moment(
                timestamp: date,
                appName: "Notes",
                bundleID: "test.notes",
                windowTitle: "Note",
                text: "synthetic text",
                source: .accessibility
            )
        )
    }
    try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: segment.id,
            stream: .mic,
            startedAt: old,
            endedAt: end,
            speaker: "SpeakerOne",
            text: "synthetic transcript"
        )
    )
    for date in [old, now] {
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: date,
                endedAt: date.addingTimeInterval(10),
                text: date == old ? "obsolete" : "current"
            )
        )
    }
    let expired = folder.appendingPathComponent("recall.db-backup-20270107-080000")
    let recent = folder.appendingPathComponent("recall.db-backup-20270113-080000")
    try Data([1]).write(to: expired)
    try Data([2]).write(to: recent)

    let job = RetentionJob(
        database: database,
        mediaFolder: fixture.media,
        policy: RetentionPolicy(
            videoDays: 1,
            audioDays: 1,
            textDays: 1,
            budgetBytes: 1,
            deletesOldTextWhenFull: true
        )
    )
    #expect(throws: DriveRetentionError.enabled) { try job.run(now: now) }
    let report = try job.runNonMediaCleanup(now: now)
    #expect(report.textRecords == 3)
    #expect(try database.moments.count() == 1)
    #expect(try database.transcripts.search("synthetic").isEmpty)
    #expect(try database.transcripts.search("SpeakerOne").isEmpty)
    #expect(try database.transcripts.search("obsolete").isEmpty)
    #expect(try database.transcripts.search("current").count == 1)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(try database.audioSegments.transcribedSegments(endedBy: now).map(\.file) == [audio])
    #expect(try job.runNonMediaCleanup(now: now).textRecords == 0)
    #expect(report.backups == [expired.lastPathComponent])
    #expect(!manager.fileExists(atPath: expired.path))
    #expect(manager.fileExists(atPath: recent.path))
    #expect(report.budget == nil)
    #expect(report.fileErrors.isEmpty)
    #expect(report.filesDeleted == 0)
    #expect(report.sweptFiles == 0)
    #expect(manager.fileExists(atPath: orphan.path))
    #expect(try manager.fileExists(atPath: fixture.media.url(for: audio).path))
    #expect(try manager.fileExists(atPath: fixture.media.url(for: video).path))
    #expect(try database.audioSegments.segments(from: old, to: now).map(\.file) == [audio])
    #expect(try database.video.segments(from: old, to: now).map(\.file) == [video])
}

@Test func aCleanupHoldBlocksMediaRetentionAfterDisconnectUntilResumed() throws {
    let fixture = try ArchiveFixture()
    let folder = fixture.media.dataDirectory
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let job = RetentionJob(
        database: database,
        mediaFolder: fixture.media,
        policy: RetentionPolicy(videoDays: 1, audioDays: 1)
    )
    try DriveSettings.holdCleanup(in: folder)
    #expect(throws: DriveRetentionError.enabled) { try job.run() }
    #expect(try job.run(dryRun: true).dryRun)
    #expect(try job.runNonMediaCleanup().textRecords == 0)
    try DriveSettings.resumeCleanup(in: folder)
    #expect(try job.run().fileErrors.isEmpty)
}
