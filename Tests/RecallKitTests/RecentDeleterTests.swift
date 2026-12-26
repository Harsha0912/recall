import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
@testable import RecallStorage
import RecallTestSupport
import Testing

@Test(arguments: [(0, ""), (1, "1 pin, "), (2, "2 pins, ")])
func deletionReportsOnlyPinsInTheSelectedRange(count: Int, wording: String) throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    try database.pins.insert(Pin(time: start - 1, app: "Notes", title: "Before"))
    try database.pins.insert(Pin(time: start + 2, app: "Notes", title: "End"))
    for offset in 0..<count {
        try database.pins.insert(Pin(time: start + Double(offset), app: "Notes", title: "Inside"))
    }

    let deleter = RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    let report = try deleter.delete(from: start, to: start + 2)

    #expect(report.records.pins == count)
    #expect(try database.pins.newest().map(\.title) == ["End", "Before"])
    #expect(
        report.summary
            == "Deleted 0 screen moments, \(wording)0 transcript segments, 0 audio records, "
            + "0 video records and 0 frames. Copies shared outside Recall are unaffected."
    )
}

@Test func deletingTheLastMinutesRemovesRowsFilesVectorsAndSearch() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-delete-tests-\(UUID().uuidString)")
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let files = try EncryptedFileStore(
        dataDirectory: folder,
        key: DatabaseKey.random(),
        playbackFolder: folder.appendingPathComponent("playback")
    )
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let twoMinutesAgo = now.addingTimeInterval(-120)
    let anHourAgo = now.addingTimeInterval(-3_600)

    try database.moments.insert(
        Moment(
            timestamp: twoMinutesAgo,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Plan",
            text: "surprise party plan",
            source: .accessibility
        )
    )
    try database.moments.insert(
        Moment(
            timestamp: anHourAgo,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Old",
            text: "older party notes",
            source: .accessibility
        )
    )
    let audioPath = try files.write(
        Data("audio bytes".utf8),
        kind: .audio,
        startedAt: twoMinutesAgo,
        fileExtension: "m4a"
    )
    let audio = try database.audioSegments.insert(
        AudioSegment(
            stream: .mic,
            file: audioPath,
            startedAt: twoMinutesAgo,
            endedAt: twoMinutesAgo.addingTimeInterval(30),
            bytes: 11
        )
    )
    try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: audio.id,
            stream: .mic,
            startedAt: twoMinutesAgo,
            endedAt: twoMinutesAgo.addingTimeInterval(3),
            speaker: "me",
            text: "the surprise is on friday"
        )
    )
    let videoStart = now.addingTimeInterval(-400)
    let videoPath = try files.write(
        Data("video bytes".utf8),
        kind: .video,
        startedAt: videoStart,
        fileExtension: "mov"
    )
    let video = try database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: videoPath,
            startedAt: videoStart,
            endedAt: now,
            bytes: 11,
            width: 2,
            height: 2
        )
    )
    try database.video.insertFrame(
        FrameRecord(
            capturedAt: videoStart,
            displayID: 1,
            videoSegmentID: try #require(video.id),
            offsetMilliseconds: 0
        )
    )

    let engine = HashingEmbeddingEngine()
    try await EmbeddingIndexer(database: database, engine: engine, battery: .never)
        .indexAll(now: { now.addingTimeInterval(3_600) })
    let vectorsBefore = try database.embeddings.vectorCount()
    #expect(vectorsBefore >= 3)

    let report = try RecentDeleter(database: database, mediaFolder: files.folder)
        .deleteLast(minutes: 5, now: now)

    #expect(report.records.moments == 1)
    #expect(report.records.transcriptSegments == 1)
    #expect(report.records.frames == 1)
    #expect(report.filesDeleted == 2)
    #expect(!report.summary.contains("Google Drive"))
    #expect(!report.summary.contains("full backup"))
    #expect(report.summary.contains("Copies shared outside Recall are unaffected."))
    #expect(report.fileErrors.isEmpty)
    #expect(try database.moments.search("surprise").isEmpty)
    #expect(try database.transcripts.search("surprise").isEmpty)
    #expect(try database.moments.search("older").count == 1)
    #expect(!FileManager.default.fileExists(atPath: try files.folder.url(for: audioPath).path))
    #expect(!FileManager.default.fileExists(atPath: try files.folder.url(for: videoPath).path))
    #expect(try database.video.frameCount() == 0)
    let counts = try database.embeddings.counts(model: engine.modelID)
    #expect(counts.indexedMoments == 1)
    #expect(counts.indexedTranscripts == 0)
    #expect(try database.embeddings.vectorCount() < vectorsBefore)
    let service = SearchService(database: database, engine: engine)
    let found = try await service.search(SearchRequest(query: "surprise friday", mode: .meaning))
    #expect(found.items.allSatisfy { $0.snippet.contains("older") })
}

