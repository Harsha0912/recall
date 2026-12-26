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
        try FileManager.default.setAttributes(
            [.creationDate: truth.addingTimeInterval(-400 * clockDay)],
            ofItemAtPath: folder.appendingPathComponent(RecallDatabase.fileName).path
        )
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
        let files: [String] = video.map(\.file) + sound.map(\.file)
        let present = files.allSatisfy {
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

    func losingTheDatabase(copiedAt: Date? = nil) throws -> (new: RecallDatabase, files: [URL]) {
        let video = try database.video.segments(from: .distantPast, to: .distantFuture)
            .map { ($0.file, $0.endedAt) }
        let sound = try database.audioSegments.segments(from: .distantPast, to: .distantFuture)
            .map { ($0.file, $0.endedAt) }
        let all: [(String, Date)] = video + sound
        let kept = try all.map { file, ended in
            let url = folder.appendingPathComponent(file)
            try FileManager.default.setAttributes(
                [.creationDate: copiedAt ?? ended, .modificationDate: copiedAt ?? ended],
                ofItemAtPath: url.path
            )
            return url
        }
        for end in ["-wal", "-shm", ""] {
            let file = folder.appendingPathComponent(RecallDatabase.fileName + end)
            try? FileManager.default.removeItem(at: file)
        }
        try? FileManager.default.removeItem(at: datesFile)
        return (try RecallDatabase.open(in: folder, keyStore: keyStore), kept)
    }

    func restartedApp(_ policy: RetentionPolicy? = nil) throws -> ClockApp {
        app(policy, on: try RecallDatabase.open(in: folder, keyStore: keyStore))
    }

    func app(_ policy: RetentionPolicy? = nil, on other: RecallDatabase? = nil) -> ClockApp {
        ClockApp(
            job: RetentionJob(
                database: other ?? database,
                mediaFolder: MediaFolder(dataDirectory: folder),
                policy: policy
                    ?? .resolve(config: RecallConfig(dataDirectory: folder), hardware: .heavy),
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
    var retention = CleanupTimer()
    private var steady = CleanupDates.Steady.now

    init(job: RetentionJob, dates: CleanupDates) {
        self.job = job
        self.dates = dates
    }

    var jump: DateJump? { retention.jump }

    @discardableResult
    mutating func timer(clock: Date, after passed: TimeInterval = 5) throws -> Bool {
        steady += .seconds(passed)
        guard let turn = retention.start(now: clock) else { return false }
        let found = try job.dateJump(by: dates, now: clock, steady: steady, tidies: turn.cleans)
        guard retention.mayClean(turn, after: found, now: clock) else { return false }
        retention.finished(try job.run(now: clock), startedAt: clock)
        return true
    }

    mutating func minutes(_ count: Int, from clock: Date) throws -> Bool {
        var ran = false
        for minute in 1...count {
            if try timer(clock: clock + Double(minute) * 60, after: 60) { ran = true }
        }
        return ran
    }

    mutating func answer(_ asked: DateJump, clock: Date, after passed: TimeInterval = 5) -> Bool {
        steady += .seconds(passed)
        let accepted = dates.confirm(asked, now: clock, steady: steady)
        retention.answered(accepted)
        return accepted
    }
}

private let hour: TimeInterval = 3_600
private let quarter = 0.25 * clockDay

@Test(arguments: [3.0, 14.5, 31.0, 91.0, 365.0])
func nothingIsDeletedWhenTheClockJumpsAhead(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(days))

    #expect(app.jump?.asks == (days > 7))
    #expect(try history.left() == before)
}

@Test func nothingIsLostWhenTheClockIsPutRightWithinTheDay() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<3 {
        let passed = Double(step) * quarter
        try app.timer(clock: history.at(365) + passed, after: step == 0 ? 0 : quarter)
    }
    let ran = try app.timer(clock: history.truth + 3 * quarter, after: quarter)

    #expect(ran)
    #expect(app.jump == nil)
    #expect(try history.left() == before)
}

@Test func restartsWhileTheClockIsWrongLoseNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<4 {
        let clock = history.at(365) + Double(step) * quarter
        try history.text(clock)
        var restarted = try history.restartedApp()
        try restarted.timer(clock: clock + 5)
        #expect(restarted.jump?.asks == true)
        #expect(restarted.jump?.days == 365)
    }
    let left = try history.left()
    #expect(left.video == before.video && left.sound == before.sound)
    #expect(left.text == before.text + 4 && left.pins == before.pins)
}

