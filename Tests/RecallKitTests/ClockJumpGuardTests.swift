import Foundation
import RecallCore
import Testing

@testable import RecallKit
@testable import RecallStorage

let clockDay: TimeInterval = 24 * 60 * 60

struct ClockLeft: Equatable, CustomStringConvertible {
    var video = 0
    var newVideo = 0
    var sound = 0
    var newSound = 0
    var text = 0
    var newText = 0
    var pins = 0

    var description: String {
        "video \(video) (last day \(newVideo)) sound \(sound) (last day \(newSound)) "
            + "text \(text) (last day \(newText)) pins \(pins)"
    }
}

struct ClockHistory {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-clock-jump-\(UUID().uuidString)")
    let truth = Date(timeIntervalSince1970: 1_800_000_000)
    let keyStore: InMemoryKeyStore
    let database: RecallDatabase
    let files: EncryptedFileStore

    init(ages: [Double] = [0.04, 0.5, 0.95, 2, 5, 10, 13, 20, 29, 45, 60, 80, 89]) throws {
        keyStore = InMemoryKeyStore()
        database = try RecallDatabase.open(in: folder, keyStore: keyStore)
        files = try EncryptedFileStore(
            dataDirectory: folder,
            key: DatabaseKey.random(),
            playbackFolder: folder.appendingPathComponent("playback")
        )
        for age in ages {
            let at = truth.addingTimeInterval(-age * clockDay)
            try text(at)
            if age < 30 { try sound(at) }
            if age < 14 { try video(at) }
        }
        try database.pins.insert(
            Pin(
                time: truth.addingTimeInterval(-2 * clockDay),
                app: "Notes",
                title: "kept on purpose"
            )
        )
    }

    func text(_ at: Date) throws {
        try database.moments.insert(
            Moment(
                timestamp: at,
                appName: "Notes",
                bundleID: "com.apple.Notes",
                windowTitle: "Notes",
                text: "made up text",
                source: .accessibility
            )
        )
    }

    func sound(_ at: Date) throws {
        let file = try files.write(
            Data(repeating: 1, count: 1_000),
            kind: .audio,
            startedAt: at,
            fileExtension: "m4a"
        )
        try database.audioSegments.insert(
            AudioSegment(
                stream: .mic,
                file: file,
                startedAt: at,
                endedAt: at.addingTimeInterval(60),
                bytes: 1_000
            )
        )
    }

    func video(_ at: Date) throws {
        let file = try files.write(
            Data(repeating: 2, count: 300_000),
            kind: .video,
            startedAt: at,
            fileExtension: "mp4"
        )
        _ = try database.video.insertSegment(
            VideoSegment(
                displayID: 1,
                file: file,
                startedAt: at,
                endedAt: at.addingTimeInterval(60),
                bytes: 300_000,
                width: 2,
                height: 2
            )
        )
    }

    func left() throws -> ClockLeft {
        let recent = truth.addingTimeInterval(-clockDay)
        let video = try database.video.segments(from: .distantPast, to: .distantFuture)
        let sound = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        let text = try database.moments.moments(from: .distantPast, to: .distantFuture)
        let present = (video.map(\.file) + sound.map(\.file)).allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        #expect(present)
        return ClockLeft(
            video: video.count,
            newVideo: video.filter { $0.startedAt > recent }.count,
            sound: sound.count,
            newSound: sound.filter { $0.startedAt > recent }.count,
            text: text.count,
            newText: text.filter { $0.timestamp > recent }.count,
            pins: try database.pins.newest().count
        )
    }

    func restartedApp(_ policy: RetentionPolicy? = nil) throws -> ClockApp {
        app(policy, on: try RecallDatabase.open(in: folder, keyStore: keyStore))
    }

    func app(_ policy: RetentionPolicy? = nil, on other: RecallDatabase? = nil) -> ClockApp {
        ClockApp(
            job: RetentionJob(
                database: other ?? database,
                mediaFolder: MediaFolder(dataDirectory: folder),
                policy: policy ?? .resolve(config: RecallConfig(), hardware: .heavy),
                freeSpace: { _ in 500_000_000_000 }
            ),
            dates: CleanupDates(dataDirectory: folder)
        )
    }

    var datesFile: URL { folder.appendingPathComponent(CleanupDates.fileName) }

    func at(_ days: Double) -> Date { truth.addingTimeInterval(days * clockDay) }

    func file(_ url: URL, changed: Date) throws -> URL {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data([1]).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: changed],
            ofItemAtPath: url.path
        )
        return url
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: EncryptedFileStore.playbackFolder(for: folder))
    }
}

