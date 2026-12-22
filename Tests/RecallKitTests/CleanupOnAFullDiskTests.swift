import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let full = StorageError.sqlite(code: 13, message: "database or disk is full")
private struct Broken: Error {}

private final class Seen<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Value] = []

    var values: [Value] { lock.withLock { kept } }

    func add(_ value: Value) { lock.withLock { kept.append(value) } }
}

private struct Rig {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-full-disk-tests-\(UUID().uuidString)")
    let database: RecallDatabase
    let files: EncryptedFileStore
    let media: MediaFolder
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        media = MediaFolder(dataDirectory: folder)
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
    }

    func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 24 * 60 * 60) }

    @discardableResult
    func audio(_ days: Double, bytes: Int = 1_000) throws -> String {
        let start = daysAgo(days)
        let path = try files.write(
            Data(repeating: 1, count: bytes),
            kind: .audio,
            startedAt: start,
            fileExtension: "m4a"
        )
        let saved = try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(60),
                bytes: bytes
            )
        )
        try database.transcripts.insert(
            TranscriptRecord(
                audioSegmentID: saved.id,
                stream: .mic,
                startedAt: start,
                endedAt: start.addingTimeInterval(5),
                text: "words"
            )
        )
        return path
    }

    @discardableResult
    func video(_ days: Double, bytes: Int = 1_000) throws -> String {
        let start = daysAgo(days)
        let path = try files.write(
            Data(repeating: 2, count: bytes),
            kind: .video,
            startedAt: start,
            fileExtension: "mp4"
        )
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(60),
                bytes: bytes,
                width: 2,
                height: 2
            )
        )
        return path
    }

    @discardableResult
    func windowCopy(_ days: Double) throws -> String {
        let start = daysAgo(days)
        let copy = Moment(
            timestamp: start,
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "copy from \(days) days ago",
            text: "copy",
            source: .accessibility
        )
        try database.moments.insert(copy)
        let path = try files.write(
            Data(repeating: 3, count: 1_000),
            kind: .video,
            startedAt: start,
            fileExtension: "mp4"
        )
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: start,
                endedAt: start.addingTimeInterval(5),
                bytes: 1_000,
                width: 2,
                height: 2
            ),
            frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)],
            showing: [copy.id]
        )
        return path
    }

    func pieces() throws -> Set<Int64> {
        let rows = try database.database.prepare(
            "SELECT DISTINCT id >> 37 FROM moments_fts_data WHERE id > 10"
        )
        var pieces: Set<Int64> = []
        while try rows.step() { pieces.insert(rows.int64(at: 0)) }
        return pieces
    }

    func copies() throws -> Int {
        try database.moments.moments(from: .distantPast, to: .distantFuture)
            .filter { $0.bundleID == OwnApp.bundleID }.count
    }

    func text(_ days: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: daysAgo(days),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Notes",
                text: "text from \(days) days ago",
                source: .accessibility
            )
        )
    }

    func job(
        videoDays: Int = 14,
        audioDays: Int = 30,
        textDays: Int? = 90,
        budget: Int64? = nil,
        deletesOldText: Bool = false,
        beforeStep: @escaping @Sendable (RetentionJob.Step, Int) throws -> Void = { _, _ in }
    ) -> RetentionJob {
        var job = RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: videoDays,
                audioDays: audioDays,
                textDays: textDays,
                budgetBytes: budget,
                deletesOldTextWhenFull: deletesOldText
            )
        )
        job.beforeStep = beforeStep
        return job
    }

    func rows() throws -> Set<String> { try database.mediaFilePaths() }

    func onDisk(_ files: some Sequence<String>) -> Set<String> {
        Set(
            files.filter {
                FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
            }
        )
    }

    func notes() -> [String] { MediaSweep.files(under: media.root).filter(ReleasedMedia.isNote) }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func cleanupInStepsDeletesOnlyWhatIsPastItsDate() throws {
    let rig = try Rig()
    defer { rig.remove() }
    var old: Set<String> = []
    var kept: Set<String> = []
    for index in 0..<130 {
        old.insert(try rig.video(14.01 + Double(index) / 10))
        old.insert(try rig.audio(30.01 + Double(index) / 10))
    }
    for days in [0.5, 5, 13.9] { kept.insert(try rig.video(days)) }
    for days in [0.5, 20, 29.9] { kept.insert(try rig.audio(days)) }
    for days in [1.0, 89, 91, 200] { try rig.text(days) }
    let steps = Seen<Int>()

    let report = try rig.job { kind, count in
        if kind == .media { steps.add(count) }
    }.run(now: rig.now)

    #expect(steps.values == [1, 100, 100, 59])
    #expect(try rig.rows() == kept)
    #expect(rig.onDisk(old.union(kept)) == kept)
    #expect(report.videoSegments.count == 130 && report.audioSegments.count == 130)
    #expect(report.filesDeleted == 260)
    #expect(report.textRecords == 2)
    #expect(try rig.database.moments.count() == 2)
    #expect(report.problems.isEmpty && report.fileErrors.isEmpty && !report.ranOutOfSpace)
    #expect(report.deletedFirst == 0)
}