@Test(arguments: [false, true])
func aWrongDatePutRightAfterTenDaysEndsTheWaitByItself(restarts: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 0..<40 {
        let clock = history.at(365) + Double(step) * quarter
        try app.timer(clock: clock, after: step == 0 ? 0 : quarter)
    }
    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 365)
    #expect(try history.left() == before)

    if restarts { app = try history.restartedApp() }
    let ran = try app.timer(clock: history.at(10), after: quarter)

    #expect(ran)
    #expect(app.jump == nil)
    let left = try history.left()
    #expect(left.video == 4)
    #expect(left.sound == 8)
}

@Test func aDatePutBackOnlyHalfwayKeepsEverything() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(365))
    for step in 0..<8 {
        let clock = history.at(100) + Double(step) * quarter
        try app.timer(clock: clock, after: step == 0 ? 5 : quarter)
    }

    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 100)
    #expect(try history.left() == before)
}

@Test func theStorageLimitKeepsTheLastDayWhenTheClockIsAhead() throws {
    let history = try ClockHistory(ages: [0.04, 0.3, 0.6, 0.95])
    defer { history.remove() }
    var app = history.app(
        RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90, budgetBytes: 1_000_000)
    )
    try app.timer(clock: history.truth)
    #expect(try history.left().newVideo == 4)
    try app.timer(clock: history.at(3))

    #expect(try history.left().newVideo == 4)
}

@Test func aCleanupHeldBackLeavesTheMarkOfTheLastOne() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app(
        RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90, budgetBytes: 1_000_000_000)
    )
    try app.timer(clock: history.truth)
    let mark = try #require(app.retention.cleanups.mark)
    #expect(mark.at == history.truth)

    for days in [3.0, 365.0] {
        let ran = try app.timer(clock: history.at(days), after: quarter)
        #expect(!ran)
        #expect(app.retention.cleanups.mark == mark)
    }

    let right = history.truth + 3 * quarter
    let ran = try app.timer(clock: right, after: quarter)
    #expect(ran)
    #expect(app.retention.cleanups.mark?.at == right)
}

@Test func oldRecordingsStillGoWhenTheClockIsRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    for step in 0...80 {
        let now = history.truth + Double(step) * quarter
        try history.text(now)
        try app.timer(clock: now, after: step == 0 ? 0 : quarter)
        #expect(app.jump == nil)
    }

    let left = try history.left()
    #expect(left.video == 0)
    #expect(left.sound == 6)
}

@Test(arguments: [5.0, 20.0])
func aMacThatSleptForDaysCleansUpMinutesLater(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(days), after: days * clockDay)
    #expect(app.jump?.wait == .afterSleep)
    #expect(try history.left() == before)
    let ran = try app.timer(clock: history.at(days) + 600, after: 600)

    #expect(ran)
    #expect(app.jump == nil)
    #expect(try history.left().video == (days == 5 ? 5 : 0))
}

@Test func afterFiveDaysOffRecallWaitsADayAndAsksNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    app = try history.restartedApp()
    for step in 0..<24 {
        let ran = try app.timer(clock: history.at(5) + Double(step) * hour, after: hour)
        #expect(!ran)
        #expect(app.jump?.asks == false)
        #expect(app.jump?.days == 5)
    }
    #expect(try history.left() == before)
    try app.timer(clock: history.at(6), after: hour)
    let ran = try app.minutes(10, from: history.at(6))

    #expect(ran)
    #expect(app.jump == nil)
    #expect(try history.left().video == 5)
}

@Test func aMacThatWasOffForMonthsCleansUpOnceTheDateIsConfirmed() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    var back = try history.restartedApp()
    for step in 0..<8 {
        try back.timer(clock: history.at(120) + Double(step) * quarter, after: quarter)
    }
    #expect(try history.left() == before)

    let asked = try #require(back.jump)
    let answered = history.at(120) + 7 * quarter + 30
    let accepted = back.answer(asked, clock: answered, after: 30)
    #expect(accepted)
    let ran = try back.timer(clock: answered + 5)
    #expect(ran)
    #expect(try history.left() == ClockLeft())
}

