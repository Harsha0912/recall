import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private struct RetentionFixture {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-retention-tests-\(UUID().uuidString)")
    let database: RecallDatabase
    let files: EncryptedFileStore
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        try HistoryStart.mark(database.fileURL, at: Date(timeIntervalSince1970: 1_600_000_000))
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * 24 * 60 * 60)
    }

    func databaseCopy() throws -> String {
        let name = "recall.db-backup-20260601-120000"
        try Data("d".utf8).write(to: folder.appendingPathComponent(name))
        return name
    }

    @discardableResult
    func audio(from start: Date, to end: Date) throws -> AudioSegment {
        let path = try files.write(
            Data("a".utf8),
            kind: .audio,
            startedAt: start,
            fileExtension: "m4a"
        )
        return try database.audioSegments.insert(
            AudioSegment(stream: .mic, file: path, startedAt: start, endedAt: end, bytes: 1)
        )
    }

    @discardableResult
    func video(from start: Date, to end: Date) throws -> VideoSegment {
        let path = try files.write(
            Data("v".utf8),
            kind: .video,
            startedAt: start,
            fileExtension: "mov"
        )
        let segment = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: start,
                endedAt: end,
                bytes: 1,
                width: 2,
                height: 2
            )
        )
        try database.video.insertFrame(
            FrameRecord(
                capturedAt: start,
                displayID: 1,
                videoSegmentID: segment.id ?? 0,
                offsetMilliseconds: 0
            )
        )
        return segment
    }

    func job(videoDays: Int = 14, audioDays: Int = 30, textDays: Int? = nil) -> RetentionJob {
        RetentionJob(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            policy: RetentionPolicy(videoDays: videoDays, audioDays: audioDays, textDays: textDays)
        )
    }

    func exists(_ relativePath: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(relativePath).path)
    }
}

@Test func retentionDeletesOldAudioAndVideoWithTheirFilesButNeverText() throws {
    let fixture = try RetentionFixture()
    let oldAudio = try fixture.audio(from: fixture.daysAgo(31), to: fixture.daysAgo(30.9))
    let newAudio = try fixture.audio(from: fixture.daysAgo(2), to: fixture.daysAgo(1.9))
    let oldVideo = try fixture.video(from: fixture.daysAgo(15), to: fixture.daysAgo(14.9))
    let newVideo = try fixture.video(from: fixture.daysAgo(1), to: fixture.daysAgo(0.9))
    try fixture.database.moments.insert(
        Moment(
            timestamp: fixture.daysAgo(400),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Old",
            text: "a very old note",
            source: .accessibility
        )
    )
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: oldAudio.id,
            stream: .mic,
            startedAt: fixture.daysAgo(31),
            endedAt: fixture.daysAgo(30.95),
            text: "an old sentence"
        )
    )

    let report = try fixture.job().run(now: fixture.now)

    #expect(report.audioSegments.map(\.id) == [oldAudio.id])
    #expect(report.videoSegments.map(\.id) == [oldVideo.id])
    #expect(report.frames == 1)
    #expect(report.filesDeleted == 2)
    #expect(report.fileErrors.isEmpty)
    #expect(!fixture.exists(oldAudio.file) && !fixture.exists(oldVideo.file))
    #expect(fixture.exists(newAudio.file) && fixture.exists(newVideo.file))
    let everything = (Date.distantPast, Date.distantFuture)
    #expect(
        try fixture.database.audioSegments.segments(from: everything.0, to: everything.1) == [
            newAudio
        ]
    )
    #expect(try fixture.database.video.frameCount() == 1)
    #expect(try fixture.database.moments.count() == 1)
    #expect(try fixture.database.transcripts.count() == 1)
    #expect(report.summary.hasPrefix("Deleted 1 audio files older than 30 days"))
}

@Test func aSegmentThatEndsInsideTheWindowIsKept() throws {
    let fixture = try RetentionFixture()
    let old = try fixture.audio(from: fixture.daysAgo(40), to: fixture.daysAgo(39))
    let straddling = try fixture.audio(from: fixture.daysAgo(30.01), to: fixture.daysAgo(29.99))

    let report = try fixture.job().run(now: fixture.now)

    #expect(report.audioSegments.map(\.id) == [old.id])
    #expect(fixture.exists(straddling.file))
}