@Test func aFailedMediaStepStillDeletesOldTextButTheLimitWaits() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try (0..<6).map { try rig.video(20 + Double($0), bytes: 300_000) }
    let kept = try (0..<10).map { try rig.video(2 + Double($0), bytes: 300_000) }
    try rig.text(100)
    try rig.text(5)

    let failed = try rig.job(budget: 1_000_000, deletesOldText: true) { kind, _ in
        if kind == .media { throw Broken() }
    }.run(now: rig.now)

    #expect(failed.budget == nil && failed.problems.count == 2)
    #expect(!failed.ranOutOfSpace && failed.hasFailures)
    #expect(failed.textRecords == 1)
    #expect(try rig.database.moments.count() == 1)
    #expect(try rig.rows() == Set(old + kept))
    #expect(rig.onDisk(old + kept) == Set(old + kept))

    let next = try rig.job(budget: 1_000_000).run(now: rig.now)
    #expect(!next.hasFailures && next.budget?.videoSegments.isEmpty == false)
    #expect(rig.onDisk(old).isEmpty)
}

@Test func aRowThatStillCannotBeDeletedIsReportedAndTriedAgain() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let file = try rig.video(20)
    #expect(try ReleasedMedia.release(file, in: rig.media))
    try rig.database.database.execute(
        """
        CREATE TEMP TRIGGER no_room BEFORE DELETE ON video_segments
        BEGIN SELECT RAISE(ABORT, 'no room'); END
        """
    )

    let report = try rig.job(videoDays: 365).run(now: rig.now)

    #expect(report.hasFailures)
    #expect(report.summary.contains("Deletions that failed: 1"))
    #expect(rig.notes().count == 1)
    #expect(try rig.rows() == [file])

    try rig.database.database.execute("DROP TRIGGER no_room")
    #expect(try !rig.job(videoDays: 365).run(now: rig.now).hasFailures)
    #expect(try rig.rows().isEmpty)
    #expect(rig.notes().isEmpty)
}

@Test func localOnlyVideoIsTriedAgainOnceThereIsRoom() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let tries = Seen<Bool>()
    let second = try rig.job { kind, _ in
        guard kind == .localOnly else { return }
        tries.add(true)
        if tries.values.count == 1 { throw full }
    }.run(now: rig.now)
    #expect(tries.values.count == 2)
    #expect(!second.hasFailures && !second.ranOutOfSpace)

    let never = try rig.job { kind, _ in if kind == .localOnly { throw full } }.run(now: rig.now)
    #expect(never.fileErrors.count == 1 && never.ranOutOfSpace && never.hasFailures)
}

