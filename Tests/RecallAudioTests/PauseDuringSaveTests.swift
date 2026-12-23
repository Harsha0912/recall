import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private struct SaveRig {
    let context: CaptureContext
    let writer: RecallDatabase
    let stream: AudioStream
    let mic = FakeAudioInput()
    let system: SystemAudioInput
    let source: FakeSystemAudioSource
    let clock: TestClock
    let surveyTimer = TestTimer()
    let handler = CollectingHandler()
    let recorder: AudioRecorder
    let paused: OSAllocatedUnfairLock<Bool>
    let deleteRequest: OSAllocatedUnfairLock<Date?>
    let busySaves: OSAllocatedUnfairLock<Int>
    let onRetry: OSAllocatedUnfairLock<@Sendable (Int) -> Void>
    let onCheck: OSAllocatedUnfairLock<@Sendable () -> Void>
    let start = Date() - 100

    init(_ stream: AudioStream = .mic) throws {
        self.stream = stream
        let clock = TestClock(start)
        self.clock = clock
        let base = try makeTestContext()
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        writer.database.setBusyTimeout(milliseconds: 0)
        context = CaptureContext(
            config: base.config,
            hardware: base.hardware,
            database: database,
            mediaFiles: base.mediaFiles
        )
        let paused = OSAllocatedUnfairLock(initialState: false)
        let deleteRequest = OSAllocatedUnfairLock<Date?>(initialState: nil)
        let busySaves = OSAllocatedUnfairLock(initialState: 0)
        let onRetry = OSAllocatedUnfairLock<@Sendable (Int) -> Void>(initialState: { _ in })
        let onCheck = OSAllocatedUnfairLock<@Sendable () -> Void>(initialState: {})
        self.paused = paused
        self.deleteRequest = deleteRequest
        self.busySaves = busySaves
        self.onRetry = onRetry
        self.onCheck = onCheck
        let savedControl: @Sendable () -> RecordingState = {
            onCheck.withLock { $0 }()
            return RecordingState(
                paused: paused.withLock { $0 },
                callMode: true,
                discardBuffersRequestedAt: deleteRequest.withLock { $0 }
            )
        }
        let source = FakeSystemAudioSource(
            apps: [ListedApp(processID: 10, bundleID: "com.example.call")],
            heard: { clock.heard(at: $0) }
        )
        self.source = source
        system = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            savedControl: savedControl,
            runningApps: { source.listed },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: SurveyDeadline(sleep: { [surveyTimer] _ in await surveyTimer.wait() }),
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            ledger: AudioHoldLedger(write: { _ in })
        )
        recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic, .system: system],
            options: AudioRecorderOptions(streams: [stream]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2) {
                let save = busySaves.withLock { count in
                    count += 1
                    return count
                }
                onRetry.withLock { $0 }(save)
            },
            savedControl: savedControl,
            now: { clock.instant }
        )
    }

    func lock() throws { try writer.database.execute("BEGIN IMMEDIATE") }
    func unlock() throws { try writer.database.execute("COMMIT") }

    func begin() async throws {
        await recorder.apply(state())
        try await recorder.start()
    }

    func state(paused: Bool = false) -> RecordingState {
        RecordingState(paused: paused, callMode: stream == .system)
    }

    func speak(seconds: Double) async {
        let words = TestAudio.syllables(seconds: seconds)
        guard stream == .system else { return mic.push(words, startingAt: start) }
        #expect(source.isRunning)
        let betweenSurveys = 5 * AudioChunk.transcriptionSampleRate
        for offset in stride(from: 0, to: words.count, by: betweenSurveys) {
            let piece = Array(words[offset..<min(offset + betweenSurveys, words.count)])
            source.push(piece, startingAt: clock.now)
            clock.set(clock.now + Double(piece.count) / TestAudio.rate)
            await system.refreshFilter()
        }
    }

    func rows() throws -> [AudioSegment] {
        try writer.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    func files() -> Int {
        MediaSweep.files(under: MediaFolder(dataDirectory: context.dataDirectory).root).count
    }

    func restart() throws -> MediaSweepReport {
        try MediaSweep(
            database: writer,
            mediaFolder: MediaFolder(dataDirectory: context.dataDirectory),
            playbackFolder: context.dataDirectory.appendingPathComponent("playback"),
            mediaFiles: context.mediaFiles
        ).run()
    }

    func remove() {
        surveyTimer.releaseAll()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

private final class StopTask: Sendable {
    private let task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    func begin(_ work: @escaping @Sendable () async -> Void) {
        task.withLock { $0 = $0 ?? Task { await work() } }
    }

    func finish() async throws {
        try await waitUntil("the stop to begin") { task.withLock { $0 } != nil }
        await task.withLock { $0 }?.value
    }
}

struct PauseDuringSaveTests {
    @Test(arguments: [AudioStream.mic, .system], [false, true])
    func aPauseDropsTheClipStillBeingSaved(stream: AudioStream, databaseFreesUp: Bool)
        async throws
    {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let pause = StopTask()
        let (recorder, writer, paused) = (rig.recorder, rig.writer, rig.paused)
        rig.onRetry.withLock {
            $0 = { _ in
                paused.withLock { $0 = true }
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
                pause.begin { await recorder.apply(rig.state(paused: true)) }
            }
        }
        let lost = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
        recorder.onLostSound { range in lost.withLock { $0.append(range) } }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await pause.finish()
        #expect(lost.withLock { $0.isEmpty } == (stream == .system))
        if !databaseFreesUp { try rig.unlock() }

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        #expect(rig.files() == 0)
        await recorder.stop()
        #expect(rig.handler.chunks.isEmpty)
        #expect(recorder.lastSavedMicrophoneEnd == nil)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseUndoneRightAwayStillDropsTheClipBeingSaved(
        stream: AudioStream
    ) async throws {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let saves = rig.recorder.saveGate
        rig.onRetry.withLock { $0 = { _ in saves.discardSaves() } }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await waitUntil("one busy save") { rig.busySaves.withLock { $0 } == 1 }
        await rig.recorder.apply(rig.state(paused: true))
        try rig.unlock()
        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)

        await rig.recorder.apply(rig.state())
        await rig.speak(seconds: 31)
        try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
        #expect(try rig.rows().count == 1)
        await rig.recorder.stop()
    }

    @Test func pausingAndDeletingRecentAudioStopMicSavesAndOtherStopsDoNot() async throws {
        let rig = try SaveRig()
        defer { rig.remove() }
        let saves = rig.recorder.saveGate
        try await rig.begin()
        var away = RecordingState()
        away.isAway = true
        await rig.recorder.apply(away)
        await rig.recorder.apply(RecordingState())
        #expect(saves.discardRequests == 0)
        await rig.recorder.apply(RecordingState(paused: true))
        #expect(saves.discardRequests == 1)
        await rig.recorder.apply(RecordingState())
        rig.deleteRequest.withLock { $0 = Date() + 3600 }
        await rig.recorder.discardBuffered()
        #expect(saves.discardRequests == 2)
        rig.mic.push(TestAudio.syllables(seconds: 31), startingAt: Date())
        try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
        await rig.recorder.stop()
    }

    @Test(arguments: [AudioStream.mic, .system], [false, true])
    func aDeleteCommandDropsClipsFromBeforeItUntilTheRecorderAnswers(
        stream: AudioStream,
        databaseFreesUp: Bool
    ) async throws {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let (writer, deleteRequest) = (rig.writer, rig.deleteRequest)
        rig.onRetry.withLock {
            $0 = { _ in
                deleteRequest.withLock { $0 = Date() }
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
            }
        }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 61)
        try await waitUntil("one busy save") { rig.busySaves.withLock { $0 } == 1 }
        await rig.recorder.stop()
        if !databaseFreesUp { try rig.unlock() }

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        #expect(rig.handler.chunks.isEmpty)

        try await rig.begin()
        await rig.speak(seconds: 31)
        try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
        await rig.recorder.stop()
    }

    @Test func deletingRecentAudioDropsTheCallModeClipStillBeingSaved() async throws {
        let rig = try SaveRig(.system)
        defer { rig.remove() }
        let saves = rig.recorder.saveGate
        rig.onRetry.withLock { $0 = { _ in saves.discardSaves() } }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await waitUntil("one busy save") { rig.busySaves.withLock { $0 } == 1 }
        await rig.recorder.discardBuffered()
        try rig.unlock()
        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)

        await rig.speak(seconds: 31)
        try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
        await rig.recorder.stop()
    }

    @Test(arguments: [false, true])
    func turningCallModeOffKeepsTheClipStillBeingSaved(databaseFreesUp: Bool) async throws {
        let rig = try SaveRig(.system)
        defer { rig.remove() }
        let stopping = StopTask()
        let (recorder, writer) = (rig.recorder, rig.writer)
        rig.onRetry.withLock {
            $0 = { _ in
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
                stopping.begin { await recorder.apply(RecordingState()) }
            }
        }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await stopping.finish()
        await recorder.stop()
        if !databaseFreesUp { try rig.unlock() }
        #expect(try rig.restart().errors == [])
        let first = try #require(try rig.rows().first)
        #expect(abs(first.startedAt.timeIntervalSince(rig.start)) < 1)
    }

    @Test(arguments: [false, true])
    func aCancelledTaskNeitherLosesACallModeClipNorKeepsADeletedOne(deleted: Bool) async throws {
        let rig = try SaveRig(.system)
        defer { rig.remove() }
        let (writer, deleteRequest) = (rig.writer, rig.deleteRequest)
        let retriedWhileCancelled = OSAllocatedUnfairLock(initialState: false)
        rig.onRetry.withLock {
            $0 = { _ in
                retriedWhileCancelled.withLock { $0 = Task.isCancelled }
                if deleted { deleteRequest.withLock { $0 = Date() } }
                try? writer.database.execute("COMMIT")
            }
        }
        try await rig.begin()
        await rig.speak(seconds: 5)
        try await waitUntil("the recorder to hold sound") { await rig.recorder.isHoldingAudio() }
        try rig.lock()
        var away = rig.state()
        away.isAway = true
        let stop = Task { [away] in
            withUnsafeCurrentTask { $0?.cancel() }
            await rig.recorder.apply(away)
        }
        await stop.value

        #expect(retriedWhileCancelled.withLock { $0 })
        #expect(try rig.rows().count == (deleted ? 0 : 1))
        #expect(rig.files() == (deleted ? 0 : 1))
        await rig.recorder.stop()
    }

    @Test func aRequestTheRecorderMissedIsAnsweredWhenItTurnsOn() async throws {
        let rig = try SaveRig(.system)
        defer { rig.remove() }
        try await rig.begin()
        rig.source.push(TestAudio.syllables(seconds: 5), startingAt: rig.clock.now)
        rig.clock.set(rig.clock.now + 6)
        #expect(rig.system.heldSeconds > 0)
        let missed = rig.clock.now
        rig.recorder.saveGate.discardSaves()
        await rig.recorder.apply(rig.state())
        #expect(rig.system.heldSeconds == 0)
        await rig.speak(seconds: 31)
        try await waitUntil("one clip in the handler") { rig.handler.chunks.count == 1 }
        #expect(rig.handler.chunks.allSatisfy { $0.startedAt >= missed })
        await rig.recorder.stop()
    }

    enum KeptStop: CaseIterable, Sendable {
        case away, sleep, quit
    }

    @Test(arguments: KeptStop.allCases, [false, true])
    func otherStopsKeepTheMicClipStillBeingSaved(_ stop: KeptStop, databaseFreesUp: Bool)
        async throws
    {
        let rig = try SaveRig()
        defer { rig.remove() }
        let stopping = StopTask()
        let (recorder, writer) = (rig.recorder, rig.writer)
        rig.onRetry.withLock {
            $0 = { _ in
                if databaseFreesUp { try? writer.database.execute("COMMIT") }
                stopping.begin {
                    switch stop {
                    case .away:
                        var state = RecordingState()
                        state.isAway = true
                        await recorder.apply(state)
                    case .sleep: await recorder.setAsleep(true, start: 1)
                    case .quit: await recorder.stop()
                    }
                }
            }
        }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await stopping.finish()
        if !databaseFreesUp { try rig.unlock() }
        #expect(try rig.restart().errors == [])

        let first = try #require(try rig.rows().first)
        #expect(abs(first.startedAt.timeIntervalSince(rig.start)) < 1)
        await recorder.stop()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseKeepsAnEarlierClipThatIsWaitingToBeSaved(
        stream: AudioStream
    ) async throws {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let pause = StopTask()
        let (recorder, paused) = (rig.recorder, rig.paused)
        rig.onRetry.withLock {
            $0 = { save in
                guard save == 2 else { return }
                paused.withLock { $0 = true }
                pause.begin { await recorder.apply(rig.state(paused: true)) }
            }
        }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 61)
        try await pause.finish()
        try rig.unlock()

        #expect(rig.files() == 2)
        #expect(try rig.restart().recovered == 1)
        let rows = try rig.rows()
        #expect(rows.count == 1)
        let first = try #require(rows.first)
        #expect(abs(first.startedAt.timeIntervalSince(rig.start)) < 1)
        await recorder.stop()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseWhileTheRecoveryNoteIsWrittenRemovesTheNoteAndTheClip(
        stream: AudioStream
    ) async throws {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let paused = rig.paused
        let folder = MediaFolder(dataDirectory: rig.context.dataDirectory)
        let noted = OSAllocatedUnfairLock(initialState: false)
        rig.onCheck.withLock {
            $0 = {
                guard PendingMediaRows.count(in: folder) > 0 else { return }
                noted.withLock { $0 = true }
                paused.withLock { $0 = true }
            }
        }
        try await rig.begin()
        try rig.lock()
        await rig.speak(seconds: 31)
        try await waitUntil("the note") { noted.withLock { $0 } }
        await rig.recorder.apply(rig.state(paused: true))
        try rig.unlock()

        #expect(rig.files() == 0)
        #expect(try rig.restart().recovered == 0)
        #expect(try rig.rows().isEmpty)
        await rig.recorder.stop()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseRightAfterTheSaveRemovesTheAudioEvenWhileTheDatabaseIsBusy(
        stream: AudioStream
    ) async throws {
        let rig = try SaveRig(stream)
        defer { rig.remove() }
        let (database, writer, paused) = (rig.context.database, rig.writer, rig.paused)
        let landed = OSAllocatedUnfairLock(initialState: false)
        rig.onCheck.withLock {
            $0 = {
                let rows = try? database.audioSegments.segments(
                    from: .distantPast,
                    to: .distantFuture
                )
                guard rows?.isEmpty == false, !landed.withLock({ $0 }) else { return }
                database.database.whenCommitted {
                    try? writer.database.execute("BEGIN IMMEDIATE")
                    paused.withLock { $0 = true }
                    landed.withLock { $0 = true }
                }
            }
        }
        try await rig.begin()
        await rig.speak(seconds: 31)
        try await waitUntil("the save to land") { landed.withLock { $0 } }
        await rig.recorder.apply(rig.state(paused: true))

        #expect(rig.files() == 0)
        #expect(try rig.rows().count == 1)
        try rig.unlock()
        await rig.recorder.apply(rig.state(paused: true))
        #expect(try rig.rows().isEmpty)
        await rig.recorder.stop()
        #expect(rig.handler.chunks.isEmpty)
    }
}