struct ClockApp {
    let job: RetentionJob
    let dates: CleanupDates
    var schedule = RetentionSchedule()
    var jump: DateJump?

    @discardableResult
    mutating func timer(clock: Date) throws -> Bool {
        let isDue = schedule.isDue(now: clock)
        guard isDue || jump != nil else { return false }
        if isDue { schedule.markRun(at: clock) }
        jump = try job.dateJump(by: dates, now: clock, tidies: isDue)
        guard jump == nil else { return false }
        schedule.markRun(at: clock)
        _ = try job.run(now: clock)
        return true
    }

    mutating func sayTheDateIsRight(clock: Date) throws {
        let asked = try #require(jump)
        #expect(dates.confirm(asked, now: clock))
        jump = nil
        schedule.runSoon()
    }
}

private let quarter = 0.25 * clockDay

@Test(arguments: [3.0, 14.5, 31.0, 91.0, 365.0])
func nothingIsDeletedWhenTheClockJumpsAhead(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    try app.timer(clock: history.truth.addingTimeInterval(5 + days * clockDay))

    #expect(try history.left() == before)
}

@Test func nothingIsLostWhenTheClockIsPutRightWithinTheDay() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<3 {
        let passed = Double(step) * quarter + 5
        try app.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }
    try app.timer(clock: history.truth.addingTimeInterval(3 * quarter))

    #expect(try history.left() == before)
}

@Test func restartsWhileTheClockIsWrongLoseNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<3 {
        var restarted = try history.restartedApp()
        let passed = Double(step) * quarter + 5
        try restarted.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }
    var last = try history.restartedApp()
    try last.timer(clock: history.truth.addingTimeInterval(3 * quarter))

    #expect(try history.left() == before)
}

@Test func recordingUnderTheWrongDateDoesNotEndTheWait() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.truth.addingTimeInterval(365 * clockDay)
    for step in 0..<4 {
        try history.text(wrong.addingTimeInterval(Double(step) * quarter))
        var restarted = try history.restartedApp()
        try restarted.timer(clock: wrong.addingTimeInterval(Double(step) * quarter + 5))
    }

    let left = try history.left()
    #expect(left.video == before.video && left.sound == before.sound)
    #expect(left.text == before.text + 4 && left.pins == before.pins)
}

@Test func aClockThatStaysWrongDeletesNothingWithoutAnAnswer() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)

    for step in 0..<40 {
        let passed = Double(step) * quarter + 5
        try app.timer(clock: history.truth.addingTimeInterval(365 * clockDay + passed))
    }

    #expect(try history.left() == before)
}

@Test func theStorageLimitKeepsTheLastDayWhenTheClockIsAhead() throws {
    let history = try ClockHistory(ages: [0.04, 0.3, 0.6, 0.95])
    defer { history.remove() }
    let policy = RetentionPolicy(
        videoDays: 14,
        audioDays: 30,
        textDays: 90,
        budgetBytes: 1_000_000
    )
    var app = history.app(policy)
    try app.timer(clock: history.truth)
    #expect(try history.left().newVideo == 4)

    try app.timer(clock: history.truth.addingTimeInterval(3 * clockDay))

    #expect(try history.left().newVideo == 4)
}

@Test func controlOldRecordingsStillGoWhenTheClockIsRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    for step in 0...80 {
        let now = history.truth.addingTimeInterval(Double(step) * quarter)
        try history.text(now)
        try app.timer(clock: now)
    }

    let left = try history.left()
    #expect(left.video == 0)
    #expect(left.sound == 6)
    #expect(app.jump == nil)
}

@Test func controlAMacThatWasReallyOffCleansUpOnceTheDateIsConfirmed() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    var back = try history.restartedApp()
    let returned = history.truth.addingTimeInterval(120 * clockDay)
    try back.timer(clock: returned)
    try back.sayTheDateIsRight(clock: returned)
    for step in 1...8 {
        try back.timer(clock: returned.addingTimeInterval(Double(step) * quarter))
    }

    #expect(try history.left() == ClockLeft())
}

@Test func aWrongDatePutRightAfterTenDaysEndsTheWaitByItself() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<40 {
        try app.timer(clock: history.at(365).addingTimeInterval(Double(step) * quarter + 5))
    }
    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 365)
    #expect(try history.left() == before)

    let ran = try app.timer(clock: history.at(10))

    #expect(ran)
    #expect(app.jump == nil)
    let left = try history.left()
    #expect(left.video == 4)
    #expect(left.sound == 8)
}