@Test func deletedFramesAreCountedStepByStep() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for days in [16.0, 17, 18, 2] {
        let file = try rig.video(days)
        let segment = try #require(
            try rig.database.video.segments(from: .distantPast, to: .distantFuture)
                .first { $0.file == file }
        )
        for index in 0..<3 {
            _ = try rig.database.video.insertFrame(
                FrameRecord(
                    capturedAt: segment.startedAt.addingTimeInterval(Double(index)),
                    displayID: 1,
                    videoSegmentID: try #require(segment.id),
                    offsetMilliseconds: index * 1_000
                )
            )
        }
    }
    let report = try rig.job().run(now: rig.now)
    #expect(report.frames == 9)
    #expect(try rig.database.video.frameCount() == 3)
}

@Test func aFailedTextStepKeepsTheLimitFromDeletingAnything() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try rig.video(20, bytes: 300_000)
    let kept = try Set((0..<10).map { try rig.video(2 + Double($0), bytes: 300_000) })
    try rig.text(100)

    let report = try rig.job(budget: 1_000_000) { kind, _ in
        if kind == .text { throw Broken() }
    }.run(now: rig.now)

    #expect(report.budget == nil)
    #expect(report.problems.count == 2)
    #expect(try rig.rows() == kept)
    #expect(rig.onDisk([old]).isEmpty)
    #expect(try rig.database.moments.count() == 1)
}

@Test func oldTextIsDeletedInSmallStepsWhenThereIsLittleRoom() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<90 { try rig.text(100 + Double(index)) }
    try rig.text(3)

    let report = try rig.job { kind, count in
        if kind == .text, count == .max, try rig.database.moments.count() > 25 { throw full }
    }.run(now: rig.now)

    #expect(report.textRecords == 90)
    #expect(report.problems.isEmpty && !report.ranOutOfSpace)
    #expect(try rig.database.moments.count() == 1)
}

@Test func onAFullDiskTheOldestExpiredFileIsDeletedFirst() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try [40.0, 35, 20, 16].map { try rig.video($0) }
    let kept = try [3.0, 1].map { try rig.video($0) }
    let seen = Seen<String>()

    let report = try rig.job { kind, _ in
        guard kind == .media, try rig.rows().count == 6 else { return }
        guard let note = rig.notes().first else { throw full }
        seen.add(note)
        #expect(rig.onDisk(old + kept) == Set(old.dropFirst() + kept))
    }.run(now: rig.now)

    #expect(report.deletedFirst == 1)
    #expect(seen.values.count == 1)
    #expect(report.videoSegments.count == 4 && report.filesDeleted == 4)
    #expect(try rig.rows() == Set(kept))
    #expect(rig.onDisk(old + kept) == Set(kept))
    #expect(rig.notes().isEmpty)
    #expect(report.problems.isEmpty && !report.ranOutOfSpace)
    #expect(report.summary.contains("The disk was full"))
}

@Test func aDiskThatStaysFullLosesAtMostTenExpiredFilesInOneRun() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try (0..<14).map { try rig.video(20 + Double($0)) }
    let audio = try rig.audio(50)
    let kept = try rig.video(3)

    let report = try rig.job { kind, _ in if kind == .media { throw full } }.run(now: rig.now)

    #expect(report.ranOutOfSpace && report.problems.count == 1)
    #expect(report.deletedFirst == RetentionJob.mostDeletedFirst)
    let onDisk = rig.onDisk(old + [audio, kept])
    #expect(onDisk == Set(old.prefix(5) + [kept]))
    #expect(try rig.rows() == onDisk)
    #expect(rig.notes().isEmpty)
    #expect(MediaLossLog(dataDirectory: rig.folder).entries().isEmpty)
}

@Test func aCleanupStoppedAfterTheFileFinishesNextTimeEvenIfItWouldNowBeKept() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try rig.video(20)
    let recent = try rig.audio(2)
    let kept = try rig.video(19)
    for file in [old, recent] { #expect(try ReleasedMedia.release(file, in: rig.media)) }
    #expect(rig.onDisk([old, recent, kept]) == [kept])
    #expect(try rig.rows() == [old, recent, kept])
    #expect(rig.notes().count == 2)
    #expect(PendingMediaRows.count(in: rig.media) == 0)

    let report = try rig.job(videoDays: 365, audioDays: 365).run(now: rig.now)

    #expect(try rig.rows() == [kept])
    #expect(rig.onDisk([old, recent, kept]) == [kept])
    #expect(rig.notes().isEmpty)
    #expect(report.videoSegments.isEmpty && report.audioSegments.isEmpty)
    #expect(report.fileErrors.isEmpty && report.problems.isEmpty)
    #expect(try rig.database.transcripts.count() == 1)
    #expect(MediaLossLog(dataDirectory: rig.folder).entries().isEmpty)
}