@Test func aWeekendWithTheMacOffAsksNothingOnASmallMac() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let policy = RetentionPolicy(videoDays: 7, audioDays: 30, textDays: 90)
    var app = history.app(policy)
    try app.timer(clock: history.truth)
    for day in [2.6, 3.6, 4.6, 5.6] {
        app = try history.restartedApp(policy)
        let ran = try app.timer(clock: history.at(day))
        #expect(ran == (day > 4))
        #expect(app.jump?.asks != true)
        let ranLater = try app.minutes(10, from: history.at(day))
        #expect(ranLater == (day == 3.6))
    }
}

@Test(arguments: [(7, 2.6, 3.9), (7, 2.6, 6.9), (14, 3.0, 7.9), (14, 6.9, 7.9)])
func aWrongDateAfterARealGapAsks(limit: Int, off: Double, wrong: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let policy = RetentionPolicy(videoDays: limit, audioDays: 30, textDays: 90)
    var app = history.app(policy)
    try app.timer(clock: history.truth)
    let before = try history.left()
    #expect(before.video == (limit < 14 ? 5 : 7))
    let opened = history.at(off)
    app = try history.restartedApp(policy)
    for minute in 0...30 {
        try app.timer(clock: opened + Double(minute) * 60, after: 60)
    }
    #expect(app.jump?.wait == .aDay)
    let kept = try history.left()
    #expect(kept == before)

    app = try history.restartedApp(policy)
    let start = opened + 1_800 + wrong * clockDay
    for minute in 0...120 {
        let ran = try app.timer(clock: start + Double(minute) * 60, after: 60)
        #expect(!ran)
        #expect(app.jump?.asks == true)
    }
    #expect(try history.left() == before)
}

@Test func aMacUsedOnceAWeekIsAskedEveryOtherWeek() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    var asked: [Int] = []
    for week in 1...6 {
        app = try history.restartedApp()
        let start = history.at(Double(week) * 7 - 0.1)
        for minute in 0...60 {
            let clock = start + Double(minute) * 60
            let ran = try app.timer(clock: clock, after: 60)
            #expect(!ran)
        }
        guard let jump = app.jump, jump.asks else { continue }
        asked.append(week)
        let answered = start + 3_605
        let accepted = app.answer(jump, clock: answered)
        let ran = try app.timer(clock: answered + 5)
        #expect(accepted && ran)
    }

    #expect(asked == [2, 4, 6])
    #expect(try history.left().sound == 0)
}

@Test func aWaitSpentAsleepLeavesTimeForTheClockToBePutRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(5))
    let awake = history.at(6.5)
    let ranAtOnce = try app.timer(clock: awake, after: 1.5 * clockDay)
    let ranSoon = try app.timer(clock: awake + 540, after: 540)
    let again = awake + 540 + 3_600
    let ranAfterAnHour = try app.timer(clock: again, after: 3_600)
    let ranTooSoon = try app.minutes(9, from: again)
    #expect(!ranAtOnce && !ranSoon && !ranAfterAnHour && !ranTooSoon)
    #expect(app.jump?.wait == .aDay)
    #expect(try history.left() == before)

    let ran = try app.minutes(1, from: again + 540)
    #expect(ran)
}

@Test func afterARestartRecallAsksAgainAndDeletesNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.at(30)
    try app.timer(clock: wrong)
    #expect(app.jump?.asks == true)

    for day in 1...10 {
        app = try history.restartedApp()
        let start = wrong + Double(day) * clockDay
        for step in 0..<3 {
            let ran = try app.timer(clock: start + Double(step) * quarter, after: quarter)
            #expect(!ran)
            #expect(app.jump?.asks == true)
        }
    }
    #expect(try history.left() == before)
}

@Test func anUnansweredQuestionNeverCountsAsWaiting() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.at(7) + 1_200
    try app.timer(clock: wrong)
    for step in 1...8 {
        try app.timer(clock: wrong + Double(step) * quarter, after: quarter)
        #expect(app.jump?.asks == true)
    }
    let corrected = wrong + 2 * clockDay - 1_800
    let ran = try app.timer(clock: corrected + 60, after: 60)
    #expect(!ran)
    #expect(app.jump?.wait == .aDay)
    #expect(try history.left() == before)

    let ranAfterHours = try app.timer(clock: corrected + 23 * hour, after: 23 * hour - 60)
    try app.timer(clock: corrected + 25 * hour, after: 2 * hour)
    let ranAfterADay = try app.minutes(10, from: corrected + 25 * hour)
    #expect(!ranAfterHours && ranAfterADay)
}

