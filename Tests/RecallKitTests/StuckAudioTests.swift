import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import RecallTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallKit

final class GeneratedInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var send: (@Sendable (AudioSamples) -> Void)?
    private var holds: Bool
    private var held: [CheckedContinuation<Void, Never>] = []
    private var starts = 0
    private var stops = 0
    private var open = 0
    private var most = 0
    private var holdsStop = false
    private var report: (@Sendable (String) -> Void)?
    private let isPaused: @Sendable () -> Bool

    init(holdsStart: Bool = false, isPaused: @escaping @Sendable () -> Bool) {
        holds = holdsStart
        self.isPaused = isPaused
    }

    func savePermission(generation: Int) -> AudioSavePermission {
        AudioSavePermission(automatic: false) { [isPaused] in !isPaused() }
    }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        await withCheckedContinuation { continuation in
            let waits = lock.withLock {
                starts += 1
                open += 1
                most = max(most, open)
                if holds { held.append(continuation) }
                return holds
            }
            if !waits { continuation.resume() }
        }
        lock.withLock {
            send = onSamples
            report = onStop
        }
    }

    func stop() async {
        await withCheckedContinuation { continuation in
            let waits = lock.withLock {
                stops += 1
                if holdsStop { held.append(continuation) }
                return holdsStop
            }
            if !waits { continuation.resume() }
        }
        lock.withLock {
            send = nil
            open -= 1
        }
    }

    func holdNextStart() { lock.withLock { holds = true } }

    func changeDevice() { lock.withLock { report }?("the microphone changed") }

    func holdStop() { lock.withLock { holdsStop = true } }

    var stopCount: Int { lock.withLock { stops } }

    var isOn: Bool { lock.withLock { send != nil } }

    var startCount: Int { lock.withLock { starts } }

    var mostOpenAtOnce: Int { lock.withLock { most } }

    func release() {
        let waiting = lock.withLock {
            defer { held = [] }
            holds = false
            holdsStop = false
            return held
        }
        waiting.forEach { $0.resume() }
    }

    func speak(seconds: Int, from start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        let deliver = lock.withLock { send }
        for second in 0..<seconds {
            deliver?(
                AudioSamples(
                    samples: (0..<16_000).map { Float(sin(Double($0) / 12)) * 0.3 },
                    startedAt: start.addingTimeInterval(Double(second)),
                    heardAt: .now
                )
            )
        }
    }
}

struct QuietHandler: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
}

private actor WaitingHandler: AudioChunkHandler {
    private var waiting: [AudioSegment] = []
    var count: Int { waiting.count }

    func handle(_ chunk: AudioChunk) async throws {
        if let clip = chunk.audioSegment { waiting.append(clip) }
    }

    func discardWaiting(_ speech: PausedSpeech) async -> [AudioSegment] {
        defer { waiting = [] }
        return waiting
    }
}

private final class SteppedClock: Sendable {
    private let offset = OSAllocatedUnfairLock(initialState: Duration.zero)
    var now: ContinuousClock.Instant { ContinuousClock.now + offset.withLock { $0 } }
    func advance(_ step: Duration) { offset.withLock { $0 += step } }
}

private actor PauseCount: CaptureSource {
    nonisolated let name: String
    private nonisolated let wrapped: AwayAwareSource
    private nonisolated let pauses = OSAllocatedUnfairLock(initialState: 0)
    private var holdsNext = false
    private var held: CheckedContinuation<Void, Never>?

    init(_ wrapped: AwayAwareSource) {
        name = wrapped.name
        self.wrapped = wrapped
    }

    nonisolated var handedOver: Int { pauses.withLock { $0 } }
    var isHolding: Bool { held != nil }

    func holdNextPause() { holdsNext = true }

    func handOverThePause() {
        held?.resume()
        held = nil
    }

    func start() async throws { try await wrapped.start() }
    func stop() async { await wrapped.stop() }
    func apply(_ state: RecordingState) async { await wrapped.apply(state) }
    func statusLine() async -> String { await wrapped.statusLine() }
    func statusDetails() async -> [String] { await wrapped.statusDetails() }
    func discardBuffered() async { await wrapped.discardBuffered() }
    func mayStartAgain(_ state: RecordingState) async -> Bool { await wrapped.mayStartAgain(state) }

    func saveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> Task<Void, Never>? {
        await wrapped.saveBuffered(capturedIn: ranges)
    }

    func saveSpeechAtNextPause(heardBy cutoff: Date) async -> Bool {
        await wrapped.saveSpeechAtNextPause(heardBy: cutoff)
    }

    func askToSaveBuffered(capturedIn ranges: [ClosedRange<Date>]) async -> EarlySaveAnswer {
        await wrapped.askToSaveBuffered(capturedIn: ranges)
    }

    func apply(_ state: RecordingState, order: Int) async {
        if state.paused {
            if holdsNext {
                holdsNext = false
                await withCheckedContinuation { held = $0 }
            }
            pauses.withLock { $0 += 1 }
        }
        await wrapped.apply(state, order: order)
    }
}

