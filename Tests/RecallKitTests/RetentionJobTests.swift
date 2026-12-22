import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

private struct RetentionFixture {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-retention-tests-\(UUID().uuidString)")
    let database: RecallDatabase
    let files: EncryptedFileStore
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * 24 * 60 * 60)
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
        [.modificationDate: Date().addingTimeInterval(-3_600)],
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

    _ = try fixture.job(textDays: 90).run(now: fixture.now, dryRun: true)
    #expect(try fixture.database.pins.newest().count == 2)

    _ = try fixture.job(textDays: 90).run(now: fixture.now)

    #expect(try fixture.database.pins.newest().map(\.title) == ["New"])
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

private func savedNote(at start: Date) -> MeetingNote {
    var note = MeetingNote(
        app: "webex",
        start: start,
        end: start + 60,
        createdAt: start + 60,
        editedAt: start + 60,
        title: "Lanterns"
    )
    note.content.notes = "Order the ninety"
    note.content.lines = [
        MeetingNote.Line(
            section: "todos",
            text: "A quote",
            source: MeetingNote.Source(recordID: nil, time: start + 5, stream: "Microphone")
        ),
        MeetingNote.Line(section: "todos", text: "My line"),
    ]
    return note
}

@Test func theTextLimitRemovesQuotesWithTheTranscriptAndKeepsTypedNotes() throws {
    let fixture = try RetentionFixture()
    defer { try? FileManager.default.removeItem(at: fixture.folder) }
    let notes = fixture.database.meetingNotes
    let old = savedNote(at: fixture.daysAgo(91))
    let new = savedNote(at: fixture.daysAgo(89))
    for note in [old, new] { try notes.save(note, isStored: false) }
    _ = try fixture.job(textDays: 90).run(now: fixture.now, dryRun: true)
    _ = try fixture.job().run(now: fixture.now)
    #expect(try notes.note(id: old.id)?.content == old.content)
    let report = try fixture.job(textDays: 90).run(now: fixture.now)
    #expect(report.textRecords == 0)
    let left = try #require(try notes.note(id: old.id))
    #expect(left.title == "Lanterns")
    #expect(left.content.notes == "Order the ninety")
    #expect(left.content.lines.map(\.text) == ["My line"])
    #expect(try notes.note(id: new.id)?.content == new.content)
    #expect(!fixture.database.hasPendingPurge)
}