@Test func theWaitEndsByItselfAfterARestartWithTheRightDate() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<4 {
        try app.timer(clock: history.at(365).addingTimeInterval(Double(step) * quarter))
    }
    #expect(app.jump?.asks == true)

    var restarted = try history.restartedApp()
    try restarted.timer(clock: history.at(1))

    #expect(restarted.jump == nil)
    #expect(try history.left().video == before.video)
}

@Test func aDatePutBackOnlyHalfwayKeepsEverything() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(365))
    for step in 0..<8 {
        try app.timer(clock: history.at(100).addingTimeInterval(Double(step) * quarter))
    }

    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 100)
    #expect(try history.left() == before)
}

@Test(arguments: [false, true])
func afterFiveDaysAwayRecallWaitsADayAndAsksNothing(restarts: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    if restarts { app = try history.restartedApp() }

    for hour in 0..<24 {
        let ran = try app.timer(clock: history.at(5).addingTimeInterval(Double(hour) * 3_600))
        #expect(!ran)
        #expect(app.jump?.asks == false)
        #expect(app.jump?.days == 5)
    }
    #expect(try history.left() == before)
    let ran = try app.timer(clock: history.at(6))

    #expect(ran)
    #expect(app.jump == nil)
    #expect(try history.left().video == 5)
}

@Test func aSecondJumpStartsTheWaitAgain() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(3))
    try app.timer(clock: history.at(3).addingTimeInterval(600))
    let ran = try app.timer(clock: history.at(6))

    #expect(!ran)
    #expect(app.jump?.since == history.at(6))
    #expect(try history.left() == before)
}

@Test func smallClockCorrectionsDoNotStartTheWaitAgain() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    for minute in 0..<1_440 {
        let slip = minute.isMultiple(of: 2) ? 0.0 : -61.0
        let clock = history.at(4).addingTimeInterval(Double(minute) * 60 + 120 + slip)
        try app.timer(clock: clock)
        #expect(app.jump != nil)
    }
    let ran = try app.timer(clock: history.at(5).addingTimeInterval(300))

    #expect(ran)
}

@Test(arguments: [(14, 5.0, false), (14, 7.5, true), (7, 2.5, false), (7, 3.5, true)])
func howFarAheadBeforeRecallAsks(videoDays: Int, ahead: Double, asks: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app(RetentionPolicy(videoDays: videoDays, audioDays: 30, textDays: 90))
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(ahead))

    #expect(app.jump?.asks == asks)
}

@Test func upToTwoDaysAheadRecallCleansUpAsUsual() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    let ran = try app.timer(clock: history.at(1.9))

    #expect(ran)
    #expect(app.jump == nil)
}

@Test func recallAsksBeforeAPinWouldGo() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    try history.database.pins.insert(Pin(time: history.at(-87), app: "Notes", title: "old pin"))
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<8 {
        try app.timer(clock: history.at(4).addingTimeInterval(Double(step) * quarter))
    }

    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 4)
    #expect(try history.left() == before)
}

@Test func theAnswerCountsOnlyForTheJumpItWasAskedAbout() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(10))
    let asked = try #require(app.jump)

    #expect(!app.dates.confirm(asked, now: history.at(365)))
    try app.timer(clock: history.at(365))
    #expect(!app.dates.confirm(asked, now: history.at(365)))

    #expect(app.jump?.days == 365)
    #expect(try history.left() == before)
}

@Test func theFileHoldsTwoDatesAndNothingElse() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    func saved() throws -> [String: Any] {
        let data = try Data(contentsOf: history.datesFile)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    try app.timer(clock: history.truth)
    #expect(try Set(saved().keys) == ["version", "lastSeen"])
    try app.timer(clock: history.at(30))
    #expect(try Set(saved().keys) == ["version", "lastSeen", "waitingSince"])
    #expect(try saved()["lastSeen"] as? String == history.truth.ISO8601Format())
    #expect(try saved()["waitingSince"] as? String == history.at(30).ISO8601Format())
}

private let badFiles: [String?] = [
    nil, "", "not a date", "{}", #"{"version": 1}"#, #"{"version": 1, "lastSeen": 5}"#,
    #"{"version": 1, "lastSeen": "2099-01-01T00:00:00Z"}"#,
]

@Test(arguments: badFiles)
func aMissingOrDamagedFileKeepsEverythingWhenTheDateIsWrong(text: String?) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    if let text { try Data(text.utf8).write(to: history.datesFile) }
    var app = history.app()
    for step in 0..<8 {
        try app.timer(clock: history.at(365).addingTimeInterval(Double(step) * quarter))
    }

    #expect(app.jump?.asks == true)
    #expect(try history.left() == before)
}