@Test func aCleanupStoppedBeforeTheFileIsDeletedKeepsTheRecording() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let file = try rig.video(20)
    let note = rig.folder.appendingPathComponent(ReleasedMedia.notePath(for: file))
    try Data().write(to: note)

    _ = try rig.job(videoDays: 365).run(now: rig.now)

    #expect(rig.notes().isEmpty)
    #expect(rig.onDisk([file]) == [file])
    #expect(try rig.rows() == [file])
}

@Test func anExpiredRowWhoseFileIsAlreadyGoneIsDeletedWithoutANote() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let file = try rig.video(20)
    try FileManager.default.removeItem(at: rig.folder.appendingPathComponent(file))

    let report = try rig.job().run(now: rig.now)

    #expect(try rig.rows().isEmpty)
    #expect(report.videoSegments.count == 1 && report.filesDeleted == 0)
    #expect(report.fileErrors.isEmpty)
}

@Test func noFileIsDeletedFirstWhileGoogleDriveIsOn() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try rig.video(20)
    try GoogleDriveSwitch.set(true, in: rig.folder)

    let report = try rig.job { kind, _ in if kind == .media { throw full } }.run(now: rig.now)

    #expect(report.ranOutOfSpace && report.deletedFirst == 0)
    #expect(rig.onDisk([old]) == [old])
    #expect(try rig.rows() == [old])
}

@Test func aRecordingKeptOnlyOnThisMacIsNeverDeletedFirst() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let local = try rig.video(25)
    let ordinary = try rig.video(20)
    for (file, path) in [
        (local, CoverageFiles.localPath(forWitness: local)),
        (ordinary, CoverageFiles.pagePath(forWitness: ordinary)),
    ] {
        let sealed = CoverageFiles(dataDirectory: rig.folder).folder
        let url = try sealed.url(for: #require(path, "\(file)"))
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([1]).write(to: url)
    }

    let report = try rig.job { kind, _ in if kind == .media { throw full } }.run(now: rig.now)

    #expect(report.deletedFirst == 1)
    #expect(rig.onDisk([local, ordinary]) == [local])
}

@Test func aFileThatCannotBeDeletedDoesNotStopTheNextOne() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let stuck = try rig.video(400)
    let next = try rig.video(300)
    let url = rig.folder.appendingPathComponent(stuck)
    try FileManager.default.removeItem(at: url)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)

    let report = try rig.job { kind, _ in if kind == .media { throw full } }.run(now: rig.now)

    #expect(report.deletedFirst == 1)
    #expect(rig.onDisk([stuck, next]) == [stuck])
    #expect(report.fileErrors.filter { $0.hasPrefix(stuck) }.count == 1)
    #expect(report.ranOutOfSpace && report.hasFailures)
    #expect(rig.notes().isEmpty)
}

@Test func theLimitWaitsWhenTheExpiredRecordingsCannotBeListed() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try (0..<6).map { try rig.audio(40 + Double($0), bytes: 300_000) }
    let kept = try (0..<4).map { try rig.video(2 + Double($0), bytes: 300_000) }

    let report = try rig.job(budget: 1_800_000) { kind, _ in
        if kind == .mediaList { throw Broken() }
    }.run(now: rig.now)

    #expect(report.budget == nil && report.problems.count == 2)
    #expect(try rig.rows() == Set(old + kept))
    #expect(rig.onDisk(old + kept) == Set(old + kept))
}