@Test(arguments: [false, true])
func aQuestionLeftOpenDuringALongSleepStillWaitsADay(restarts: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let wrong = history.at(7) + 1_200
    try app.timer(clock: wrong)
    #expect(app.jump?.asks == true)
    if restarts {
        app = try history.restartedApp()
        app.dates.launched(now: wrong + 1.2 * clockDay)
    }

    let awake = wrong + 1.2 * clockDay - 1_800
    let ran = try app.timer(clock: awake, after: restarts ? 60 : 1.2 * clockDay)
    let ranSoon = try app.timer(clock: awake + 900, after: 900)
    #expect(!ran && !ranSoon)
    #expect(app.jump?.wait == .aDay)
    #expect(try history.left() == before)

    try app.timer(clock: awake + 25 * hour, after: 25 * hour - 900)
    let ranAfterADay = try app.minutes(10, from: awake + 25 * hour)
    #expect(ranAfterADay)
}

@Test func aSecondJumpStartsTheWaitAgain() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(3))
    try app.timer(clock: history.at(3) + 60, after: 60)
    let ran = try app.timer(clock: history.at(4.5), after: 60)

    #expect(!ran)
    #expect(app.jump?.since == history.at(4.5))
    #expect(try history.left() == before)
}

@Test func aJumpAcrossARestartDuringTheWaitAsks() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(3))
    app = try history.restartedApp()
    let ran = try app.timer(clock: history.at(365))

    #expect(!ran)
    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 365)
    #expect(try history.left() == before)
}

@Test(arguments: [(3.0 / 24, 7.9, true), (1.9, 7.9, true), (-3.0, 4.9, true)])
func anEarlierCorrectionDoesNotCountAsWaiting(first: Double, then: Double, asks: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(first))
    try app.timer(clock: history.at(first) + 7 * hour, after: 7 * hour)
    let before = try history.left()
    app = try history.restartedApp()
    for minute in 0..<60 {
        let ran = try app.timer(clock: history.at(then) + Double(minute) * 60, after: 60)
        #expect(!ran)
    }

    #expect(app.jump?.asks == asks)
    #expect(try history.left() == before)
}

@Test(arguments: [(5.0, 6.5), (6.9, 14.8)])
func aRestartedWaitLeavesTimeForTheClockToBePutRight(first: Double, then: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(first))
    app = try history.restartedApp()
    try app.timer(clock: history.at(then))
    try app.timer(clock: history.at(then) + 300, after: 300)
    #expect(app.jump != nil)
    let ran = try app.timer(clock: history.truth + 360, after: 60)

    #expect(ran)
    #expect(app.jump == nil)
    #expect(try history.left() == before)
}

@Test func smallStepsAddUp() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    for step in 1...8 {
        let steps = Double(step)
        let clock: Date = history.at(1.9 * steps) + steps * 60
        try app.timer(clock: clock, after: 60)
    }

    #expect(app.jump?.asks == true)
    #expect(app.jump?.days == 15)
    #expect(try history.left().video == 6)
}

@Test func smallStepsAddUpAcrossARestart() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(1.5))
    app = try history.restartedApp()
    try app.timer(clock: history.at(1.5) + 300)
    let before = try history.left()
    let ran = try app.timer(clock: history.at(3) + 360, after: 60)

    #expect(!ran)
    #expect(app.jump?.wait == .aDay)
    #expect(try history.left() == before)
}

@Test func smallClockCorrectionsDoNotStartTheWaitAgain() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(4), after: 0)
    for minute in 1..<1_440 {
        let slip = minute.isMultiple(of: 2) ? 0.0 : -61.0
        try app.timer(clock: history.at(4) + Double(minute) * 60 + slip, after: 60)
        #expect(app.jump != nil)
    }
    let ran = try app.timer(clock: history.at(5) + 120, after: 180)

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

@Test func aClockThatWasFarBehindForAMinuteAsksOnceAndDeletesNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    app = try history.restartedApp()
    try app.timer(clock: history.at(-1_800))
    #expect(app.jump == nil)
    let ran = try app.timer(clock: history.truth + 60, after: 60)
    let asked = try #require(app.jump)
    #expect(!ran && asked.asks)
    let accepted = app.answer(asked, clock: history.truth + 65)
    #expect(accepted)
    try app.timer(clock: history.truth + 70)

    #expect(app.jump == nil)
    #expect(try history.left() == before)
}

