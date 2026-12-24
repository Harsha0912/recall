import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private struct GapRig {
    let context: CaptureContext
    let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
    let mic: FakeAudioInput
    let recorder: AudioRecorder
    let gaps = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
    let away = OSAllocatedUnfairLock(initialState: false)

    init(
        permission: AudioPermission = .granted,
        failingStarts: Int = 0,
        failingWith failure: any Error = CocoaError(.fileLocking)
    ) throws {
        context = try makeTestContext()
        let (clock, gaps, away) = (clock, gaps, away)
        mic = FakeAudioInput(
            permission: permission,
            failingStarts: failingStarts,
            failingWith: failure,
            heard: { clock.heard(at: $0) }
        )
        recorder = AudioRecorder(
            context: context,
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            isAway: { away.withLock { $0 } },
            now: { clock.instant }
        )
        recorder.onMicrophoneGap { gap in gaps.withLock { $0.append(gap) } }
    }

    var reported: [ClosedRange<Date>] { gaps.withLock { $0 } }

    func at(_ seconds: Double) -> Date { clock.wall(at: seconds) }

    func speak(from: Double, to: Double) {
        mic.push(TestAudio.syllables(seconds: to - from), startingAt: at(from))
        clock.set(at(to))
    }

    func close() async {
        await recorder.stop()
        await recorder.waitForChunkHandler()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

private func expect(_ gap: ClosedRange<Date>?, from: Date, to: Date) {
    #expect(gap.map { abs($0.lowerBound.timeIntervalSince(from)) < 0.01 } == true)
    #expect(gap.map { abs($0.upperBound.timeIntervalSince(to)) < 0.01 } == true)
}

@Suite(.timeLimit(.minutes(5))) struct MicrophoneGapTests {
    @Test(arguments: [true, false])
    func aRestartedMicrophoneReportsWhatItMissed(changed: Bool) async throws {
        let rig = try GapRig()
        try await rig.recorder.start()
        rig.speak(from: 0, to: 3)
        if changed {
            rig.mic.interrupt()
            await rig.mic.started(times: 2)
        }
        let back = changed ? 4.5 : 3
        rig.speak(from: back, to: back + 3)
        #expect(rig.reported.count == (changed ? 1 : 0))
        if changed { expect(rig.reported.first, from: rig.at(3), to: rig.at(4.5)) }
        #expect(rig.recorder.openMicrophoneGap == nil)
        await rig.close()
    }

    @Test(arguments: [0.5, 2])
    func aStalledMicrophoneCountsOnceASecondIsMissing(stall: Double) async throws {
        let rig = try GapRig()
        try await rig.recorder.start()
        rig.speak(from: 0, to: 3)
        rig.clock.set(rig.at(3 + stall))
        #expect((rig.recorder.openMicrophoneGap != nil) == (stall >= 1))
        rig.speak(from: 3 + stall, to: 5 + stall)
        #expect(rig.reported.count == (stall >= 1 ? 1 : 0))
        #expect(rig.recorder.openMicrophoneGap == nil)
        await rig.close()
    }

    @Test func aMicrophoneThatNeverComesBackIsStillMissing() async throws {
        let rig = try GapRig()
        try await rig.recorder.start()
        rig.speak(from: 0, to: 3)
        rig.mic.interrupt()
        await rig.mic.started(times: 2)
        rig.clock.set(rig.at(20))
        expect(rig.recorder.openMicrophoneGap, from: rig.at(3), to: rig.at(20))
        #expect(rig.reported.isEmpty)
        await rig.close()
    }

    @Test func aMicrophoneWithoutPermissionIsMissing() async throws {
        let rig = try GapRig(permission: .missing("Microphone"))
        try await rig.recorder.start()
        #expect(rig.recorder.openMicrophoneGap == nil)
        rig.clock.set(rig.at(20))
        #expect(rig.recorder.openMicrophoneGap != nil)
        await rig.close()
    }

    @Test func aMacWithoutAMicrophoneMissesNothing() async throws {
        let rig = try GapRig(failingStarts: .max, failingWith: AudioInputError.noDevice("mic"))
        rig.mic.connect(false)
        try await rig.recorder.start()
        rig.clock.set(rig.at(20))
        #expect(rig.recorder.openMicrophoneGap == nil)
        #expect(rig.reported.isEmpty)
        await rig.close()
    }

    @Test(arguments: [true, false])
    func aDeviceLookupThatHangsDoesNotHoldUpAPauseOrADelete(pause: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clock = TestClock(Date() - 100)
        let mic = FakeAudioInput(heard: { clock.heard(at: $0) })
        mic.hangDeviceLookup()
        defer { mic.finishDeviceLookup() }
        let source = FakeSystemAudioSource(
            apps: [ListedApp(processID: 10, bundleID: "com.example.call")],
            heard: { clock.heard(at: $0) }
        )
        let system = SystemAudioInput(
            silencedApps: { AudioSilence(bundleIDs: []) },
            source: source,
            savedControl: { RecordingState(callMode: true) },
            runningApps: { source.listed },
            now: { clock.instant },
            refreshInterval: nil,
            deadline: .anHour,
            sourceDeadline: .anHour,
            filterDeadline: .anHour,
            ledger: AudioHoldLedger(write: { _ in })
        )
        let handler = CollectingHandler()
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: handler,
            inputs: [.mic: mic, .system: system],
            options: AudioRecorderOptions(),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            now: { clock.instant }
        )
        await recorder.apply(RecordingState(callMode: true))
        let start = Task { try await recorder.start() }
        try await waitUntil("the device lookup and the capture") {
            mic.isLookingForDevice && source.isRunning
        }
        source.push(TestAudio.syllables(seconds: 3), startingAt: clock.now)
        clock.set(clock.now + 3)
        await system.refreshFilter()
        try await waitUntil("the recorder to hold sound") { await recorder.isHoldingAudio() }

        let isDone = OSAllocatedUnfairLock(initialState: false)
        let stopping = Task {
            if pause {
                await recorder.apply(RecordingState(paused: true))
            } else {
                await recorder.discardBuffered()
            }
            isDone.withLock { $0 = true }
        }
        try await waitUntil("the work to end") { isDone.withLock { $0 } }
        #expect(mic.isLookingForDevice)
        #expect(await !recorder.isHoldingAudio())
        mic.finishDeviceLookup()
        await stopping.value
        try await start.value
        #expect(mic.startCount == (pause ? 0 : 1))
        await recorder.stop()
        await recorder.waitForChunkHandler()
        #expect(handler.chunks.isEmpty)
        let saved = try context.database.audioSegments.segments(
            from: .distantPast,
            to: .distantFuture
        )
        #expect(saved.isEmpty)
    }

    @Test(arguments: [true, false])
    func aBriefNoDeviceErrorDoesNotHideTheGap(comesBack: Bool) async throws {
        let rig = try GapRig(failingStarts: 1, failingWith: AudioInputError.noDevice("mic"))
        try await rig.recorder.start()
        await rig.mic.started(times: 2)
        rig.clock.set(rig.at(12))
        #expect(rig.recorder.openMicrophoneGap != nil)
        if comesBack {
            rig.speak(from: 12, to: 14)
            #expect(rig.reported.count == 1)
            expect(rig.reported.first, from: rig.at(0), to: rig.at(12))
            #expect(rig.recorder.openMicrophoneGap == nil)
        }
        await rig.close()
    }

    @Test func anUnpluggedMicrophoneIsMissingUntilRecallKnowsAndOnceItIsBack() {
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let gaps = MicrophoneGaps(now: { clock.instant })
        let reported = OSAllocatedUnfairLock(initialState: 0)
        gaps.onGap { _ in reported.withLock { $0 += 1 } }
        func start(at second: Double, connected: Bool) {
            clock.set(clock.wall(at: second))
            gaps.starting(hasMicrophone: connected)
        }
        gaps.turnOn()
        start(at: 2, connected: false)
        #expect(reported.withLock { $0 } == 1)
        start(at: 30, connected: false)
        clock.set(clock.wall(at: 40))
        #expect(gaps.open == nil)
        #expect(reported.withLock { $0 } == 1)
        start(at: 50, connected: true)
        #expect(gaps.open != nil)
        let start = clock.wall(at: 51)
        gaps.hear(
            AudioSamples(
                samples: TestAudio.silence(seconds: 1),
                startedAt: start,
                heardAt: clock.heard(at: start)
            )
        )
        #expect(reported.withLock { $0 } == 2)
        clock.set(clock.wall(at: 52))
        #expect(gaps.open == nil)
    }

    enum Stop: CaseIterable, Sendable {
        case sleep, pause, lock
    }

    @Test(arguments: Stop.allCases)
    func timeAsleepPausedOrLockedIsNotAGap(_ stop: Stop) async throws {
        let rig = try GapRig()
        try await rig.recorder.start()
        rig.speak(from: 0, to: 3)
        switch stop {
        case .sleep: await rig.recorder.setAsleep(true, start: 1)
        case .pause: await rig.recorder.apply(RecordingState(paused: true))
        case .lock:
            rig.away.withLock { $0 = true }
            for second in 3..<20 {
                rig.clock.set(rig.at(Double(second) + 1))
                rig.speak(from: Double(second), to: Double(second) + 1)
            }
        }
        if stop != .lock { #expect(rig.recorder.openMicrophoneGap == nil) }
        rig.clock.set(rig.at(20))
        switch stop {
        case .sleep: await rig.recorder.setAsleep(false, start: 1)
        case .pause: await rig.recorder.apply(RecordingState())
        case .lock: rig.away.withLock { $0 = false }
        }
        rig.speak(from: 20.2, to: 23)
        #expect(rig.reported.isEmpty)
        #expect(rig.recorder.openMicrophoneGap == nil)
        rig.mic.interrupt()
        await rig.mic.started(times: stop == .lock ? 2 : 3)
        rig.speak(from: 25, to: 27)
        #expect(rig.reported.count == 1)
        await rig.close()
    }

    @Test(arguments: [true, false])
    func soundLeftOutForAPreviewIsAGapInTheMicrophone(playing: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clock = TestClock(Date(timeIntervalSinceReferenceDate: 800_000_000))
        let mic = FakeAudioInput(heard: { clock.heard(at: $0) })
        let previews = PreviewAudioGate(clock: { clock.instant })
        let gaps = MicrophoneGaps(now: { clock.instant })
        let reported = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
        gaps.onGap { gap in reported.withLock { $0.append(gap) } }
        let queue = ChunkQueue(handler: CollectingHandler())
        let recorder = StreamRecorder(
            input: mic,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .mic),
            timing: .fast,
            previews: previews,
            gaps: gaps,
            isAway: { false },
            now: { clock.instant }
        )
        func speak(_ from: Double, _ to: Double) {
            mic.push(
                TestAudio.syllables(seconds: to - from),
                startingAt: clock.wall(at: from)
            )
            clock.set(clock.wall(at: to))
        }
        await recorder.turnOn(sendingTo: queue)
        speak(0, 3)
        var playback = playing ? previews.start { true } : nil
        speak(3, 6)
        #expect((gaps.open != nil) == playing)
        withExtendedLifetime(playback) {}
        playback = nil
        speak(6, 9)
        #expect(reported.withLock { $0.count } == (playing ? 1 : 0))
        #expect(gaps.open == nil)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
    }
}
