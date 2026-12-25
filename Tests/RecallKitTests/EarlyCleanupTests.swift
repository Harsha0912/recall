import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

private let full = StorageError.sqlite(code: 13, message: "database or disk is full")
private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let minute: TimeInterval = 60

private struct Store {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-early-cleanup-\(UUID().uuidString)")
    let database: RecallDatabase
    let policy = RetentionPolicy(
        videoDays: 14,
        audioDays: 30,
        textDays: 90,
        budgetBytes: 1,
        deletesOldTextWhenFull: true
    )

    init() throws {
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        try HistoryStart.mark(database.fileURL, at: daysAgo(9_000))
    }

    func daysAgo(_ days: Double) -> Date { start.addingTimeInterval(-days * 24 * 60 * minute) }

    func url(_ file: String) -> URL { folder.appendingPathComponent(file) }

    func isThere(_ file: String) -> Bool {
        FileManager.default.fileExists(atPath: url(file).path)
    }

    func video(_ days: Double) throws -> String {
        let at = daysAgo(days)
        let path = MediaFolder(dataDirectory: folder)
            .newRelativePath(kind: .video, date: at, fileExtension: "mp4")
        try FileManager.default.createDirectory(
            at: url(path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 7, count: 10_000).write(to: url(path))
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: at,
                endedAt: at.addingTimeInterval(minute),
                bytes: 10_000,
                width: 2,
                height: 2
            )
        )
        return path
    }

    func ownWindow(_ days: Double) throws -> String {
        let at = daysAgo(days)
        let copy = Moment(
            timestamp: at,
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "Search",
            text: "a list",
            source: .accessibility
        )
        try database.moments.insert(copy)
        let path = MediaFolder(dataDirectory: folder)
            .newRelativePath(kind: .video, date: at, fileExtension: "mp4")
        try FileManager.default.createDirectory(
            at: url(path).deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(repeating: 7, count: 10_000).write(to: url(path))
        _ = try database.insertVideo(
            VideoSegment(
                displayID: 1,
                file: path,
                startedAt: at,
                endedAt: at.addingTimeInterval(5),
                bytes: 10_000,
                width: 2,
                height: 2
            ),
            frames: [PendingFrame(capturedAt: at, offsetMilliseconds: 0)],
            showing: [copy.id]
        )
        return path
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

    func job(isEarly: Bool = true) -> RetentionJob {
        var job = RetentionJob(
            database: database,
            mediaFolder: MediaFolder(dataDirectory: folder),
            policy: policy,
            freeSpace: { _ in 0 }
        )
        job.isEarly = isEarly
        return job
    }

    func rows() throws -> Set<String> { try database.mediaFilePaths() }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private struct Clock {
    var timer = CleanupTimer()

    mutating func turn(at now: Date) throws -> CleanupTimer.Turn {
        let turn = timer.start(now: now, freeSpace: { 0 })
        return try #require(turn)
    }

    mutating func cleans(_ turn: CleanupTimer.Turn, at now: Date, jump: DateJump? = nil) -> Bool {
        timer.mayClean(turn, after: jump, now: now)
    }

    mutating func cleaned(at now: Date) throws -> CleanupTimer.Turn {
        let turn = try turn(at: now)
        let cleans = cleans(turn, at: now)
        #expect(cleans)
        return turn
    }
}

private func turns(for hours: Int, free: Int64?) -> [String] {
    var timer = CleanupTimer()
    var turns: [String] = []
    for count in 0...(hours * 60) {
        let now = start.addingTimeInterval(Double(count) * minute)
        guard let turn = timer.start(now: now, freeSpace: { free }),
            timer.mayClean(turn, after: nil, now: now)
        else { continue }
        turns.append("\(turn.isEarly ? "early" : "normal") \(count)")
    }
    return turns
}

@Test func lowSpaceCleansOnceAnHourBetweenTheNormalCleanups() {
    let early = [60, 120, 180, 240, 300].map { "early \($0)" }
    #expect(turns(for: 6, free: 0) == ["normal 0"] + early + ["normal 360"])
    #expect(turns(for: 1, free: CleanupTimer.lowSpace - 1) == ["normal 0", "early 60"])
}

@Test(arguments: [CleanupTimer.lowSpace, .max, -1, nil])
func enoughOrUnknownSpaceLeavesOnlyTheNormalCleanups(free: Int64?) {
    #expect(turns(for: 6, free: free) == ["normal 0", "normal 360"])
}

@Test func anEarlyCleanupWaitsForTheDateLikeANormalOne() throws {
    var clock = Clock()
    _ = try clock.cleaned(at: start)

    let later = start.addingTimeInterval(60 * minute)
    let jump = DateJump(days: 20, since: later, wait: .aDay)
    let early = try clock.turn(at: later)
    let earlyCleans = clock.cleans(early, at: later, jump: jump)
    #expect(early.isEarly && !earlyCleans)

    for count in 1...120 {
        let now = later.addingTimeInterval(Double(count) * minute)
        let turn = try clock.turn(at: now)
        let cleans = clock.cleans(turn, at: now, jump: jump)
        #expect(!turn.isEarly && !cleans)
    }

    let settled = try clock.cleaned(at: later.addingTimeInterval(121 * minute))
    #expect(!settled.isEarly)
}

@Test func anEarlyCleanupLeavesTheTimesAndSizesOfTheNormalOneAlone() throws {
    let store = try Store()
    defer { store.remove() }
    _ = try store.video(20)
    var clock = Clock()
    _ = try clock.cleaned(at: start)
    var normal = RetentionReport(policy: store.policy, dryRun: false)
    normal.budget = BudgetReport(budget: 90, before: 80, after: 80, deletesOldText: false)
    clock.timer.finished(normal, startedAt: start)
    let before = clock.timer.cleanups
    #expect(before.mark == CleanupMark(at: start, used: 80))

    let later = start.addingTimeInterval(60 * minute)
    let early = try clock.cleaned(at: later)
    #expect(early.isEarly)
    clock.timer.finished(try store.job().run(now: later), startedAt: later)

    #expect(clock.timer.cleanups == before)
}

@Test func anEarlyCleanupDeletesOnlyRecordingsPastTheirDate() throws {
    let store = try Store()
    defer { store.remove() }
    let old = try store.video(20)
    let kept = try (2..<12).map { try store.video(Double($0)) }
    let copy = "recall.db-backup-\(DatabaseUpgrade.stamp(store.daysAgo(20)))"
    try Data([1]).write(to: store.url(copy))
    try store.text(100)
    try store.text(5)

    let preview = try store.job().run(now: start, dryRun: true)
    #expect(preview.videoSegments.map(\.file) == [old])
    #expect(preview.budget == nil && preview.textRecords == 0)

    let early = try store.job().run(now: start)

    #expect(early.videoSegments.map(\.file) == [old])
    #expect(early.budget == nil && early.textRecords == 0 && early.backups.isEmpty)
    #expect(early.fileErrors.isEmpty && early.policy == store.policy)
    #expect(try store.rows() == Set(kept))
    #expect(!store.isThere(old) && kept.allSatisfy(store.isThere))
    #expect(store.isThere(copy))
    #expect(try store.database.moments.count() == 2)

    let normal = try store.job(isEarly: false).run(now: start)

    #expect(normal.textRecords > 0 && normal.backups == [copy])
    #expect(normal.budget?.videoSegments.isEmpty == false)
}

@Test func anEarlyCleanupMakesRoomOnAFullDisk() throws {
    let store = try Store()
    defer { store.remove() }
    let old = try store.video(20)
    let kept = try (2..<12).map { try store.video(Double($0)) }
    try store.text(100)
    var job = store.job()
    job.beforeDeleting = { _ in if store.isThere(old) { throw full } }

    let report = try job.run(now: start)

    #expect(report.madeRoom && report.budget == nil)
    #expect(try store.rows() == Set(kept))
    #expect(!store.isThere(old) && kept.allSatisfy(store.isThere))
    #expect(try store.database.moments.count() == 1)
}

@Test func anEarlyCleanupDeletesNothingWhileTheOldDriveArchiveIsOn() throws {
    let store = try Store()
    defer { store.remove() }
    let old = try store.video(20)
    try GoogleDriveSwitch.set(true, in: store.folder)

    let report = try store.job().runUnlessHeld(now: start)

    #expect(report.isHeld && report.videoSegments.isEmpty)
    #expect(try store.rows() == [old] && store.isThere(old))
}

@Test func onlyAnEarlyTurnGetsAnEarlyJob() throws {
    let store = try Store()
    defer { store.remove() }
    let job = store.job(isEarly: false)
    var timer = CleanupTimer()
    var kinds: [Bool] = []
    for count in 0...360 {
        let now = start.addingTimeInterval(Double(count) * minute)
        guard let turn = timer.start(now: now, freeSpace: { 0 }) else { continue }
        guard let given = timer.job(job, for: turn, after: nil, now: now) else { continue }
        kinds.append(given.isEarly)
    }
    #expect(kinds == [false, true, true, true, true, true, false])

    let late = start.addingTimeInterval(420 * minute)
    let started = timer.start(now: late, freeSpace: { 0 })
    let jump = DateJump(days: 20, since: late, wait: .aDay)
    let held = timer.job(job, for: try #require(started), after: jump, now: late)
    #expect(held == nil)
}

@Test func theStatusNeverHidesWhatWentWrong() throws {
    let store = try Store()
    defer { store.remove() }
    var clock = Clock()
    let normal = try clock.cleaned(at: start)
    let early = try clock.cleaned(at: start.addingTimeInterval(60 * minute))
    var good = RetentionReport(policy: store.policy, dryRun: false)
    good.textRecords = 4
    var soon = RetentionReport(policy: store.policy, dryRun: false)
    soon.isEarly = true
    var stuck = soon
    stuck.fileErrors = ["one", "two"]
    var held = good
    held.isHeld = true

    #expect(!soon.summary.contains("text records"))
    #expect(stuck.summary.hasSuffix("Not everything worked: 2 problems."))

    let lines = [
        clock.timer.statusLine(for: soon, after: early),
        clock.timer.statusLine(for: good, after: normal),
        clock.timer.statusLine(for: soon, after: early),
        clock.timer.statusLine(for: stuck, after: early),
        clock.timer.statusLine(for: full, after: early),
        clock.timer.statusLine(for: soon, after: early),
        clock.timer.statusLine(for: full, after: normal),
        clock.timer.statusLine(for: soon, after: early),
        clock.timer.statusLine(for: full, after: early),
        clock.timer.statusLine(for: held, after: normal),
        clock.timer.statusLine(for: soon, after: early),
    ]

    #expect(
        lines == [
            soon.summary, good.summary, good.summary, good.summary + " " + stuck.summary,
            good.summary + " Early cleanup failed: \(full)", good.summary, "failed: \(full)",
            "failed: \(full). " + soon.summary,
            "failed: \(full). Early cleanup failed: \(full)",
            held.summary, soon.summary,
        ]
    )
}

@Test func recordingsOfRecallsOwnWindowsKeepTheirShorterTime() throws {
    let store = try Store()
    defer { store.remove() }
    let recent = try store.ownWindow(5)
    let old = try store.ownWindow(10)
    let other = try store.video(10)

    let report = try store.job().run(now: start)

    #expect(report.videoSegments.map(\.file) == [old])
    #expect(try store.rows() == [recent, other])
    #expect(try store.database.moments.count() == 2)
}

@Test func freeSpaceIsReadFromTheDisk() {
    let folder = FileManager.default.temporaryDirectory
    #expect((RetentionJob.freeSpace(in: folder) ?? 0) > 0)
    #expect(RetentionJob.freeSpace(in: folder.appendingPathComponent(UUID().uuidString)) == nil)
}