@Test(arguments: [(14, 5.0, 6.9, false), (14, 365.0, 300.0, true), (7, 2.5, 4.4, true)])
func aDatePutRightAfterItWasBelievedIsTrustedAgain(
    videoDays: Int,
    first: Double,
    then: Double,
    asks: Bool
) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app(RetentionPolicy(videoDays: videoDays, audioDays: 30, textDays: 90))
    try app.timer(clock: history.truth)
    try app.timer(clock: history.at(first))
    if let asked = app.jump, asked.asks {
        let accepted = app.answer(asked, clock: history.at(first) + 5)
        #expect(accepted)
    }
    let believed = try app.minutes(1_450, from: history.at(first))
    #expect(believed)
    for check in 0..<30 {
        let right = history.at(1.01) + Double(check) * hour
        try app.timer(clock: right, after: check == 0 ? 60 : hour)
        #expect(app.jump == nil)
    }
    let before = try history.left()
    let ran = try app.minutes(60, from: history.at(then + 2.22))

    #expect(!ran)
    #expect(app.jump?.asks == asks)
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

    let early = app.answer(asked, clock: history.at(365))
    try app.timer(clock: history.at(365) + 5)
    let late = app.answer(asked, clock: history.at(365) + 10)
    #expect(!early && !late)

    #expect(app.jump?.days == 365)
    #expect(try history.left() == before)
}

@Test func aLongDayOffDuringTheWaitAsksAndDeletesNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let policy = RetentionPolicy(videoDays: 7, audioDays: 30, textDays: 90)
    var app = history.app(policy)
    try app.timer(clock: history.truth)
    app = try history.restartedApp(policy)
    let before = try history.left()
    let monday = history.at(2.6)
    let ranOnMonday = try app.minutes(480, from: monday)
    #expect(!ranOnMonday)
    #expect(app.jump?.wait == .aDay)

    app = try history.restartedApp(policy)
    let wednesday = monday + 2 * clockDay + 3_600
    let ran = try app.minutes(60, from: wednesday)
    #expect(!ran)
    #expect(app.jump?.asks == true)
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
    #expect(try Set(saved().keys) == ["version", "expected"])
    try app.timer(clock: history.at(5), after: 0)
    _ = try app.minutes(30, from: history.at(5))
    #expect(try Set(saved().keys) == ["version", "expected", "shown"])
    try app.timer(clock: history.truth + 1_800, after: 0)
    #expect(try Set(saved().keys) == ["version", "expected"])
    try app.timer(clock: history.at(30), after: 0)
    #expect(try Set(saved().keys) == ["version", "expected", "shown"])
    #expect(try saved()["expected"] as? String == (history.truth + 1_800).ISO8601Format())
    #expect(try saved()["shown"] as? String == history.at(30).ISO8601Format())
}

private let badFiles: [String?] = [
    nil, "", "not a date", "{}", #"{"version": 1}"#, #"{"version": 1, "expected": 5}"#,
    #"{"version": 1, "expected": "2099-01-01T00:00:00Z"}"#,
]

@Test(arguments: badFiles)
func aMissingOrDamagedFileKeepsEverythingWhenTheDateIsWrong(text: String?) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    if let text { try Data(text.utf8).write(to: history.datesFile) }
    var app = history.app()
    for step in 0..<8 {
        try app.timer(clock: history.at(365) + Double(step) * quarter, after: quarter)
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

@Test func recordingsMadeBeforeTheFirstCheckDoNotCount() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    app.dates.launched(now: history.at(365))
    try history.text(history.at(365) + 60)
    try app.timer(clock: history.at(365) + 6 * hour, after: 6 * hour)

    #expect(app.jump?.asks == true)
    #expect(try history.left().video == before.video)
}