@Test func deletingRecentMediaPreservesAFolderThatReplacedAFile() throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let media = MediaFolder(dataDirectory: folder)
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let path = media.newRelativePath(kind: .audio, date: start, fileExtension: "m4a")
    try database.audioSegments.insert(
        AudioSegment(stream: .mic, file: path, startedAt: start, endedAt: start + 5, bytes: 1)
    )
    let replacement = try media.url(for: path)
    try manager.createDirectory(at: replacement, withIntermediateDirectories: true)
    let sentinel = replacement.appendingPathComponent("keep")
    try Data([42]).write(to: sentinel)

    let report = try RecentDeleter(database: database, mediaFolder: media)
        .delete(from: start - 1, to: start + 10)

    #expect(report.records.audioSegments.map(\.file) == [path])
    #expect(report.hasFailures)
    #expect(report.fileErrors.contains { $0.contains(path) })
    #expect(report.filesDeleted == 0)
    #expect(try Data(contentsOf: sentinel) == Data([42]))
}

@Test(arguments: [
    ("5m", 5), ("15m", 15), ("60m", 60), ("2h", 120), ("168h", 10_080), ("10080m", 10_080),
    ("1d", 1_440), ("24h", 1_440), ("7d", 10_080),
])
func recentDurationsRead(text: String, minutes: Int) {
    #expect(RecentDuration.minutes(from: text) == minutes)
}

@Test(
    arguments: [
        "", "5", "0m", "-5m", "5s", "abc", "169h", "10081m", "100000h",
        "999999999999999999h", "\(Int.max)h", "\(Int.max)m", "\(Int.max)0h",
        "8d", "0d", "-1d", "1.5d", "d", "1D", "\(Int.max)d",
        "+5m", "+2h", "+1d", " 5m", "5 m", "١m",
    ]
)
func badRecentDurationsAreRejected(text: String) {
    #expect(RecentDuration.minutes(from: text) == nil)
}

@Test(arguments: [
    (1, "minute"), (5, "5 minutes"), (60, "60 minutes"), (1_440, "day"), (2_880, "2 days"),
    (1_500, "1500 minutes"),
])
func recentDurationPhrases(minutes: Int, phrase: String) {
    #expect(RecentDuration.phrase(minutes: minutes) == phrase)
}

@Test func aDeleteWhosePurgeDidNotFinishSaysSo() {
    let unfinished = DeletionReport(records: DeletedRecords(moments: 3, purged: false))
    #expect(!unfinished.summary.hasPrefix("Deleted"))
    #expect(unfinished.summary.contains("gone from search"))
    #expect(unfinished.summary.contains("finish it later"))
    let finished = DeletionReport(records: DeletedRecords(moments: 3, purged: true))
    #expect(finished.summary.hasPrefix("Deleted 3 screen moments"))
}

@Test func anIncompleteDeleteDoesNotReportMediaFilesAsGone() {
    var report = DeletionReport(records: DeletedRecords(moments: 3, purged: true))
    #expect(!report.hasFailures)
    #expect(report.summary.contains("audio records"))
    #expect(report.summary.contains("video records"))
    report.fileErrors = ["unavailable"]
    #expect(report.hasFailures)
    #expect(!report.summary.contains("audio files"))
    report.fileErrors = []
    report.records.backups = ["older backup"]
    report.records.backupErrors = ["Could not delete a database copy (old backup)"]
    #expect(report.hasFailures)
    #expect(report.summary.contains("Also deleted 1 database copy"))
    #expect(report.summary.contains("old backup"))
    #expect(report.summary.contains("Could not delete a database copy"))
    #expect(report.summary.contains("may still hold"))
    #expect(report.summary.contains("Check the backup files"))
}

@Test func deletingATimeRangeAlsoDeletesTheCopiesFromBeforeAnUpgrade() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-delete-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    try database.moments.insert(
        Moment(
            timestamp: now.addingTimeInterval(-120),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Plan",
            text: "surprise party plan",
            source: .accessibility
        )
    )
    let name = "recall.db-backup-20270113-080000"
    for suffix in ["", "-wal", "-shm"] {
        try Data("old copy".utf8).write(to: folder.appendingPathComponent(name + suffix))
    }

    let report = try RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).deleteLast(minutes: 5, now: now)

    #expect(report.records.moments == 1)
    #expect(report.records.backups == [name])
    #expect(report.records.backupErrors.isEmpty)
    #expect(report.summary.contains("Also deleted 1 database copy from before an upgrade"))
    #expect(!report.summary.contains("still hold"))
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(!left.contains { $0.hasPrefix("recall.db-backup-") })
}

