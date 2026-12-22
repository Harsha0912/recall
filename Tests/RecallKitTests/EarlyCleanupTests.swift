import Foundation
import RecallCore
import Testing

@testable import RecallDrive
@testable import RecallKit
@testable import RecallStorage

private struct Store {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-early-cleanup-tests-\(UUID().uuidString)")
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

    func video(daysAgo days: Double) throws -> String {
        let start = now.addingTimeInterval(-days * 24 * 60 * 60)
        let path = try files.write(
            Data(repeating: 2, count: 300_000),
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
                bytes: 300_000,
                width: 2,
                height: 2
            )
        )
        return path
    }

    func text(daysAgo days: Double) throws {
        try database.moments.insert(
            Moment(
                timestamp: now.addingTimeInterval(-days * 24 * 60 * 60),
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Notes",
                text: "text from \(days) days ago",
                source: .accessibility
            )
        )
    }

    func job(_ kind: CleanupKind, freeSpace: @escaping @Sendable (URL) -> Int64?) -> RetentionJob {
        var job = RetentionJob(
            database: database,
            mediaFolder: media,
            policy: RetentionPolicy(
                videoDays: 14,
                audioDays: 30,
                textDays: 90,
                budgetBytes: 1_000_000,
                deletesOldTextWhenFull: true,
                fitsFreeSpace: true
            ),
            freeSpace: freeSpace
        )
        job.kind = kind
        return job
    }

    func rows() throws -> Set<String> { try database.mediaFilePaths() }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@Test func lowSpaceStartsOneEarlyCleanupAnHour() {
    var cleanup = EarlyCleanup()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var runs: [TimeInterval] = []
    for second in stride(from: 0.0, through: 2 * 3_600, by: 5) {
        let now = start.addingTimeInterval(second)
        guard cleanup.isDue(now: now, freeSpace: { EarlyCleanup.threshold - 1 }) else { continue }
        cleanup.markRun(at: now)
        runs.append(second)
    }
    #expect(runs == [0, 3_600, 7_200])
}

@Test func enoughOrUnknownSpaceNeverStartsAnEarlyCleanup() {
    let cleanup = EarlyCleanup()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(!cleanup.isDue(now: now, freeSpace: { EarlyCleanup.threshold }))
    #expect(!cleanup.isDue(now: now, freeSpace: { nil }))
    #expect(!cleanup.isDue(now: now, freeSpace: { -1 }))
    #expect(cleanup.isDue(now: now, freeSpace: { 0 }))
    #expect((EarlyCleanup.freeSpace(in: FileManager.default.temporaryDirectory) ?? 0) > 0)
}

@Test func anEarlyCleanupIsDueAgainAfterTheClockMovesBack() {
    var cleanup = EarlyCleanup()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    cleanup.markRun(at: now)
    #expect(!cleanup.isDue(now: now.addingTimeInterval(60), freeSpace: { 0 }))
    #expect(cleanup.isDue(now: now.addingTimeInterval(-60), freeSpace: { 0 }))
}

@Test func aShortDipInSpaceDeletesOnlyWhatIsPastItsDate() throws {
    let store = try Store()
    defer { store.remove() }
    let old = try store.video(daysAgo: 20)
    let kept = try Set((0..<10).map { try store.video(daysAgo: 2 + Double($0)) })
    try store.text(daysAgo: 100)
    try store.text(daysAgo: 5)
    let dip: @Sendable (URL) -> Int64? = { _ in 1_000_000 }

    let preview = try store.job(.early, freeSpace: dip).run(now: store.now, dryRun: true)
    #expect(preview.videoSegments.map(\.file) == [old])
    #expect(preview.budget == nil)

    let early = try store.job(.early, freeSpace: dip).run(now: store.now)

    #expect(early.budget == nil && early.problems.isEmpty)
    #expect(early.videoSegments.map(\.file) == [old])
    #expect(early.textRecords == 0)
    #expect(try store.rows() == kept)
    #expect(try store.database.moments.count() == 2)

    let scheduled = try store.job(.regular, freeSpace: dip).run(now: store.now)
    #expect(scheduled.budget?.videoSegments.isEmpty == false)
    #expect(scheduled.textRecords == 1)
}