@Test func aFileFromANewerRecallStillCounts() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    let expected = history.truth.ISO8601Format()
    try Data(#"{"version": 9, "expected": "\#(expected)", "more": [1]}"#.utf8)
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
    for step in 1..<8 {
        let clock = history.at(120) + Double(step) * quarter
        try history.text(clock)
        try app.timer(clock: clock, after: quarter)
    }
    let asked = try #require(app.jump)
    #expect(asked.asks)
    #expect(try history.left().video == before.video)

    let accepted = app.answer(asked, clock: history.at(122), after: quarter)
    #expect(accepted)
    let ran = try app.timer(clock: history.at(122) + 5)
    #expect(ran)
    #expect(try history.left().video == 0)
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

@Test(arguments: [false, true])
func recordingsFromALostHistoryAreKeptWhenTheDateIsWrong(copied: Bool) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let lost = try history.losingTheDatabase(copiedAt: copied ? history.truth : nil)
    #expect(lost.files.count == 16)
    var app = history.app(on: lost.new)
    for step in 0..<8 {
        let clock = history.at(365) + Double(step) * quarter
        let ran = try app.timer(clock: clock, after: step == 0 ? 0 : quarter)
        #expect(!ran)
    }

    #expect(app.jump?.asks == true)
    #expect(lost.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
}

@Test func aRecordingCopiedWithoutItsDatesDoesNotHidePartOfTheJump() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    let midnight = try #require(MediaFolder.end(ofDay: MediaFolder.day(of: history.at(-3))))
    let newest = midnight + 1_800
    try history.sound(newest)
    let lost = try history.losingTheDatabase(copiedAt: newest + 4 * clockDay)
    var app = history.app(on: lost.new)
    let ran = try app.timer(clock: newest + 7.5 * clockDay)

    #expect(!ran)
    #expect(app.jump?.asks == true)
}

@Test func aNewHistoryBegunUnderAWrongDateLosesNothingOnceItIsRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let lost = try history.losingTheDatabase()
    var app = history.app(on: lost.new)
    try app.timer(clock: history.at(365))
    #expect(app.jump?.asks == true)
    try lost.new.moments.insert(
        Moment(
            timestamp: history.at(365) + 60,
            appName: "Notes",
            bundleID: "com.apple.Notes",
            windowTitle: "Notes",
            text: "made up text",
            source: .accessibility
        )
    )
    let ran = try app.timer(clock: history.truth + 3_600, after: 3_600)

    #expect(ran)
    #expect(app.jump == nil)
    #expect(lost.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    #expect(try lost.new.moments.count() == 1)
}

@Test func aCheckThatFailsTrustsNoDate() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    let dates = CleanupDates(dataDirectory: history.folder)
    let steady = CleanupDates.Steady.now
    func check(after passed: Double, newest: () throws -> Date?) throws -> DateJump? {
        try dates.check(
            now: history.at(365) + passed,
            steady: steady + .seconds(passed),
            asksAfter: 7 * clockDay,
            newestRecording: { _ in try newest() }
        )
    }
    #expect(throws: CocoaError.self) {
        try check(after: 0) { throw CocoaError(.fileReadUnknown) }
    }
    #expect(!FileManager.default.fileExists(atPath: history.datesFile.path))
    #expect(try check(after: 600) { history.truth }?.asks == true)
}

@Test func recordingsFromALostHistoryAskNothingWhenTheDateIsRight() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let lost = try history.losingTheDatabase()
    var app = history.app(on: lost.new)
    let ran = try app.timer(clock: history.truth)

    #expect(ran)
    #expect(app.jump == nil)
    #expect(lost.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
}

@Test func theQuestionCountsRecordingsFromALostHistory() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let lost = try history.losingTheDatabase()
    let job = history.app(on: lost.new).job
    let old = try job.oldRecordings(now: history.at(10))
    #expect(lost.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    _ = try job.run(now: history.at(10))
    let gone = lost.files.filter { !FileManager.default.fileExists(atPath: $0.path) }

    #expect(!gone.isEmpty)
    #expect(old == OldRecordings(earlier: gone.count))
    #expect(old.sentence(movesToDrive: false).contains("from an earlier history"))
    #expect(old.sentence(movesToDrive: true) == "there’s nothing to clean up yet")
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
        changed: history.truth - 60
    )
    let unsaved = try history.file(
        history.folder.appendingPathComponent("media/video/unsaved.mov"),
        changed: history.truth - 60
    )
    var app = history.app()
    try app.timer(clock: history.truth)
    let kept = [backup, copy, unsaved]
    func left() -> [URL] { kept.filter { FileManager.default.fileExists(atPath: $0.path) } }
    #expect(left() == kept)

    for step in 0..<8 {
        let clock = history.at(30) + Double(step) * quarter
        try app.timer(clock: clock, after: step == 0 ? 0 : quarter)
    }
    #expect(left() == kept)

    try app.timer(clock: history.at(2), after: quarter)
    #expect(left() == [backup])
    try app.timer(clock: history.at(6), after: 4 * clockDay)
    try app.timer(clock: history.at(6) + 600, after: 600)
    #expect(left().isEmpty)
}

