import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct WordsOnly: SpeechCheck {
    func verdict(on samples: [Float]) async -> SpeechVerdict {
        samples.allSatisfy { $0 == 0.5 || $0 == 0 } ? .noSpeech : .speech
    }
}

private struct RoughCall {
    let app: ListedApp
    let next = ListedApp(processID: 20, bundleID: "com.example.other-meeting")
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let survey = FakeSurvey(AudioSilence(bundleIDs: []))
    let windows = FakeWindowEvents()
    let deadline = TestTimer()
    let control = OSAllocatedUnfairLock(initialState: RecordingState())
    let epoch = OSAllocatedUnfairLock<Int?>(initialState: 0)
    let onControl = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    let reports = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    let handler = CollectingHandler()
    let context: CaptureContext
    let source: FakeSystemAudioSource
    let input: SystemAudioInput
    let recorder: AudioRecorder

    init(
        app bundleID: String = "com.example.meeting",
        handler other: (any AudioChunkHandler)? = nil,
        context: CaptureContext? = nil,
        busyRetry: BusyRetry = .standard
    ) throws {
        let app = ListedApp(processID: 10, bundleID: bundleID)
        self.app = app
        let (clock, survey, control, epoch) = (clock, survey, control, epoch)
        let onControl = onControl
        let deadline = deadline
        let source = FakeSystemAudioSource(apps: [app, next], heard: { clock.heard(at: $0) })
        self.source = source
        self.context = try context ?? makeTestContext()
        input = SystemAudioInput(
            silencedApps: { await survey.answer() },
            source: source,
            audioEpoch: { epoch.withLock { $0 } },
            savedControl: {
                onControl.withLock { $0 }?()
                return control.withLock { $0 }
            },
            windowEvents: windows,
            runningApps: { source.listed },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { _ in await deadline.wait() }),
            ledger: AudioHoldLedger(write: { _ in })
        )
        recorder = AudioRecorder(
            context: self.context,
            chunkHandler: other ?? handler,
            inputs: [.system: input],
            options: AudioRecorderOptions(streams: [.system]),
            timing: .fast,
            workFolder: self.context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: WordsOnly(),
            busyRetry: busyRetry,
            savedControl: { control.withLock { $0 } },
            now: { clock.instant }
        )
    }

    var privateBrowser: AudioSilence {
        AudioSilence(
            bundleIDs: [],
            whilePlaying: [
                PlaybackSilence(
                    processID: app.processID,
                    bundleID: app.bundleID,
                    name: "Stand-in",
                    situation: "has a private window",
                    fallback: "a private window in Stand-in"
                )
            ]
        )
    }

    func at(_ seconds: Double) -> Date { clock.wall(at: seconds) }

    func confirm(at second: Int, continuing: Bool = true) {
        clock.set(at(Double(second)))
        recorder.updateMeetingAudio(
            bundleID: app.bundleID,
            pid: app.processID,
            continuing: continuing
        )
    }

    private var acceptsSound: Bool {
        input.lock.withLock {
            input.appliedFilter == .only(app) && input.filterTask == nil
        }
    }

    func startsRecording() async -> Bool {
        await eventually(within: 10) {
            guard acceptsSound else { return false }
            return await recorder.statusLine().hasPrefix("system recording")
        }
    }

    func talk(
        _ seconds: Double = 3.7,
        from start: Double = 10,
        quiet: Double = 0,
        lastSurvey: Double = 13,
        closing: [Float] = []
    ) async throws {
        input.meeting.useManual(false)
        confirm(at: 0, continuing: false)
        try await recorder.start()
        try #require(await startsRecording())
        for second in 1...14 {
            confirm(at: second)
            if second == Int(start) {
                source.push(
                    TestAudio.syllables(seconds: seconds) + TestAudio.silence(seconds: quiet),
                    startingAt: at(start)
                )
            }
            if Double(second) == lastSurvey { await input.refreshFilter() }
        }
        source.push(closing, startingAt: at(14.2))
        if lastSurvey > 14 {
            clock.set(at(lastSurvey))
            await input.refreshFilter()
        }
        clock.set(at(15))
    }

    func speak(afterStartingAt start: Int) async throws {
        for second in 1...6 {
            confirm(at: start + second)
            if second == 2 {
                source.push(
                    TestAudio.syllables(seconds: 3.7),
                    startingAt: at(Double(start + second))
                )
            }
            if second == 5 { await input.refreshFilter() }
        }
        clock.set(at(Double(start + 7)))
    }

    func hangUp() {
        let reports = reports
        recorder.finishMeetingAudio { complete in reports.withLock { $0.append(complete) } }
    }

    func report(_ count: Int = 1) async -> Bool? {
        guard await eventually(within: 10, { reports.withLock { $0.count } >= count }) else {
            return nil
        }
        return reports.withLock { $0.last }
    }

    func saved() throws -> [AudioSegment] {
        try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    func files() throws -> Int {
        MediaSweep.files(under: try context.mediaFiles.store().folder.root).count
    }

    func close() async {
        survey.stopHanging()
        deadline.releaseAll()
        await recorder.stop()
        await recorder.waitForChunkHandler()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private let release = DispatchSemaphore(value: 0)
    private var armed = false
    private var holding = false
    var isHolding: Bool { lock.withLock { holding } }
    func arm() { lock.withLock { armed = true } }
    func pass() {
        let waits = lock.withLock { () -> Bool in
            defer { armed = false }
            if armed { holding = true }
            return armed
        }
        if waits { _ = release.wait(timeout: .now() + 20) }
    }
    func open() {
        let held = lock.withLock { () -> Bool in
            armed = false
            defer { holding = false }
            return holding
        }
        if held { release.signal() }
    }
}

private enum Stop: CaseIterable, Sendable {
    case pause, savedPause, lock, lockThenUnlock, stopNotes, permission, delete
    case callMode, sleep, quit, excluded, privateWindow, browserPrivateWindow, appGone

    var worksDuringASave: Bool {
        switch self {
        case .pause, .savedPause, .lock, .lockThenUnlock, .stopNotes, .permission, .delete: true
        default: false
        }
    }
}

private enum Moment: CaseIterable, Sendable { case beforeTheEnd, lastCheck, saving }

private func mark(_ stop: Stop, on call: RoughCall) {
    switch stop {
    case .pause, .savedPause: call.control.withLock { $0.paused = true }
    case .delete: call.control.withLock { $0.discardBuffersRequestedAt = call.at(15) }
    case .lock: call.epoch.withLock { $0 = nil }
    case .lockThenUnlock: call.epoch.withLock { $0 = 1 }
    case .permission: call.source.setPermission(.missing("Screen Recording"))
    case .stopNotes: call.recorder.endMeetingAudio()
    case .excluded: call.survey.set(AudioSilence(bundleIDs: [call.app.bundleID]))
    case .privateWindow: call.survey.set(AudioSilence(bundleIDs: [], everything: true))
    case .browserPrivateWindow: call.survey.set(call.privateBrowser)
    case .appGone: call.source.setApps([call.next])
    case .callMode, .sleep, .quit: break
    }
}

private func finish(_ stop: Stop, on call: RoughCall) async {
    switch stop {
    case .pause: await call.recorder.apply(RecordingState(paused: true))
    case .callMode: await call.recorder.apply(RecordingState(callMode: true))
    case .sleep: await call.recorder.setAsleep(true, start: 1)
    case .quit: await call.recorder.stop()
    case .delete: await call.recorder.discardBuffered()
    default: break
    }
}

private struct Tally: Sendable {
    var calls = 0
    var plain = 0
    var busy = 0
    var stopped = 0
    var duringSaves = 0
    var again = 0
    var missed = 0
    var problems = 0
}

private func oneCall(_ seed: UInt64) async throws -> Tally {
    var dice = Dice(state: seed)
    var tally = Tally()
    tally.calls = 1
    let base = try makeTestContext()
    let url = base.dataDirectory.appendingPathComponent("rough.db")
    let keys = InMemoryKeyStore()
    let database = try RecallDatabase(databaseURL: url, keyStore: keys)
    let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
    database.database.setBusyTimeout(milliseconds: 0)
    writer.database.setBusyTimeout(milliseconds: 5_000)
    let gate = Gate()
    let freesUp = OSAllocatedUnfairLock(initialState: false)
    let app = ["com.example.meeting", "us.zoom.xos", "com.google.Chrome"].randomElement(using: &dice)!
    let call = try RoughCall(
        app: app,
        context: CaptureContext(
            config: base.config, hardware: base.hardware, database: database, mediaFiles: base.mediaFiles
        ),
        busyRetry: BusyRetry(attempts: Int.random(in: 2...4, using: &dice)) {
            gate.pass()
            let free = freesUp.withLock { free in
                defer { free = false }
                return free
            }
            if free { try? writer.database.execute("COMMIT") }
        }
    )
    let stop = Int.random(in: 0..<10, using: &dice) < 3 ? nil : Stop.allCases.randomElement(using: &dice)
    let busy = Bool.random(using: &dice)
    let frees = Bool.random(using: &dice)
    var moment = Moment.allCases.randomElement(using: &dice)!
    if moment == .saving, let stop, !stop.worksDuringASave { moment = .beforeTheEnd }
    let split = Bool.random(using: &dice)
    let what = "app \(app) stop \(stop.map { "\($0)" } ?? "none") at \(moment) busy \(busy) frees \(frees) split \(split)"
    func complain(_ text: String) {
        tally.problems += 1
        print("error: CALLS seed \(seed) \(what): \(text)")
    }
    func wait(_ done: () -> Bool) async throws -> Bool {
        let limit = Date().addingTimeInterval(10)
        while !done(), Date() < limit { try await Task.sleep(for: .milliseconds(1)) }
        return done()
    }
    var open = false
    func shut() throws {
        try writer.database.execute("BEGIN IMMEDIATE")
        open = true
    }
    func reopen() {
        if open, !frees || stop != nil { try? writer.database.execute("COMMIT") }
        open = false
    }

    if let stop {
        tally.stopped = 1
        try await call.talk(Double.random(in: 1.5...3.7, using: &dice))
        switch moment {
        case .beforeTheEnd:
            if busy { try shut() }
            if [.excluded, .privateWindow, .browserPrivateWindow].contains(stop) { call.windows.fire() }
            mark(stop, on: call)
            await finish(stop, on: call)
            call.hangUp()
        case .lastCheck:
            if busy { try shut() }
            call.survey.hang()
            call.hangUp()
            let survey = call.survey
            if try await !wait({ survey.isWaiting }) { tally.missed = 1 }
            let stopping = Task {
                mark(stop, on: call)
                await finish(stop, on: call)
            }
            if [.pause, .callMode, .sleep, .quit, .stopNotes].contains(stop) {
                let input = call.input
                if try await !wait({ !input.meeting.isEnding }) { tally.missed = 1 }
            } else {
                await stopping.value
            }
            call.survey.stopHanging()
            await stopping.value
        case .saving:
            try shut()
            gate.arm()
            call.hangUp()
            if try await wait({ gate.isHolding }) { tally.duringSaves = 1 } else { tally.missed = 1 }
            mark(stop, on: call)
            let stopping = Task { await finish(stop, on: call) }
            if Bool.random(using: &dice) {
                try await Task.sleep(for: .milliseconds(Int.random(in: 0...10, using: &dice)))
            }
            reopen()
            gate.open()
            await stopping.value
        }
        let report = await call.report()
        reopen()
        if report != false { complain("the report says \(report.map { "\($0)" } ?? "nothing")") }
        let rows = try call.saved().count
        let files = try call.files()
        if rows + files > 0 { complain("LEAK \(rows) clips and \(files) files were kept") }
        if stop == .pause || stop == .delete || stop == .stopNotes {
            call.control.withLock { $0.paused = false }
            if stop == .pause { await call.recorder.apply(RecordingState()) }
            call.confirm(at: 20, continuing: false)
            if await call.startsRecording() {
                tally.again = 1
                call.source.push(TestAudio.syllables(seconds: 2), startingAt: call.at(20.1))
                call.confirm(at: 23)
                call.hangUp()
                let next = await call.report(2)
                let clips = try call.saved()
                if next != true || clips.count != 1 {
                    complain("the next call reported \(next.map { "\($0)" } ?? "nothing") and saved \(clips.count) clips")
                }
                if clips.contains(where: { $0.startedAt < call.at(15) }) { complain("LEAK old sound in the next call") }
            } else {
                complain("the next call never started")
            }
        }
        await call.close()
        let heard = call.handler.chunks.count
        if heard > tally.again { complain("LEAK \(heard) clips went to speech to text") }
    } else {
        tally.plain = 1
        if split {
            if busy {
                try shut()
                freesUp.withLock { $0 = frees }
            }
            try await call.talk(2, from: 9, quiet: 3.8, lastSurvey: 14.9)
        } else {
            try await call.talk(Double.random(in: 1.5...3.7, using: &dice))
            if busy {
                try shut()
                freesUp.withLock { $0 = frees }
            }
        }
        call.hangUp()
        let report = await call.report()
        reopen()
        if busy { tally.busy = 1 }
        let rows = try call.saved().count
        let files = try call.files()
        if busy, !frees {
            if report != false { complain("nothing could be saved, but the report says \(report.map { "\($0)" } ?? "nothing")") }
            if rows > 0 { complain("a clip was saved while the database was locked") }
        } else if rows != 1 {
            complain("LOST \(rows) clips saved, wanted 1, the report says \(report.map { "\($0)" } ?? "nothing")")
        } else if report != true {
            complain("the clip was saved, but the report says \(report.map { "\($0)" } ?? "nothing")")
        }
        if files != rows { complain("\(files) files for \(rows) rows") }
        await call.close()
    }
    return tally
}

@Suite(.serialized) struct ZZCalls {
    @Test func callsStoppedAtTheWorstMomentEndRight() async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = UInt64(environment["RECALL_STRESS_SEED"] ?? "") ?? 1
        let end = Date().addingTimeInterval(Double(environment["RECALL_STRESS_SECONDS"] ?? "") ?? 20)
        var total = Tally()
        while Date() < end {
            let base = first &+ UInt64(total.calls)
            let results = try await withThrowingTaskGroup(of: Tally.self) { group in
                for offset in 0..<3 { group.addTask { try await oneCall(base &+ UInt64(offset)) } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            for one in results {
                total.calls += one.calls
                total.plain += one.plain
                total.busy += one.busy
                total.stopped += one.stopped
                total.duringSaves += one.duringSaves
                total.again += one.again
                total.missed += one.missed
                total.problems += one.problems
            }
        }
        print("NIGHT CALLS \(total)")
        #expect(total.calls >= 30 && total.plain > 5 && total.busy > 3 && total.duringSaves > 3 && total.again > 3)
        #expect(total.problems == 0)
    }
}