@Test func aDryRunListsWhatWouldGoAndDeletesNothing() throws {
    let fixture = try RetentionFixture()
    let old = try fixture.video(from: fixture.daysAgo(8), to: fixture.daysAgo(7.9))

    let report = try fixture.job(videoDays: 7).run(now: fixture.now, dryRun: true)

    #expect(report.videoSegments.map(\.id) == [old.id])
    #expect(report.filesDeleted == 0)
    #expect(fixture.exists(old.file))
    #expect(try fixture.database.video.frameCount() == 1)
    #expect(report.summary.hasPrefix("Would delete 0 audio files"))
}

@Test func theDeleteStopsAtTheEarliestSegmentThatIsStillKept() {
    let cutoff = Date(timeIntervalSince1970: 1_000)
    let at = { (seconds: Double) in Date(timeIntervalSince1970: seconds) }
    #expect(RetentionJob.deletionEnd(cutoff: cutoff, spans: []) == cutoff)
    #expect(RetentionJob.deletionEnd(cutoff: cutoff, spans: [(at(100), at(200))]) == cutoff)
    let spans = [(start: at(100), end: at(200)), (start: at(900), end: at(1_100))]
    #expect(RetentionJob.deletionEnd(cutoff: cutoff, spans: spans) == at(900))
}

@Test func theScheduleRunsAtLaunchThenOncePerIntervalEvenAfterALongSleep() {
    var schedule = RetentionSchedule(interval: 6 * 3_600)
    let launch = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(schedule.isDue(now: launch))
    schedule.markRun(at: launch)
    #expect(!schedule.isDue(now: launch.addingTimeInterval(5 * 3_600)))
    #expect(schedule.isDue(now: launch.addingTimeInterval(6 * 3_600)))

    let wake = launch.addingTimeInterval(2 * 24 * 3_600)
    #expect(schedule.isDue(now: wake))
    schedule.markRun(at: wake)
    #expect(!schedule.isDue(now: wake.addingTimeInterval(5)))
    #expect(schedule.isDue(now: wake.addingTimeInterval(-60)))
}

@Test func retentionLeavesNoOldPageCopiesInTheWAL() throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    _ = try fixture.audio(from: fixture.daysAgo(31), to: fixture.daysAgo(30.9))

    _ = try fixture.job().run(now: fixture.now)

    let wal = fixture.folder.appendingPathComponent(RecallDatabase.fileName + "-wal")
    let size = try FileManager.default.attributesOfItem(atPath: wal.path)[.size] as? NSNumber
    #expect(size?.intValue == 0)
}

@Test func retentionAlsoSweepsOldMediaFilesWithNoRow() throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let path = fixture.files.folder.newRelativePath(
        kind: .audio,
        date: fixture.now,
        fileExtension: "m4a"
    )
    try fixture.files.write(Data("orphan".utf8), at: path)
    let url = fixture.folder.appendingPathComponent(path)
    try FileManager.default.setAttributes(
        [.modificationDate: fixture.now.addingTimeInterval(-3_600)],
        ofItemAtPath: url.path
    )

    let report = try fixture.job().run(now: fixture.now)

    #expect(!fixture.exists(path))
    #expect(report.sweptFiles == 1)
}

@Test func textOlderThanTheTextDaysIsDeletedAndNewerTextIsKept() throws {
    let fixture = try RetentionFixture()
    for (days, title) in [(91.0, "Old"), (89.0, "New")] {
        try fixture.database.moments.insert(
            Moment(
                timestamp: fixture.daysAgo(days),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: title,
                text: "a note",
                source: .accessibility
            )
        )
    }
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: fixture.daysAgo(95),
            endedAt: fixture.daysAgo(94.99),
            text: "an old sentence"
        )
    )

    let dryRun = try fixture.job(textDays: 90).run(now: fixture.now, dryRun: true)
    #expect(dryRun.textRecords == 2)
    #expect(try fixture.database.moments.count() == 2)

    let report = try fixture.job(textDays: 90).run(now: fixture.now)

    #expect(report.textRecords == 2)
    #expect(try fixture.database.moments.search("note").map(\.moment.windowTitle) == ["New"])
    #expect(try fixture.database.transcripts.count() == 0)
    #expect(report.summary.contains("Deleted 2 text records older than 90 days."))
}

@Test func pinsOlderThanTheTextDaysAreDeletedAndNewerPinsAreKept() throws {
    let fixture = try RetentionFixture()
    try fixture.database.pins.insert(Pin(time: fixture.daysAgo(91), app: "Notes", title: "Old"))
    try fixture.database.pins.insert(Pin(time: fixture.daysAgo(89), app: "Notes", title: "New"))

    let dryRun = try fixture.job(textDays: 90).run(now: fixture.now, dryRun: true)
    #expect(try fixture.database.pins.newest().count == 2)
    #expect(
        dryRun.summary.contains("Would delete 0 text records and 1 pin older than 90 days.")
    )

    #expect(try fixture.job(textDays: 90).oldRecordings(now: fixture.now).pins == 1)

    let report = try fixture.job(textDays: 90).run(now: fixture.now)

    #expect(try fixture.database.pins.newest().map(\.title) == ["New"])
    #expect(report.summary.contains("Deleted 0 text records and 1 pin older than 90 days."))
    let next = try fixture.job(textDays: 90).run(now: fixture.now)
    #expect(next.pins == 0 && !next.summary.contains("pin"))
}