@Test(.enabled(if: geteuid() != 0))
func unreadableBackupDirectoryReportsIncompleteDeletionAndRetries() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let manager = FileManager.default
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    defer {
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? manager.removeItem(at: folder)
    }
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    try database.moments.insert(
        Moment(
            timestamp: time,
            appName: "Notes",
            bundleID: "test.notes",
            windowTitle: "Plan",
            text: "backup marker",
            source: .accessibility
        )
    )
    let name = "recall.db-backup-20270113-080000"
    let copy = folder.appendingPathComponent(name + "-wal")
    try Data("old".utf8).write(to: copy)
    let deleter = RecentDeleter(database: database, mediaFolder: MediaFolder(dataDirectory: folder))
    try manager.setAttributes([.posixPermissions: 0o300], ofItemAtPath: folder.path)
    let report = try deleter.delete(from: time - 30, to: time + 30)
    #expect(report.records.moments == 1)
    #expect(try database.moments.search("marker").isEmpty)
    #expect(report.hasFailures)
    #expect(report.records.backupErrors.count == 1)
    #expect(report.summary.contains("Could not check for database copies"))
    #expect(report.summary.contains("may still hold"))
    #expect(!report.summary.contains(folder.path))
    #expect(manager.fileExists(atPath: copy.path))

    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    let retry = try deleter.delete(from: time - 30, to: time + 30)
    #expect(!retry.hasFailures)
    #expect(retry.records.moments == 0)
    #expect(retry.records.backups == [name])
    #expect(try !database.hasPendingBackupRemoval())
    #expect(!retry.summary.contains("still hold"))
    #expect(!manager.fileExists(atPath: copy.path))
}

@Test func aDeleteThatFindsNoCopiesSaysNothingAboutThem() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-delete-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())

    let report = try RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).deleteLast(minutes: 5)

    #expect(report.records.backups.isEmpty)
    #expect(!report.summary.contains("copy"))
}

@Test func deletingRemovesPlaybackCopiesLeftByEndedProcesses() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let playback = folder.appendingPathComponent("playback")
    try FileManager.default.createDirectory(at: playback, withIntermediateDirectories: true)
    let ended = playback.appendingPathComponent("\(pid_t.max)_\(UUID().uuidString).mp4")
    let running = playback.appendingPathComponent("\(getpid())_\(UUID().uuidString).mp4")
    for url in [ended, running] { try Data([1]).write(to: url) }

    let report = try RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder),
        playbackFolder: playback
    ).deleteLast(minutes: 5)

    #expect(!FileManager.default.fileExists(atPath: ended.path))
    #expect(FileManager.default.fileExists(atPath: running.path))
    #expect(!report.hasFailures)
}

@Test(.enabled(if: geteuid() != 0))
func aPlaybackCopyThatCannotBeRemovedIsReported() throws {
    let folder = temporaryFolder()
    let playback = folder.appendingPathComponent("playback")
    let manager = FileManager.default
    defer {
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: playback.path)
        try? manager.removeItem(at: folder)
    }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    try manager.createDirectory(at: playback, withIntermediateDirectories: true)
    let ended = playback.appendingPathComponent("\(pid_t.max)_\(UUID().uuidString).mp4")
    try Data([1]).write(to: ended)
    let deleter = RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder),
        playbackFolder: playback
    )
    try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: playback.path)

    #expect(try deleter.deleteLast(minutes: 5).hasFailures)

    try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: playback.path)
    #expect(try !deleter.deleteLast(minutes: 5).hasFailures)
    #expect(!manager.fileExists(atPath: ended.path))
}

@Test func aDeletionSaysWhenTheFullBackupStillHoldsIt() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-backup-note-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    _ = try database.backupLine()
    let deleter = RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    )
    let pending = "Removal from your full backup is pending."
    let state = folder.appendingPathComponent("full-backup.json")
    #expect(try !deleter.deleteLast(minutes: 5).summary.contains(pending))
    try Data(
        """
        {"id":"\(UUID().uuidString)","account":"a","lockedKeys":"","turnedOnAt":0,
        "driveIsNearlyFull":false,"isTurningOff":false}
        """.utf8
    ).write(to: state)
    #expect(try deleter.deleteLast(minutes: 5).summary.contains(pending))
    try Data("{".utf8).write(to: state)
    let unreadable = try deleter.deleteLast(minutes: 5).summary
    #expect(unreadable.contains("may still be in your backup on Google Drive"))
    #expect(!unreadable.contains(pending))

    database.database.hasDamagedBackupTables = true
    let damaged = try RecentDeleter(
        database: database,
        mediaFolder: MediaFolder(dataDirectory: folder)
    ).deleteLast(minutes: 5)
    #expect(damaged.summary.contains("may still be in your backup on Google Drive"))
    #expect(!damaged.summary.contains("Removal from your full backup is pending."))
}