@Test func aFailedScrubIsTriedAgainAtTheEndOfTheSameRun() throws {
    let rig = try Rig()
    defer { rig.remove() }
    try rig.text(100)
    let tries = Seen<Bool>()

    let report = try rig.job { kind, _ in
        guard kind == .purge else { return }
        tries.add(true)
        if tries.values.count == 1 { throw full }
    }.run(now: rig.now)

    #expect(tries.values.count == 2)
    #expect(report.textRecords == 1 && !report.hasFailures)
    #expect(!rig.database.hasPendingPurge)
}

@Test func aScrubThatKeepsFailingIsLeftForLater() throws {
    let rig = try Rig()
    defer { rig.remove() }
    try rig.text(100)

    _ = try rig.job { kind, _ in if kind == .purge { throw full } }.run(now: rig.now)

    #expect(rig.database.hasPendingPurge)
}

@Test func aFailedStorageLimitCountsAsAFailure() {
    var report = RetentionReport(policy: RetentionPolicy(videoDays: 1, audioDays: 1), dryRun: false)
    #expect(!report.hasFailures)
    report.budget = BudgetReport(budget: 1, before: 2, after: 2, deletesOldText: false)
    #expect(!report.hasFailures)
    report.budget?.errors = ["database or disk is full"]
    #expect(report.hasFailures)
}

@Test func onlyAFullDiskIsCalledFull() {
    #expect(RetentionJob.isDiskFull(full))
    #expect(RetentionJob.isDiskFull(POSIXError(.ENOSPC)))
    #expect(RetentionJob.isDiskFull(CocoaError(.fileWriteOutOfSpace)))
    #expect(!RetentionJob.isDiskFull(Broken()))
    #expect(!RetentionJob.isDiskFull(POSIXError(.EIO)))
    #expect(!RetentionJob.isDiskFull(StorageError.sqlite(code: 5, message: "database is locked")))
}

@Test func onlyAFullDiskDeletesAFileFirst() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try rig.video(20)

    let report = try rig.job { kind, _ in if kind == .media { throw Broken() } }.run(now: rig.now)

    #expect(report.deletedFirst == 0 && !report.ranOutOfSpace)
    #expect(rig.onDisk([old]) == [old])
}

@Test func copiesOfRecallsOwnWindowsGoWithTheTextTheyMayShow() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<50 { try rig.text(100 + Double(index)) }
    try rig.text(3)
    let old = try rig.windowCopy(8)
    let fresh = try rig.windowCopy(1)
    let seen = Seen<Int>()

    let report = try rig.job(videoDays: 30) { kind, count in
        guard kind == .text else { return }
        if count == .max, try rig.database.moments.count() > 25 { throw full }
        seen.add(try rig.copies())
    }.run(now: rig.now)

    #expect(seen.values.count > 2 && seen.values.allSatisfy { $0 == 1 })
    #expect(report.textRecords == 51)
    #expect(report.videoSegments.map(\.file) == [old])
    #expect(try rig.rows() == [fresh])
    #expect(rig.onDisk([old, fresh]) == [fresh])
    #expect(!report.hasFailures)
}

@Test func textStaysIfTheCopiesOfRecallsOwnWindowsCannotGoFirst() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<50 { try rig.text(100 + Double(index)) }
    let copy = try rig.windowCopy(8)

    let report = try rig.job(videoDays: 30, budget: 1) { kind, count in
        if kind == .copies || (kind == .text && count == .max) { throw full }
    }.run(now: rig.now)

    #expect(report.ranOutOfSpace && report.textRecords == 0 && report.budget == nil)
    #expect(try rig.database.moments.count() == 51)
    #expect(rig.onDisk([copy]) == [copy])
}

@Test(arguments: [true, false])
func copiesOfRecallsOwnWindowsGoFirstOnlyWhenSomethingSaidOrShownIsOld(hasOldSpeech: Bool) throws {
    let rig = try Rig()
    defer { rig.remove() }
    if hasOldSpeech { try rig.audio(100) }
    try rig.text(3)
    let copy = try rig.windowCopy(8)
    let left = Seen<Int>()

    let report = try rig.job(videoDays: 30) { kind, count in
        guard kind == .text, count == .max else { return }
        left.add(try rig.copies())
        if left.values.count == 1 { throw full }
    }.run(now: rig.now)

    #expect(left.values == [1, hasOldSpeech ? 0 : 1])
    #expect(report.textRecords == (hasOldSpeech ? 2 : 0))
    #expect(rig.onDisk([copy]) == (hasOldSpeech ? [] : [copy]))
    #expect(!report.hasFailures)
}