@Test func aCleanupThatStoppedAfterDeletingPinsDoesNotSayItDeletedNothing() {
    let policy = RetentionPolicy(videoDays: 7, audioDays: 30, textDays: 90)
    var report = RetentionReport(policy: policy, dryRun: false)
    report.isHeld = true
    #expect(report.summary.hasPrefix(RetentionReport.heldSummary))
    report.pins = 2
    #expect(!report.summary.contains(RetentionReport.heldSummary))
    #expect(report.summary.contains("0 text records and 2 pins older than 90 days."))
}

@Test func theSummarySaysWhichRecordingsWereKeptForLater() {
    let policy = RetentionPolicy(videoDays: 7, audioDays: 30, textDays: nil)
    var report = RetentionReport(policy: policy, dryRun: false)
    #expect(!report.summary.contains("could not be read"))
    report.unreadRecordings = 1
    #expect(report.summary.contains("Kept 1 recording that could not be read yet"))
    report.unreadRecordings = 2
    #expect(report.summary.contains("Kept 2 recordings that could not be read yet"))
}

@Test(arguments: ["ages", "space"])
func anOldArchiveFileHoldsTheCleanupUntilItIsTurnedOff(limit: String) throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let sound = try fixture.audio(from: fixture.daysAgo(200), to: fixture.daysAgo(199.9))
    let video = try fixture.video(from: fixture.daysAgo(200), to: fixture.daysAgo(199.9))
    let offloaded = try fixture.video(from: fixture.daysAgo(201), to: fixture.daysAgo(200.9))
    try FileManager.default.removeItem(at: fixture.folder.appendingPathComponent(offloaded.file))
    try fixture.database.moments.insert(
        Moment(
            timestamp: fixture.daysAgo(200),
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Old",
            text: "an old note",
            source: .accessibility
        )
    )
    try fixture.database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: sound.id,
            stream: .mic,
            startedAt: fixture.daysAgo(200),
            endedAt: fixture.daysAgo(199.95),
            text: "an old sentence"
        )
    )
    var policy = RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90)
    if limit == "space" {
        policy = RetentionPolicy(videoDays: 900, audioDays: 900, textDays: nil, budgetBytes: 1)
        policy.deletesOldTextWhenFull = true
    }
    let copy = try fixture.databaseCopy()
    let job = RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: fixture.folder),
        policy: policy
    )
    func left() throws -> [Int] {
        let all = (Date.distantPast, Date.distantFuture)
        return [
            try fixture.database.audioSegments.segments(from: all.0, to: all.1).count,
            try fixture.database.video.segments(from: all.0, to: all.1).count,
            try fixture.database.moments.count(),
            try fixture.database.transcripts.search("sentence").count,
            [sound.file, video.file, copy].count(where: fixture.exists),
        ]
    }
    let before = try left()
    #expect(before == [1, 2, 1, 1, 3])
    try Data().write(to: fixture.folder.appendingPathComponent("google-drive-on"))

    for _ in 0..<2 {
        let held = try job.runUnlessHeld(now: fixture.now)
        #expect(held.isHeld && held.summary == RetentionReport.heldSummary)
        #expect(held.budget == nil && held.fileErrors.isEmpty)
        #expect(try left() == before)
    }
    #expect(DriveForgetList.pending(in: fixture.folder).isEmpty)

    #expect(try DriveForgetList.turnOffIfEmpty(in: fixture.folder))
    let run = try job.runUnlessHeld(now: fixture.now)
    #expect(!run.isHeld && !fixture.exists(copy))
    #expect((run.budget != nil) == (limit == "space"))
    if limit == "ages" { #expect(try left() == [0, 0, 0, 0, 0]) }
}

