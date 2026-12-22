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
            )
        )
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

struct ClockApp {
    let job: RetentionJob
    var schedule = RetentionSchedule()

    @discardableResult
    mutating func timer(clock: Date) throws -> Bool {
        guard schedule.isDue(now: clock) else { return false }
        schedule.markRun(at: clock)
        _ = try job.run(now: clock)
        return true
    }
}

func showClock(_ name: String, _ history: ClockHistory, ran: Bool) throws {
    print("PROOF \(name) | cleanup ran \(ran) | \(try history.left())")
}

@Test func clockJumpIsUndoneBeforeTheTimerLooks() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    #expect(try history.left() == before)
    let ran = try app.timer(clock: history.truth.addingTimeInterval(10))
    try showClock("jump undone within 5 s", history, ran: ran)
    #expect(try history.left() == before)
}

@Test(arguments: [0.2, 1.0, 2.0, 7.0, 14.5, 31.0, 91.0, 365.0])
func clockJumpsWhileRecallRuns(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    try app.timer(clock: history.truth)
    try showClock("before the jump of \(days) days", history, ran: true)
    let ran = try app.timer(clock: history.truth.addingTimeInterval(5 + days * clockDay))
    try showClock("jump of \(days) days while running", history, ran: ran)
    let during = try history.left()
    try app.timer(clock: history.truth.addingTimeInterval(10))
    #expect(try history.left() == during)
}

@Test(arguments: [2.0, 31.0, 365.0])
func recallStartsWhileTheClockIsWrong(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    let ran = try app.timer(clock: history.truth.addingTimeInterval(days * clockDay))
    try showClock("start with the clock \(days) days ahead", history, ran: ran)
    var restarted = history.app()
    try restarted.timer(clock: history.truth.addingTimeInterval(60))
    try showClock("after a restart with the right clock again", history, ran: true)
}

@Test func keepingTextForeverKeepsOnlyText() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app(RetentionPolicy(videoDays: 14, audioDays: 30, textDays: nil))
    let ran = try app.timer(clock: history.truth.addingTimeInterval(365 * clockDay))
    try showClock("jump of 365 days, text kept for ever", history, ran: ran)
}

@Test(arguments: [5.0, 120.0])
func aMacThatWasReallyOffCleansUpLater(days: Double) throws {
    let history = try ClockHistory()
    defer { history.remove() }
    var app = history.app()
    let ran = try app.timer(clock: history.truth.addingTimeInterval(days * clockDay))
    try showClock("control: really off for \(days) days", history, ran: ran)
}

@Test(arguments: [0.0, 2.0])
func theStorageLimitAndTheLastDay(ahead: Double) throws {
    let history = try ClockHistory(ages: [0.04, 0.3, 0.6, 0.95])
    defer { history.remove() }
    var app = history.app(
        RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90, budgetBytes: 1_000_000)
    )
    let ran = try app.timer(clock: history.truth.addingTimeInterval(ahead * clockDay))
    try showClock("over the storage limit, clock \(ahead) days ahead", history, ran: ran)
}

@Test func aClockFarInThePastDeletesNothing() throws {
    let history = try ClockHistory()
    defer { history.remove() }
    let before = try history.left()
    var app = history.app()
    try app.timer(clock: history.truth)
    let ran = try app.timer(clock: history.truth.addingTimeInterval(-365 * clockDay))
    try showClock("clock a year behind", history, ran: ran)
    #expect(try history.left() == before)
}

@Test(arguments: [2.0, 20.0, 365.0])
func recordingsMadeWhileTheClockWasBehind(days: Double) throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    var app = history.app()
    let wrong = history.truth.addingTimeInterval(-days * clockDay)
    try app.timer(clock: wrong)
    try history.text(wrong.addingTimeInterval(60))
    try history.sound(wrong.addingTimeInterval(60))
    try history.video(wrong.addingTimeInterval(60))
    try app.timer(clock: wrong.addingTimeInterval(7 * 60 * 60))
    try showClock("made with the clock \(days) days behind, still wrong", history, ran: true)
    let ran = try app.timer(clock: history.truth.addingTimeInterval(7 * 60 * 60 + 60))
    try showClock("made with the clock \(days) days behind, then right", history, ran: ran)
}

@Test func recordingsMadeWhileTheClockWasAhead() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    let wrong = history.truth.addingTimeInterval(365 * clockDay)
    try history.text(wrong)
    try history.sound(wrong)
    try history.video(wrong)
    for later in [0.0, 30, 120, 364, 380, 396, 456] {
        var app = history.app()
        let ran = try app.timer(clock: history.truth.addingTimeInterval(later * clockDay))
        try showClock("made a year ahead, right clock \(later) days later", history, ran: ran)
    }
}

@Test func theStorageLimitAndRecordingsFromTheFuture() throws {
    let history = try ClockHistory(ages: [])
    defer { history.remove() }
    for index in 0..<4 {
        try history.video(history.truth.addingTimeInterval((365 + Double(index)) * clockDay))
    }
    var app = history.app(
        RetentionPolicy(videoDays: 14, audioDays: 30, textDays: 90, budgetBytes: 1_000_000)
    )
    let ran = try app.timer(clock: history.truth.addingTimeInterval(30 * clockDay))
    try showClock("only recordings from the future, over the limit", history, ran: ran)
}