@Test func anEarlyCleanupSendsOnlyExpiredRecordingsToGoogleDrive() async throws {
    let store = try Store()
    defer { store.remove() }
    let old = try store.video(daysAgo: 20)
    let kept = try Set((0..<10).map { try store.video(daysAgo: 2 + Double($0)) })
    let drive = ScriptedDrive([(200, nil, #"{"files":[]}"#), (500, nil, "")])
    let archiver = MediaArchiver(
        drive: DriveClient(transport: drive, accessToken: { "t" }),
        mediaFolder: store.media
    )

    let result = try await archiver.offload(
        store.job(.early, freeSpace: { _ in 0 }),
        now: store.now
    )

    #expect(result.archive.errors.count == 1)
    #expect(drive.calls.count == 2)
    #expect(result.archive.offloaded.isEmpty)
    #expect(result.retention.budget == nil)
    #expect(try store.rows() == kept.union([old]))
}

@Test func anEarlyCleanupLeavesADamagedRecentRecordingToTheRegularOne() throws {
    let store = try Store()
    defer { store.remove() }
    let recent = try store.files.write(
        Data(repeating: 2, count: 1_000),
        kind: .video,
        startedAt: Date(),
        fileExtension: "mp4"
    )
    _ = try store.database.video.insertSegment(
        VideoSegment(
            displayID: 1,
            file: recent,
            startedAt: Date().addingTimeInterval(-120),
            endedAt: Date().addingTimeInterval(-60),
            bytes: 900_000,
            width: 2,
            height: 2
        )
    )

    _ = try store.job(.early, freeSpace: { _ in 0 }).run(now: Date())
    #expect(try store.rows() == [recent])

    _ = try store.job(.regular, freeSpace: { _ in 0 }).run(now: Date())
    #expect(try store.rows().isEmpty)
}

@Test func theRegularCleanupAlwaysGoesFirstAndKeepsItsOwnTimes() {
    var schedule = CleanupSchedule()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var runs: [String] = []
    for minute in stride(from: 0.0, through: 12 * 60, by: 1) {
        let kind = schedule.start(now: start.addingTimeInterval(minute * 60), freeSpace: { 0 })
        if let kind { runs.append("\(kind) \(Int(minute))") }
    }
    let early = [60, 120, 180, 240, 300, 420, 480, 540, 600, 660].map { "early \($0)" }
    #expect(runs.filter { $0.hasPrefix("regular") } == ["regular 0", "regular 360", "regular 720"])
    #expect(runs.filter { $0.hasPrefix("early") } == early)
}

@Test func enoughSpaceLeavesOnlyTheRegularCleanups() {
    var schedule = CleanupSchedule()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let kinds = stride(from: 0.0, through: 12 * 60, by: 1).compactMap { minute in
        schedule.start(now: start.addingTimeInterval(minute * 60), freeSpace: { .max })
    }
    #expect(kinds == [.regular, .regular, .regular])
}

@Test func anEarlyCleanupLeavesTheMarkOfTheRegularOneAlone() throws {
    let store = try Store()
    defer { store.remove() }
    _ = try store.video(daysAgo: 20)
    let recent = try store.video(daysAgo: 3)
    var cleanups = CleanupSchedule()
    #expect(cleanups.start(now: store.now) { nil } == .regular)
    var regular = RetentionReport(
        policy: RetentionPolicy(videoDays: 14, audioDays: 30),
        dryRun: false
    )
    regular.budget = BudgetReport(budget: 90, before: 80, after: 80, deletesOldText: false)
    regular.budget?.localOnly = 1
    regular.budget?.newestDeleted = store.now
    cleanups.finished(regular, startedAt: store.now)
    let note = try #require(cleanups.limitNote)
    let mark = CleanupMark(at: store.now, used: 80)
    #expect(cleanups.mark == mark)

    let later = store.now.addingTimeInterval(3_600)
    #expect(cleanups.start(now: later) { 0 } == .early)
    let report = try store.job(.early) { _ in 0 }.run(now: later)
    cleanups.finished(report, startedAt: later)

    #expect(report.videoSegments.count == 1 && report.budget == nil)
    #expect(try store.rows() == [recent])
    #expect(cleanups.mark == mark && cleanups.limitNote == note)
}

@Test func anEarlyCleanupNeverHidesWhatTheRegularOneFound() {
    let policy = RetentionPolicy(videoDays: 14, audioDays: 30)
    var full = RetentionReport(policy: policy, dryRun: false)
    full.problems = ["old text: database or disk is full"]
    full.ranOutOfSpace = true
    let fine = RetentionReport(policy: policy, dryRun: false)
    var stuck = fine
    stuck.fileErrors = ["one file: not permitted"]

    var results = CleanupResults()
    #expect(results.status == nil && !results.needsSpace)
    results.record(full, from: .regular)
    results.record(fine, from: .early)
    #expect(results.needsSpace && results.status == full.summary)

    results.record(fine, from: .regular)
    #expect(!results.needsSpace && results.status == fine.summary)
    results.record(stuck, from: .early)
    #expect(!results.needsSpace && results.status == stuck.summary)
    results.record(full, from: .early)
    #expect(results.needsSpace && results.status == full.summary)
    results.record(fine, from: .early)
    #expect(!results.needsSpace && results.status == fine.summary)

    results.record(CocoaError(.fileWriteOutOfSpace), from: .early)
    #expect(results.needsSpace && results.status?.hasPrefix("failed: ") == true)
    results.record(fine, from: .regular)
    #expect(!results.needsSpace && results.status == fine.summary)
}

@Test func anEarlyCleanupLeavesRecentPicturesOfRecallsOwnWindows() throws {
    let store = try Store()
    defer { store.remove() }
    let start = store.now.addingTimeInterval(-8 * 24 * 60 * 60)
    let copy = Moment(
        timestamp: start,
        appName: "Recall",
        bundleID: OwnApp.bundleID,
        windowTitle: "copy",
        text: "copy",
        source: .accessibility
    )
    try store.database.moments.insert(copy)
    let file = try store.files.write(
        Data(repeating: 3, count: 1_000),
        kind: .video,
        startedAt: start,
        fileExtension: "mp4"
    )
    _ = try store.database.insertVideo(
        VideoSegment(
            displayID: 1,
            file: file,
            startedAt: start,
            endedAt: start.addingTimeInterval(5),
            bytes: 1_000,
            width: 2,
            height: 2
        ),
        frames: [PendingFrame(capturedAt: start, offsetMilliseconds: 0)],
        showing: [copy.id]
    )

    let early = store.job(.early, freeSpace: { _ in 0 })
    #expect(try early.run(now: store.now, dryRun: true).videoSegments.isEmpty)
    _ = try early.run(now: store.now)
    #expect(try store.rows() == [file])

    let regular = try store.job(.regular, freeSpace: { _ in 100_000_000_000 }).run(now: store.now)
    #expect(regular.videoSegments.map(\.file) == [file])
    #expect(try store.rows().isEmpty)
}