@Test func theSweepAtLaunchKeepsFilesFromAroundTheJump() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)

    #expect(CleanupDates.unsure(in: history.folder, now: history.at(1)) == nil)
    let spared = CleanupDates.unsure(in: history.folder, now: history.at(30))
    #expect(spared?.contains(history.truth - 60) == true)
    #expect(spared?.contains(history.at(-1)) == false)

    let playing = try history.file(
        EncryptedFileStore.playbackFolder(for: history.folder).appendingPathComponent("a.mov"),
        changed: history.truth - 60
    )
    let coverage = try history.file(
        CoverageFiles(dataDirectory: history.folder).folder.root.appendingPathComponent("a.cov"),
        changed: history.truth - 600
    )
    let sweep = MediaSweep(
        database: history.database,
        mediaFolder: MediaFolder(dataDirectory: history.folder)
    )
    _ = try sweep.run(now: history.at(30), sparing: spared)
    #expect(FileManager.default.fileExists(atPath: playing.path))
    #expect(FileManager.default.fileExists(atPath: coverage.path))
    _ = try sweep.run(now: history.at(30))
    #expect(!FileManager.default.fileExists(atPath: playing.path))
    #expect(!FileManager.default.fileExists(atPath: coverage.path))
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
    try history.text(wrong + 60)
    let newer = try history.file(
        history.folder.appendingPathComponent("media/video/left-later.mov"),
        changed: wrong + 120
    )

    try RecentDeleter(
        database: history.database,
        mediaFolder: MediaFolder(dataDirectory: history.folder)
    ).deleteLast(minutes: 5, now: wrong + 180)
    #expect(try history.left() == before)

    try app.timer(clock: wrong + quarter, after: quarter)
    #expect(!FileManager.default.fileExists(atPath: older.path))
    #expect(!FileManager.default.fileExists(atPath: newer.path))
    #expect(app.jump?.asks == true)
    #expect(try history.left() == before)
}

@Test func theQuestionCountsWhatAnAnswerWouldDelete() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    try history.database.moments.insert(
        Moment(
            timestamp: history.at(-1),
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "Search",
            text: "made up copy",
            source: .accessibility
        )
    )
    _ = try history.file(
        history.folder.appendingPathComponent(
            "recall.db-backup-\(DatabaseUpgrade.stamp(history.at(-2)))"
        ),
        changed: history.at(-2)
    )
    let job = history.app().job
    let old = try job.oldRecordings(now: history.at(10))
    let report = try job.run(now: history.at(10))

    #expect(old == OldRecordings(videos: 3, sounds: 1, texts: 2, databaseCopies: 1))
    #expect(old.videos == report.videoSegments.count)
    #expect(old.sounds == report.audioSegments.count)
    #expect(old.texts == report.textRecords)
    #expect(old.databaseCopies == report.backups.count)
}

@Test func theQuestionLeavesOutFilesThatAreOnlyOnDrive() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let video = try history.database.video.segments(from: .distantPast, to: history.at(-6))
    #expect(video.count == 2)
    for segment in video {
        try FileManager.default.removeItem(
            at: history.folder.appendingPathComponent(segment.file)
        )
    }

    #expect(try history.app().job.oldRecordings(now: history.at(10)).videos == 1)
}

@Test func theQuestionSaysWhatHappensToWhat() {
    let locale = Locale(identifier: "en_US")
    let old = OldRecordings(videos: 412, sounds: 1_204, texts: 90_210, pins: 1)
    #expect(
        old.sentence(movesToDrive: false, locale: locale)
            == "Recall can delete what’s past your limits: 412 videos, 1,204 sound recordings, "
            + "90,210 texts and 1 pin"
    )
    #expect(
        old.sentence(movesToDrive: true, locale: locale)
            == "Recall can move what’s past your limits to Google Drive: 412 videos and "
            + "1,204 sound recordings, and delete 90,210 texts and 1 pin"
    )
    #expect(OldRecordings().sentence(movesToDrive: true) == "there’s nothing to clean up yet")
}