@Test(arguments: badFiles)
func aMissingOrDamagedFileChangesNothingWhenTheDateIsRight(text: String?) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    if let text { try Data(text.utf8).write(to: history.datesFile) }
    var app = history.app()

    let ran = try app.timer(clock: history.truth)

    #expect(ran)
    #expect(app.jump == nil)
}

@Test func aFileFromANewerRecallStillCounts() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    let seen = history.truth.ISO8601Format()
    try Data(#"{"version": 9, "lastSeen": "\#(seen)", "more": [1]}"#.utf8)
        .write(to: history.datesFile)
    try history.text(history.at(20))
    var app = history.app()
    try app.timer(clock: history.at(20))

    #expect(app.jump?.days == 20)
    #expect(try history.left().video == before.video)
}

@Test func aFileThatCannotBeWrittenDeletesNothingUntilTheAnswer() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    _ = try history.file(
        history.datesFile.appendingPathComponent("in-the-way"),
        changed: history.truth
    )
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(120))
    var restarted = try history.restartedApp()
    for step in 1..<8 {
        try restarted.timer(clock: history.at(120).addingTimeInterval(Double(step) * quarter))
    }
    #expect(restarted.jump?.asks == true)
    #expect(try history.left() == before)

    let answered = history.at(122)
    try restarted.sayTheDateIsRight(clock: answered)
    let ran = try restarted.timer(clock: answered)
    #expect(ran)
    #expect(try history.left() == ClockLeft())
}

@Test func aNewHistoryHasNothingToWaitFor() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    try history.database.pins.delete(from: .distantPast, to: .distantFuture)
    var app = history.app()
    let ran = try app.timer(clock: history.at(500))

    #expect(ran)
    #expect(app.jump == nil)
}

@Test func aHistoryOfOnlyPinsWaitsToo() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    var app = history.app()
    let ran = try app.timer(clock: history.at(500))

    #expect(!ran)
    #expect(try history.left().pins == 1)
}

@Test func upgradeBackupsAndCopiesInUseWaitToo() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let stamp = DatabaseUpgrade.stamp(history.at(-2))
    let backup = try history.file(
        history.folder.appendingPathComponent("recall.db-backup-\(stamp)"),
        changed: history.at(-2)
    )
    let playback = EncryptedFileStore.playbackFolder(for: history.folder)
    let copy = try history.file(
        playback.appendingPathComponent("copy.mov"),
        changed: history.at(-0.001)
    )
    let unsaved = try history.file(
        history.folder.appendingPathComponent("media/video/unsaved.mov"),
        changed: history.at(-0.001)
    )
    var app = history.app()
    try app.timer(clock: history.truth)
    let kept = [backup, copy, unsaved]
    func left() -> [URL] { kept.filter { FileManager.default.fileExists(atPath: $0.path) } }
    #expect(left() == kept)

    for step in 0..<8 {
        try app.timer(clock: history.at(30).addingTimeInterval(Double(step) * quarter))
    }
    #expect(left() == kept)

    try app.timer(clock: history.at(2))
    #expect(left().contains(backup))
    try app.timer(clock: history.at(3.9))
    try app.timer(clock: history.at(5.8))
    #expect(!left().contains(backup))
}

@Test func deletingByHandAndClearingItsFilesDoNotWait() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.at(30)
    let older = try history.file(
        history.folder.appendingPathComponent("media/video/left-behind.mov"),
        changed: history.at(-3)
    )
    try app.timer(clock: wrong)
    #expect(app.jump?.asks == true)
    try history.text(wrong.addingTimeInterval(60))
    let newer = try history.file(
        history.folder.appendingPathComponent("media/video/left-later.mov"),
        changed: wrong.addingTimeInterval(120)
    )

    try RecentDeleter(
        database: history.database,
        mediaFolder: MediaFolder(dataDirectory: history.folder)
    ).deleteLast(minutes: 5, now: wrong.addingTimeInterval(180))
    #expect(try history.left() == before)

    try app.timer(clock: wrong.addingTimeInterval(quarter))
    #expect(!FileManager.default.fileExists(atPath: older.path))
    #expect(!FileManager.default.fileExists(atPath: newer.path))
    #expect(app.jump?.asks == true)
    #expect(try history.left() == before)
}

@Test func theQuestionCountsWhatAnAnswerWouldDelete() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let app = history.app()
    let old = try app.job.oldRecordings(now: history.at(365))
    #expect(old == OldRecordings(videos: 7, sounds: 9, texts: 13, pins: 1))
    let list = old.list(locale: Locale(identifier: "en_US"))
    #expect(list == "7 videos, 9 sound recordings, 13 texts and 1 pin")
    #expect(try app.job.oldRecordings(now: history.truth).list() == nil)
    #expect(try history.left().video == 7)
}