@Test func anArchiveFileThatAppearsDuringACleanupHoldsTheRest() throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let old = try fixture.video(from: fixture.daysAgo(200), to: fixture.daysAgo(199.9))
    let newer = try fixture.video(from: fixture.daysAgo(3), to: fixture.daysAgo(2.9))
    let copy = try fixture.databaseCopy()
    let folder = fixture.folder
    let job = RetentionJob(
        database: fixture.database,
        mediaFolder: MediaFolder(dataDirectory: folder),
        policy: RetentionPolicy(videoDays: 14, audioDays: 30, textDays: nil, budgetBytes: 1),
        onRemoval: {
            try? Data().write(to: folder.appendingPathComponent("google-drive-on"))
        }
    )

    let report = try job.runUnlessHeld(now: fixture.now)

    #expect(report.isHeld && report.budget == nil && report.backups.isEmpty)
    #expect(report.summary.contains("1 video files") && report.summary.contains("Then stopped"))
    #expect(!fixture.exists(old.file))
    #expect(fixture.exists(newer.file) && fixture.exists(copy))
}

@Test(arguments: [true, false])
func aCleanupSaysWhenCopiesStayOnGoogleDrive(staysThere: Bool) throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    try fixture.video(from: fixture.daysAgo(200), to: fixture.daysAgo(199.9))
    if staysThere { try DriveCopiesLeft.mark(in: fixture.folder, at: fixture.daysAgo(100)) }

    for dryRun in [true, false] {
        let report = try fixture.job().run(now: fixture.now, dryRun: dryRun)
        #expect(report.videoSegments.count == 1)
        #expect(report.summary.contains(DriveCopiesLeft.cleanupNote) == staysThere)
    }
    try fixture.video(from: fixture.daysAgo(50), to: fixture.daysAgo(49.9))
    let newer = try fixture.job().run(now: fixture.now)
    #expect(newer.videoSegments.count == 1)
    #expect(!newer.summary.contains(DriveCopiesLeft.cleanupNote))
}

@Test func aHeldCleanupStartsTheDiskCountAgain() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let policy = RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90)
    var schedule = RetentionSchedule()
    var report = RetentionReport(policy: policy, dryRun: false)
    report.budget = BudgetReport(budget: 100, before: 50, after: 50, deletesOldText: false)
    schedule.finished(report, startedAt: start)
    #expect(schedule.mark?.used == 50)

    var held = RetentionReport(policy: policy, dryRun: false)
    held.isHeld = true
    schedule.finished(held, startedAt: start.addingTimeInterval(60))
    #expect(schedule.mark == nil && schedule.limitNote == nil)
}

@Test func raisedLimitsCountWithoutReopening() throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let file = fixture.folder.appendingPathComponent("config.json")
    var context = CaptureContext(
        config: try ConfigFile.load(dataDirectory: fixture.folder),
        hardware: .heavy,
        database: fixture.database,
        mediaFiles: LazyMediaFiles { throw CocoaError(.fileNoSuchFile) }
    )
    let before = context.retention
    let raised = """
        {"visualRecord": {"retentionDays": 3000}, "audio": {"retentionDays": 3001},
         "storage": {"textRetentionDays": 3002, "budgetGB": 3003}}
        """
    try Data(raised.utf8).write(to: file)
    #expect(context.retention == before)

    try ConfigFile.useSavedLimits(in: &context)
    #expect(context.retention.videoDays == 3000 && context.retention.audioDays == 3001)
    #expect(context.retention.textDays == 3002 && !context.retention.fitsFreeSpace)
    #expect(context.retention.budgetBytes == 3_003_000_000_000)

    try FileManager.default.removeItem(at: file)
    let missing = #expect(throws: ConfigFileError.self) {
        try ConfigFile.useSavedLimits(in: &context)
    }
    #expect(missing?.isMissing == true && context.retention.videoDays == 3000)

    try Data("{".utf8).write(to: file)
    #expect(throws: (any Error).self) { try ConfigFile.useSavedLimits(in: &context) }
    #expect(context.retention.videoDays == 3000)
}

@Test func theOldArchiveCanNeverBeSwitchedOnByTheApp() throws {
    let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")
    let files = try #require(
        FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    )
    var read = 0
    for case let file as URL in files where file.pathExtension == "swift" {
        let text = try String(contentsOf: file, encoding: .utf8)
        read += 1
        for call in ["GoogleDriveSwitch.set(true", ".offload(", "archiver.backUp("] {
            #expect(!text.contains(call), "\(file.lastPathComponent): \(call)")
        }
        guard !["RecallKit", "RecallDrive"].contains(where: file.pathComponents.contains) else {
            continue
        }
        #expect(!text.contains(".upload(") && !text.contains(".archive("))
        let runs = text.components(separatedBy: "job.run(").dropFirst()
        #expect(runs.allSatisfy { $0.hasPrefix("now: now, dryRun: true)") })
    }
    #expect(read > 100)
}