struct AudioRig {
    let control: RecordingControl
    let gate = AwayGate()
    let input: GeneratedInput
    let recorder: AudioRecorder
    let database: RecallDatabase
    let source: AwayAwareSource
    fileprivate let counted: PauseCount

    let other: GeneratedInput?

    init(
        _ stream: AudioStream,
        holdsStart: Bool = false,
        with second: AudioStream? = nil,
        handler: any AudioChunkHandler = QuietHandler(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) throws {
        let folder = temporaryFolder()
        control = RecordingControl(dataDirectory: folder)
        try control.write(RecordingState(callMode: true))
        let pause = SavedPause(control: control)
        input = GeneratedInput(holdsStart: holdsStart, isPaused: { pause.isPaused })
        other = second.map { _ in GeneratedInput(isPaused: { pause.isPaused }) }
        var inputs: [AudioStream: any AudioInput] = [stream: input]
        if let second { inputs[second] = other }
        database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
        let gate = gate
        recorder = AudioRecorder(
            context: CaptureContext(
                config: RecallConfig(dataDirectory: folder),
                hardware: .light,
                database: database,
                mediaFiles: LazyMediaFiles {
                    try EncryptedFileStore(
                        dataDirectory: folder,
                        key: DatabaseKey.random(),
                        playbackFolder: folder.appendingPathComponent("playback")
                    )
                }
            ),
            chunkHandler: handler,
            inputs: inputs,
            options: AudioRecorderOptions(streams: Set(inputs.keys), keepsSilence: true),
            timing: RetryTiming(afterInterruption: 0.05),
            workFolder: folder.appendingPathComponent("work"),
            watchesSleep: false,
            isAway: { gate.stopsAudio || pause.isPaused },
            now: now
        )
        source = AwayAwareSource(wrapping: recorder, gate: gate)
        counted = PauseCount(source)
    }

    var pausesHandedOver: Int { counted.handedOver }

    func saved() throws -> Int {
        try database.audioSegments.segments(from: .distantPast, to: .distantFuture).count
    }

    func live(
        with others: [any StatusSource] = [],
        limit: Duration = .seconds(1)
    ) -> LiveSources {
        LiveSources(
            sources: [counted] + others,
            stopWait: { _ in try await Task.sleep(for: .milliseconds(500)) },
            answerWait: { _ in try await Task.sleep(for: limit) }
        )
    }
}

@Suite(.serialized, .timeLimit(.minutes(4))) struct StuckAudioTests {
    enum Ending: CaseIterable, Sendable { case paused, locked, stopped, resumed }

    @Test(arguments: [AudioStream.mic, .system], Ending.allCases)
    func aStartThatFinishesLateEndsWhereItShould(stream: AudioStream, ending: Ending) async throws {
        let rig = try AudioRig(stream, holdsStart: true)
        let live = rig.live()
        await live.start(control: rig.control)
        #expect(await live.statusLines() == ["Audio: not answering after 10 s"])

        switch ending {
        case .paused:
            try rig.control.update { $0.paused = true }
            await live.follow(rig.control)
        case .locked:
            rig.gate.set(.screenLocked, active: true)
            await live.follow(rig.control)
        case .stopped:
            await live.stop()
        case .resumed:
            try rig.control.update { $0.paused = true }
            await live.follow(rig.control)
            try rig.control.update { $0.paused = false }
            await live.follow(rig.control)
        }
        rig.input.release()
        if ending == .stopped {
            await live.lateStopsFinished()
        } else {
            try await waitUntil {
                await live.statusLines().first?.contains("not answering") == false
            }
            #expect(await live.statusLines().first?.contains("not answering") == false)
        }
        if ending == .resumed {
            try await waitUntil { rig.input.isOn }
            #expect(rig.input.isOn)
        } else {
            try await waitUntil { !rig.input.isOn }
            try await Task.sleep(for: .seconds(1))
            #expect(!rig.input.isOn)
        }
        if ending == .resumed {
            var from = Date(timeIntervalSince1970: 1_800_000_000)
            try await waitUntil {
                rig.input.speak(seconds: 40, from: from)
                from += 100
                try await Task.sleep(for: .milliseconds(500))
                return try rig.saved() > 0
            }
            #expect(try rig.saved() > 0)
            #expect(rig.input.isOn)
        } else {
            rig.input.speak(seconds: 40)
            try await Task.sleep(for: .milliseconds(500))
            #expect(try rig.saved() == 0)
        }
        #expect(rig.input.mostOpenAtOnce == 1)
        let restarts = ending == .resumed ? rig.pausesHandedOver : 0
        #expect(rig.input.startCount <= 1 + restarts)
        #expect(rig.pausesHandedOver <= 20)
        await live.stop()
        await live.lateStopsFinished()
        #expect(!rig.input.isOn)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseHandedOverAfterResumeRestartsTheRecorderAndLeavesItOn(
        stream: AudioStream
    ) async throws {
        let rig = try AudioRig(stream, holdsStart: true)
        let live = rig.live()
        await live.start(control: rig.control)
        try rig.control.update { $0.paused = true }
        await live.follow(rig.control)
        rig.input.release()
        try await waitUntil("the recorder to stop") {
            rig.input.stopCount == 1 && !rig.input.isOn
        }
        #expect(rig.input.stopCount == 1)

        try rig.control.update { $0.paused = false }
        await live.follow(rig.control)
        try await waitUntil("the recorder to start again") { rig.input.isOn }
        #expect(rig.input.startCount >= 2)

        await rig.counted.holdNextPause()
        let pausedFrom = Date(timeIntervalSince1970: 1_800_000_100)
        try rig.control.update { $0.paused = true }
        let paused = try rig.control.read()
        rig.input.speak(seconds: 40, from: pausedFrom)
        try rig.control.update { $0.paused = false }
        await live.controlChanged(rig.control, seen: paused)
        try await waitUntil("the held pause") {
            await rig.counted.isHolding && rig.input.isOn
        }
        try #require(await rig.counted.isHolding)
        #expect(rig.input.isOn)
        try await Task.sleep(for: .seconds(1))
        let before = rig.input.startCount
        await rig.counted.handOverThePause()
        try await waitUntil("the restart after the late pause") {
            rig.input.startCount > before && rig.input.isOn
        }
        #expect(rig.input.startCount > before)
        #expect(rig.input.isOn)

        var from = Date(timeIntervalSince1970: 1_800_000_200)
        try await waitUntil("saved speech") {
            rig.input.speak(seconds: 40, from: from)
            from += 100
            try await Task.sleep(for: .milliseconds(500))
            return try rig.saved() > 0
        }
        #expect(rig.input.isOn)
        let saved = try rig.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        #expect(!saved.isEmpty)
        #expect(saved.allSatisfy { $0.startedAt >= pausedFrom.addingTimeInterval(40) })
        #expect(rig.input.mostOpenAtOnce == 1)
        #expect(rig.input.startCount <= 1 + rig.pausesHandedOver)
        #expect(rig.pausesHandedOver <= 20)
        await live.stop()
        await live.lateStopsFinished()
        #expect(!rig.input.isOn)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aPauseDropsSoundAlreadyCollectedWithoutWaitingForTheStuckSource(
        stream: AudioStream
    ) async throws {
        let rig = try AudioRig(stream)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = rig.live(with: [stuck], limit: .seconds(3_600))
        let starting = Task { await live.start(control: rig.control) }
        await stuck.waitUntilStartIsEntered()
        #expect(rig.input.isOn)
        rig.input.speak(seconds: 8)
        try await waitUntil { await rig.recorder.isHoldingAudio() }
        #expect(await rig.recorder.isHoldingAudio())

        try rig.control.update { $0.paused = true }
        rig.input.speak(seconds: 40, from: Date(timeIntervalSince1970: 1_800_000_100))
        try await waitUntil { !rig.input.isOn }
        #expect(!rig.input.isOn)
        #expect(await !rig.recorder.isHoldingAudio())

        await stuck.releaseStart()
        await starting.value
        await live.stop()
        #expect(try rig.saved() == 0)
    }

    @Test(arguments: [AudioStream.mic, .system], [false, true])
    func thePausedSecondsAreNotKeptWhenThePauseEndsBeforeTheLineMoves(
        stream: AudioStream,
        recordersHeardOfIt: Bool
    ) async throws {
        let rig = try AudioRig(stream)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = rig.live(with: [stuck], limit: .seconds(3_600))
        let starting = Task { await live.start(control: rig.control) }
        await stuck.waitUntilStartIsEntered()
        rig.input.speak(seconds: 8)
        try await waitUntil { await rig.recorder.isHoldingAudio() }

        let pausedFrom = Date(timeIntervalSince1970: 1_800_000_100)
        try rig.control.update { $0.paused = true }
        if recordersHeardOfIt { try await waitUntil { !rig.input.isOn } }
        #expect(rig.input.isOn != recordersHeardOfIt)
        rig.input.speak(seconds: 40, from: pausedFrom)
        try rig.control.update { $0.paused = false }
        await stuck.releaseStart()
        await starting.value
        try await waitUntil { rig.input.isOn }
        #expect(rig.input.isOn)
        rig.input.speak(seconds: 40, from: Date(timeIntervalSince1970: 1_800_000_200))
        try await waitUntil { try rig.saved() > 0 }
        await live.stop()
        await live.lateStopsFinished()

        let saved = try rig.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
        #expect(!saved.isEmpty)
        let pausedUntil = pausedFrom.addingTimeInterval(40)
        #expect(saved.allSatisfy { $0.endedAt <= pausedFrom || $0.startedAt >= pausedUntil })
    }

    @Test(arguments: [AudioStream.mic, .system])
    func nothingIsSavedAfterAPauseWhoseStopIsNeverAnswered(stream: AudioStream) async throws {
        let rig = try AudioRig(stream)
        let later = LifecycleSource(name: "Later")
        let live = rig.live(with: [later])
        await live.start(control: rig.control)
        rig.input.speak(seconds: 8)
        try await waitUntil { await rig.recorder.isHoldingAudio() }
        rig.input.holdStop()

        try rig.control.update { $0.paused = true }
        try await waitUntil { rig.input.stopCount == 1 }
        #expect(rig.input.stopCount == 1)
        #expect(rig.input.isOn)
        rig.input.speak(seconds: 40, from: Date(timeIntervalSince1970: 1_800_000_100))
        try await waitUntil { await later.lastApplied?.paused == true }
        #expect(await later.lastApplied?.paused == true)
        try await waitUntil { await live.report().stillStopping == ["Audio"] }
        #expect(await live.report().stillStopping == ["Audio"])
        #expect(try rig.saved() == 0)

        await live.stop()
        rig.input.speak(seconds: 40, from: Date(timeIntervalSince1970: 1_800_000_200))
        rig.input.release()
        await live.lateStopsFinished()
        #expect(!rig.input.isOn)
        #expect(await !rig.recorder.isHoldingAudio())
        #expect(try rig.saved() == 0)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aStuckStopHoldsBackNeitherOtherRecordersNorTheClipsWaitingForText(
        stream: AudioStream
    ) async throws {
        let handler = WaitingHandler()
        let rig = try AudioRig(stream, handler: handler)
        let later = LifecycleSource(name: "Later")
        let live = rig.live(with: [later], limit: .seconds(3_600))
        await live.start(control: rig.control)
        rig.input.speak(seconds: 80)
        try await waitUntil { await handler.count > 0 }
        #expect(await handler.count > 0)
        #expect(try rig.saved() > 0)
        rig.input.holdStop()

        try rig.control.update { $0.paused = true }
        try await waitUntil { await later.lastApplied?.paused == true }
        #expect(await later.lastApplied?.paused == true)
        try await waitUntil { try rig.saved() == 0 }
        #expect(try rig.saved() == 0)
        #expect(await handler.count == 0)
        #expect(rig.input.isOn)

        rig.input.release()
        await live.stop()
        await live.lateStopsFinished()
        #expect(try rig.saved() == 0)
    }

    @Test func aMicrophoneThatNeverReopensIsShownWhileRecordingAndWhilePaused() async throws {
        let clock = SteppedClock()
        let rig = try AudioRig(.mic, now: { clock.now })
        let live = rig.live(limit: .seconds(60))
        await live.start(control: rig.control)
        #expect(rig.input.isOn)
        rig.input.holdNextStart()
        rig.input.changeDevice()
        try await waitUntil { rig.input.startCount == 2 }
        #expect(rig.input.startCount == 2)
        try rig.control.update { $0.paused = true }
        await live.follow(rig.control)
        #expect(await !live.report().pauseConfirmed)
        #expect(await live.report().stillStopping == [])
        try rig.control.update { $0.paused = false }
        await live.follow(rig.control)
        clock.advance(.seconds(11))
        #expect(await live.report().trouble.contains(.microphone))
        #expect(await live.report().stillStopping == [])

        try rig.control.update { $0.paused = true }
        await live.follow(rig.control)
        #expect(await live.report().stillStopping == ["Audio"])
        try rig.control.update { $0.paused = false }
        await live.follow(rig.control)
        #expect(await live.report().trouble.contains(.microphone))

        rig.input.release()
        try await waitUntil { await !live.report().trouble.contains(.microphone) }
        #expect(await !live.report().trouble.contains(.microphone))
        #expect(await live.statusLines().first?.hasPrefix("Audio: mic recording") == true)
        await live.stop()
        #expect(!rig.input.isOn)
    }

    @Test func aStuckMicrophoneDoesNotKeepSystemSoundFromStartingPausingOrBeingDropped()
        async throws
    {
        let rig = try AudioRig(.mic, holdsStart: true, with: .system)
        let system = try #require(rig.other)
        let live = rig.live(limit: .seconds(5))
        let starting = Task { await live.start(control: rig.control) }
        try await waitUntil { system.isOn }
        #expect(system.isOn)
        await starting.value
        system.speak(seconds: 8)
        try await waitUntil { await rig.recorder.isHoldingAudio() }
        #expect(await rig.recorder.isHoldingAudio())

        #expect(await live.discardBuffered())
        #expect(await !rig.recorder.isHoldingAudio())

        system.speak(seconds: 8, from: Date(timeIntervalSince1970: 1_800_000_100))
        try await waitUntil { await rig.recorder.isHoldingAudio() }
        try rig.control.update { $0.paused = true }
        try await waitUntil { !system.isOn }
        #expect(!system.isOn)
        #expect(await !rig.recorder.isHoldingAudio())
        rig.input.release()
        await live.stop()
        await live.lateStopsFinished()
        #expect(!rig.input.isOn)
        #expect(try rig.saved() == 0)
    }

    @Test(arguments: [AudioStream.mic, .system])
    func quickChangesWhileStuckCanEndOnRecording(stream: AudioStream) async throws {
        let rig = try AudioRig(stream)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = rig.live(with: [stuck])
        let starting = Task { await live.start(control: rig.control) }
        await stuck.waitUntilStartIsEntered()
        for paused in [true, false, true, false] {
            try rig.control.update { $0.paused = paused }
            try await Task.sleep(for: .milliseconds(300))
        }
        await stuck.releaseStart()
        await starting.value
        try await waitUntil {
            await stuck.lastApplied?.paused == false && rig.input.isOn
        }
        try await Task.sleep(for: .seconds(1))
        #expect(rig.input.isOn)
        #expect(await stuck.lastApplied?.paused == false)
        await live.stop()
        await live.lateStopsFinished()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func quickChangesWhileStuckEndOnTheNewestChoice(stream: AudioStream) async throws {
        let rig = try AudioRig(stream)
        let stuck = LifecycleSource(name: "Stuck")
        await stuck.holdNextStart()
        let live = rig.live(with: [stuck])
        let starting = Task { await live.start(control: rig.control) }
        await stuck.waitUntilStartIsEntered()
        for paused in [true, false, true, false, true] {
            try rig.control.update {
                $0.paused = paused
                if paused { $0.pausedUntil = Date().addingTimeInterval(3_600) }
            }
            try await Task.sleep(for: .milliseconds(300))
        }
        rig.input.speak(seconds: 40)
        try await waitUntil { !rig.input.isOn }
        await stuck.releaseStart()
        await starting.value
        try await waitUntil { await stuck.lastApplied?.paused == true }
        try await Task.sleep(for: .seconds(1))
        #expect(!rig.input.isOn)
        #expect(await stuck.lastApplied?.paused == true)
        #expect(try rig.saved() == 0)

        try rig.control.update { $0.paused = false }
        try await waitUntil { rig.input.isOn }
        #expect(rig.input.isOn)
        await live.stop()
        await live.lateStopsFinished()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func soundIsNotSavedWhileTheSavedPauseCannotBeRead(stream: AudioStream) async throws {
        let rig = try AudioRig(stream)
        let live = rig.live(limit: .seconds(60))
        await live.start(control: rig.control)
        #expect(rig.input.isOn)
        try Data("{\"paused\": fal".utf8).write(to: rig.control.fileURL)
        rig.input.speak(seconds: 40)
        try await waitUntil { !rig.input.isOn }
        #expect(!rig.input.isOn)
        try rig.control.write(RecordingState(callMode: true))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0],
            ofItemAtPath: rig.control.fileURL.path
        )
        #expect(SavedPause(control: rig.control).isPaused)
        await live.stop()
        #expect(try rig.saved() == 0)
    }
}