@Test func picturesOfRecallsOwnWindowsExpireInHalfTheTime() throws {
    let rig = try Rig()
    defer { rig.remove() }
    let old = try rig.windowCopy(8)
    let fresh = try rig.windowCopy(6)
    let ordinary = try rig.video(8)
    try GoogleDriveSwitch.set(true, in: rig.folder)

    let report = try rig.job().run(now: rig.now)

    #expect(report.videoSegments.map(\.file) == [old])
    #expect(try rig.rows() == [fresh, ordinary])
    #expect(try DriveForgetList.loadPending(in: rig.folder) == [old])
}

@Test func textDeletedInSmallStepsIsNotedBeforeEachStepIsSaved() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<50 { try rig.text(100 + Double(index)) }
    let noted = Seen<Bool>()

    let report = try rig.job { kind, count in
        if kind == .purge { throw full }
        guard kind == .text else { return }
        if count == .max { throw full }
        noted.add(rig.database.hasPendingPurge)
    }.run(now: rig.now)

    #expect(noted.values == [false, true])
    #expect(report.ranOutOfSpace && report.textRecords == 40)
    #expect(try rig.database.moments.count() == 10)
    #expect(rig.database.hasPendingPurge)
    #expect(try rig.database.finishPendingPurge())
    #expect(!rig.database.hasPendingPurge)
}

@Test func textStaysWhenItsNoteCannotBeWrittenButExpiredRecordingsStillGo() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<50 { try rig.text(100 + Double(index)) }
    let old = try rig.video(20)
    let kept = try rig.video(2, bytes: 300_000)
    let note = rig.database.purgeMarker
    try FileManager.default.createDirectory(at: note, withIntermediateDirectories: true)
    try Data([1]).write(to: note.appendingPathComponent("file"))
    let tries = Seen<Int>()

    let report = try rig.job(budget: 1) { kind, count in
        guard kind == .text else { return }
        tries.add(count)
        if tries.values.count == 1 { throw full }
    }.run(now: rig.now)

    #expect(tries.values == [.max, 20])
    #expect(report.textRecords == 0 && report.hasFailures && report.budget == nil)
    #expect(try rig.database.moments.count() == 50)
    #expect(try rig.rows() == [kept])
    #expect(rig.onDisk([old, kept]) == [kept])
}

@Test func deletingCopiesOfRecallsOwnWindowsIsNotedBeforeItIsSaved() throws {
    let rig = try Rig()
    defer { rig.remove() }
    for index in 0..<50 { try rig.text(100 + Double(index)) }
    let copy = try rig.windowCopy(8)

    let report = try rig.job(videoDays: 30) { kind, _ in
        if kind == .purge || kind == .text { throw full }
    }.run(now: rig.now)

    #expect(report.ranOutOfSpace && report.textRecords == 1)
    #expect(try rig.copies() == 0)
    #expect(try rig.database.moments.count() == 50)
    #expect(rig.onDisk([copy]).isEmpty)
    #expect(rig.database.hasPendingPurge)
}

@Test func aFailedScrubWhoseNoteIsGoneIsDoneInFull() throws {
    let rig = try Rig()
    defer { rig.remove() }
    try rig.text(100)
    let tries = Seen<Bool>()
    let before = try rig.pieces()
    #expect(!before.isEmpty)

    let report = try rig.job { kind, _ in
        guard kind == .purge else { return }
        tries.add(true)
        guard tries.values.count == 1 else { return }
        try FileManager.default.removeItem(at: rig.database.purgeMarker)
        throw full
    }.run(now: rig.now)

    #expect(tries.values.count == 2)
    #expect(report.textRecords == 1)
    #expect(try rig.pieces().isDisjoint(with: before))
}
