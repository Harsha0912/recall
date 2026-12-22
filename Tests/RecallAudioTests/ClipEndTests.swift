import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private let cue = Float(0.4)
private let answer = Float(0.2)
private let chat = Float(0.1)
private let year = Float(0.3)

private func sound(_ parts: [(level: Float, seconds: Double)]) -> [Float] {
    parts.flatMap { part in
        part.level == 0
            ? TestAudio.noise(seconds: part.seconds, level: 0.0005)
            : TestAudio.tone(seconds: part.seconds, level: part.level)
    }
}

private actor Listener: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var holding: Set<Float>
    private var failing: Set<Float>
    private let wordless: Set<Float>
    private let withoutModel: Set<Float>
    private var waiting: [(level: Float, go: CheckedContinuation<Void, Never>)] = []
    private(set) var heard: [Float: Int] = [:]
    private(set) var seconds = 0.0

    init(
        holding: Set<Float> = [],
        failing: Set<Float> = [],
        wordless: Set<Float> = [],
        withoutModel: Set<Float> = []
    ) {
        self.withoutModel = withoutModel
        self.wordless = wordless
        self.holding = holding
        self.failing = failing
    }

    func isHolding(_ level: Float) -> Bool { waiting.contains { $0.level == level } }

    func letGo(_ level: Float) {
        let held = waiting.filter { $0.level == level }
        waiting.removeAll { $0.level == level }
        held.forEach { $0.go.resume() }
    }

    func prepare() async throws {}

    private static func text(of level: Float) -> String {
        switch level {
        case cue: "my password is"
        case answer: "orchard then coffee"
        case year: "2026 was a good year"
        default: "one moment"
        }
    }

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        seconds += Double(samples.count) / TestAudio.rate
        let step = Int(TestAudio.rate / 10)
        var found: [(level: Float, from: Int, to: Int)] = []
        for start in stride(from: 0, to: samples.count, by: step) {
            let end = min(start + step, samples.count)
            let peak = samples[start..<end].map(abs).max() ?? 0
            guard peak > 0.05 else { continue }
            let level = [cue, answer, chat, year].min { abs($0 - peak) < abs($1 - peak) } ?? chat
            if let last = found.last, last.to == start, last.level == level {
                found[found.count - 1].to = end
            } else {
                found.append((level, start, end))
            }
        }
        for level in Set(found.map(\.level)) {
            heard[level, default: 0] += 1
            if holding.remove(level) != nil {
                await withCheckedContinuation { waiting.append((level, $0)) }
            }
            if failing.contains(level) { throw CocoaError(.featureUnsupported) }
            if withoutModel.contains(level) {
                throw TranscriptionError.modelUnavailable(model: "test", reason: "offline")
            }
        }
        return found.filter { !wordless.contains($0.level) }.map { piece in
            TranscriptSegment(
                start: Double(piece.from) / TestAudio.rate,
                end: Double(piece.to) / TestAudio.rate,
                text: Self.text(of: piece.level)
            )
        }
    }
}

private struct RejectsChat: SpeechCheck {
    func verdict(on samples: [Float]) async -> SpeechVerdict {
        let peak = samples.map(abs).max() ?? 0
        return abs(peak - chat) < 0.02 ? .noSpeech : .speech
    }
}

private actor HeldCheck: SpeechCheck {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    var isHolding: Bool { !waiting.isEmpty }

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
        return .speech
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

extension UnsettledSpeech {
    fileprivate var name: String {
        switch self {
        case .settled: "settled"
        case .waiting: "waiting"
        case .heard: "heard"
        }
    }
}

private struct Stored: StoredAudioReader {
    let files: LazyMediaFiles

    func samples(of segment: AudioSegment) throws -> [Float] {
        try EncryptedAudioReader(mediaFiles: files).samples(of: segment)
    }
}

private struct Call {
    let context: CaptureContext
    let mic: FakeAudioInput
    let system: FakeAudioInput
    let engine: Listener
    let pipeline: TranscriptionPipeline
    let recorder: AudioRecorder
    let control = OSAllocatedUnfairLock(initialState: RecordingState(callMode: true))
    let away = OSAllocatedUnfairLock(initialState: false)
    let waits = OSAllocatedUnfairLock(initialState: 0)
    let start = Date()

    init(
        engine: Listener = Listener(),
        speechCheck: (any SpeechCheck)? = nil,
        closesSlowly: Bool = false
    ) async throws {
        self.engine = engine
        mic = FakeAudioInput(holdingStops: closesSlowly)
        system = FakeAudioInput(holdingStops: closesSlowly)
        context = try makeTestContext()
        pipeline = TranscriptionPipeline(
            engine: engine,
            makeDiarizer: { _ in nil },
            database: context.database,
            storedAudio: Stored(files: context.mediaFiles),
            wait: { [waits] _ in
                waits.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(20))
            }
        )
        recorder = AudioRecorder(
            context: context,
            chunkHandler: pipeline,
            inputs: [.mic: mic, .system: system],
            options: AudioRecorderOptions(),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: speechCheck,
            isAway: { [away] in away.withLock { $0 } },
            savedControl: { [control] in control.withLock { $0 } }
        )
        await recorder.apply(RecordingState(callMode: true))
        try await recorder.start()
        let isRunning = await eventually { [mic, system] in mic.isRunning && system.isRunning }
        try #require(isRunning)
    }

    func input(_ stream: AudioStream) -> FakeAudioInput { stream == .mic ? mic : system }

    func rows(_ stream: AudioStream) throws -> [String] {
        try context.database.transcripts.segments(from: .distantPast, to: .distantFuture)
            .filter { $0.stream == stream && !$0.text.isEmpty }.map(\.text)
    }

    func clips(_ stream: AudioStream) throws -> Int {
        try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
            .filter { $0.stream == stream }.count
    }

    func words(at second: Double) -> [SpokenLine] {
        [
            SpokenLine(
                stream: .mic,
                startedAt: start + second,
                words: .init(redactedText: "orchard then coffee", endedAt: start + second + 1)
            )
        ]
    }

    func hear(at second: Double = 3) async throws -> OtherSide? {
        let worker = try #require(pipeline.heardWords.worker(for: .mic))
        return try await worker.hearOtherSide(of: words(at: second), droppable: nil).heard
    }

    func offered(_ stream: AudioStream = .system) async throws -> String {
        let recorder = try #require(pipeline.heardWords.recorder(for: stream))
        return await recorder.unsettledSpeech(from: start, before: start + 3).name
    }

    func close() async {
        await recorder.stop()
        await recorder.waitForChunkHandler()
        await pipeline.waitUntilIdle()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

struct ClipEndTests {
    @Test(arguments: [AudioStream.mic, .system])
    func aClipIsMatchedWithSpeechThatIsNotSavedYet(speaker: AudioStream) async throws {
        let call = try await Call()
        let asker: AudioStream = speaker == .mic ? .system : .mic
        call.input(asker).push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered(asker)) == "heard" })
        call.input(speaker).push(
            sound([(0, 2.5), (answer, 1.5), (0, 3.5)]),
            startingAt: call.start
        )
        #expect(await eventually { (try? call.rows(speaker).count) == 1 })
        #expect(try call.rows(speaker) == ["[REDACTED:password] then coffee"])
        #expect(try call.clips(asker) == 0)
        #expect(try call.rows(asker).isEmpty)
        #expect(!call.pipeline.heardWords.lines().contains { $0.stream == asker })
        await call.close()
    }

    @Test func anOrdinaryMicrophoneClipDoesNotWait() async throws {
        let call = try await Call()
        call.system.push(sound([(0, 6)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "settled" })
        call.mic.push(sound([(0, 0.5), (answer, 1.5), (0, 3.5)]), startingAt: call.start)
        #expect(await eventually { (try? call.rows(.mic).count) == 1 })
        #expect(try call.rows(.mic) == ["orchard then coffee"])
        #expect(call.waits.withLock { $0 } == 0)
        #expect(await call.engine.heard.values.reduce(0, +) == 1)
        await call.close()
    }

    @Test func onlyTheLastSecondsAreListenedTo() async throws {
        let call = try await Call()
        call.system.push(sound([(0, 0.5), (chat, 12.5), (cue, 1.5)]), startingAt: call.start)
        #expect(
            await eventually {
                guard let heard = try? await call.hear(at: 14.5) else { return false }
                return heard.lines.map(\.words.text) == ["one moment", "my password is"]
            }
        )
        let asked = await call.engine.heard[cue] ?? 0
        #expect(await call.engine.seconds / Double(asked) <= OtherSide.lookBack + 0.01)
        await call.close()
    }

    enum Stop: CaseIterable, Sendable {
        case pause, savedPause, lock, excludedApp, delete, savedDelete, quit, callModeOff
        case stillClosing
    }

    @Test(arguments: Stop.allCases, [false, true])
    func listeningEndsWhenSavingMustStop(_ stop: Stop, whileListening: Bool) async throws {
        let call = try await Call(engine: Listener(holding: whileListening ? [cue] : []))
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "heard" })
        var kept: OtherSide?
        var listening: Task<OtherSide?, any Error>?
        if whileListening {
            listening = Task { try await call.hear() }
            try #require(await eventually { await call.engine.isHolding(cue) })
        } else {
            #expect(
                await eventually { (try? await call.hear())?.lines.count == 1 }
            )
            kept = try await call.hear()
            #expect(kept?.isAllowed() == true)
        }
        switch stop {
        case .pause: await call.recorder.apply(RecordingState(paused: true, callMode: true))
        case .savedPause: call.control.withLock { $0.paused = true }
        case .lock: call.away.withLock { $0 = true }
        case .excludedApp: call.system.setSavingNothing("an excluded app is playing")
        case .delete: await call.recorder.discardBuffered()
        case .savedDelete:
            call.control.withLock { $0.discardBuffersRequestedAt = call.start + 60 }
        case .stillClosing: call.system.setStillClosing(true)
        case .quit: await call.recorder.stop()
        case .callModeOff:
            call.control.withLock { $0.callMode = false }
            await call.recorder.apply(RecordingState())
        }
        if whileListening {
            await call.engine.letGo(cue)
            #expect(try await listening?.value == nil)
        } else {
            #expect(kept?.isAllowed() == false)
        }
        if stop != .quit, stop != .callModeOff {
            #expect(!call.pipeline.heardWords.lines().contains { $0.stream == .system })
            #expect(try call.rows(.system).isEmpty)
        }
        await call.close()
    }

    @Test func aClipIsSavedWhenTheOtherSideNeverSettles() async throws {
        let call = try await Call()
        call.system.setHoldsSound(true)
        call.mic.push(sound([(0, 0.5), (answer, 1.5), (0, 3.5)]), startingAt: call.start)
        #expect(await eventually { (try? call.rows(.mic).count) == 1 })
        let worker = try #require(call.pipeline.heardWords.worker(for: .mic))
        #expect(call.waits.withLock { $0 } == StreamWorker.mostWaits)
        #expect(await worker.waitsRunOut == 1)
        call.mic.push(sound([(chat, 1.5), (0, 3.5)]), startingAt: call.start + 5.5)
        #expect(await eventually { (try? call.rows(.mic).count) == 2 })
        #expect(
            call.waits.withLock { $0 }
                == StreamWorker.mostWaits + StreamWorker.waitsAfterRunningOut
        )
        #expect(try call.clips(.mic) == 2)
        await call.close()
    }

    @Test func aFailureWhileListeningLosesNothingAndSaysNothing() async throws {
        let call = try await Call(engine: Listener(failing: [cue]))
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "heard" })
        #expect(try await call.hear()?.clipStarts.isEmpty == true)
        call.mic.push(sound([(0, 2.5), (chat, 1.5), (0, 3.5)]), startingAt: call.start)
        #expect(await eventually { (try? call.rows(.mic).count) == 1 })
        #expect(try call.rows(.mic) == ["one moment"])
        #expect(await call.pipeline.counts().failed == 0)
        #expect(await call.pipeline.counts().lastError == nil)
        await call.close()
    }

    @Test func aPauseDropsTheClipThatIsListening() async throws {
        let call = try await Call(engine: Listener(holding: [cue]))
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "heard" })
        call.mic.push(sound([(0, 2.5), (answer, 1.5), (0, 3.5)]), startingAt: call.start)
        try #require(await eventually { await call.engine.isHolding(cue) })
        await call.recorder.apply(RecordingState(paused: true, callMode: true))
        await call.engine.letGo(cue)
        await call.pipeline.waitUntilIdle()
        #expect(try call.rows(.mic).isEmpty)
        #expect(await eventually { (try? call.clips(.mic)) == 0 })
        #expect(try call.clips(.system) == 0)
        await call.close()
    }

    @Test func aPauseEndsListeningWhileTheSourcesAreStillClosing() async throws {
        let call = try await Call(engine: Listener(holding: [cue]), closesSlowly: true)
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "heard" })
        call.mic.push(
            sound([(0, 2.5), (answer, 1.5), (0, 3.5), (chat, 1)]),
            startingAt: call.start
        )
        try #require(await eventually { await call.engine.isHolding(cue) })
        let pausing = Task {
            await call.recorder.apply(RecordingState(paused: true, callMode: true))
        }
        try #require(
            await eventually { call.system.isHoldingStop && call.mic.isHoldingStop }
        )
        #expect(await eventually { (try? call.clips(.mic)) == 0 })
        let sides: [AudioStream] = [.mic, .system]
        for stream in sides {
            let recorder = try #require(call.pipeline.heardWords.recorder(for: stream))
            let answer = await recorder.unsettledSpeech(from: call.start, before: call.start + 9)
            #expect(answer.name == "settled")
        }
        await call.engine.letGo(cue)
        await call.pipeline.waitUntilIdle()
        #expect(call.system.isHoldingStop && call.mic.isHoldingStop)
        #expect(await call.engine.heard == [cue: 1, answer: 1])
        #expect(call.pipeline.heardWords.lines().isEmpty)
        #expect(try call.rows(.mic).isEmpty)
        #expect(try call.rows(.system).isEmpty)
        call.system.releaseStop()
        call.mic.releaseStop()
        await pausing.value
        #expect(try call.clips(.mic) == 0)
        #expect(try call.clips(.system) == 0)
        await call.close()
    }

    @Test func aCallThatIsEndingIsWaitedFor() async throws {
        let call = try await Call()
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 1.5)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "heard" })
        call.system.setEnding(.now)
        #expect(try await call.offered() == "waiting")
        call.system.setEnding(nil)
        #expect(try await call.offered() == "heard")
        await call.close()
    }

    @Test(arguments: [false, true])
    func aDroppedClipIsNotOfferedWhileItIsStillBeingChecked(pauses: Bool) async throws {
        let check = HeldCheck()
        let call = try await Call(speechCheck: check)
        call.system.push(sound([(0, 0.5), (cue, 1.5), (0, 3.5)]), startingAt: call.start)
        try #require(await eventually { await check.isHolding })
        #expect(await eventually { (try? await call.offered()) == "heard" })
        if pauses {
            await call.recorder.apply(RecordingState(paused: true, callMode: true))
            await call.recorder.apply(RecordingState(callMode: true))
            try #require(await eventually { call.system.isRunning })
        } else {
            await call.recorder.discardBuffered()
        }
        #expect(try await call.offered() == "settled")
        await check.open()
        await call.recorder.stop()
        await call.recorder.waitForChunkHandler()
        #expect(try call.clips(.system) == 0)
        await call.close()
    }

    @Test func skippedSoundIsNotWaitedFor() {
        let start = Date()
        let sound = SoundOnItsWay(from: start)
        #expect(sound.mayBring(before: start + 3, expectingMore: true))
        #expect(!sound.mayBring(before: start + 3, expectingMore: false))
        sound.arrived(through: start + 3)
        #expect(!sound.mayBring(before: start + 3, expectingMore: true))
        sound.add(start + 2)
        #expect(sound.mayBring(before: start + 3, expectingMore: true))
        sound.removeFirst()
        #expect(!sound.mayBring(before: start + 3, expectingMore: true))
    }

    @Test func soundThatArrivesAfterTheEndIsNotWaitedFor() async throws {
        let call = try await Call()
        await call.recorder.stop()
        call.system.pushLate(sound([(cue, 0.1)]), startingAt: call.start + 1)
        #expect(try await call.offered() == "settled")
        await call.close()
    }

    @Test func soundOnItsWayFromTheCheckIsStillNoticed() async throws {
        let rig = try SystemAudioRig()
        let seen = OSAllocatedUnfairLock<[Bool]>(initialState: [])
        let input = rig.input
        try await input.start(
            onSamples: { [weak input] _ in
                let holds = input?.holdsSound(before: .distantFuture, loudness: -50) ?? false
                seen.withLock { $0.append(holds) }
            },
            onStop: { _ in }
        )
        rig.source.play([10: cue], seconds: 3, from: rig.at(0))
        await rig.survey(at: 3)
        let all = seen.withLock { $0 }
        #expect(!all.isEmpty)
        #expect(all.allSatisfy { $0 })
        #expect(!input.holdsSound(before: .distantFuture, loudness: -50))
        await input.stop()
        _ = await rig.finish()
    }

    @Test func anExcludedAppThatStartsEndsWhatIsBeingListenedTo() async throws {
        let rig = try SystemAudioRig()
        try await rig.input.start(onSamples: { _ in }, onStop: { _ in })
        await rig.survey(at: 1)
        let before = rig.input.speechPermission()
        #expect(before())
        await rig.survey(at: 2)
        #expect(before())
        rig.source.setApps([
            ListedApp(processID: 10, bundleID: "com.example.call"),
            ListedApp(processID: 20, bundleID: "com.example.player"),
        ])
        await rig.survey(at: 3)
        #expect(!before())
        #expect(rig.input.speechPermission()())
        rig.survey.set(AudioSilence(bundleIDs: [], everything: true))
        await rig.survey(at: 6)
        #expect(!rig.input.speechPermission()())
        await rig.input.stop()
        #expect(!rig.input.speechPermission()())
        _ = await rig.finish()
    }

    enum Before: CaseIterable, Sendable {
        case microphoneOnly, call
        case startOfRecording, missingSound, missingOnTheOtherSide, otherSideNotFinished
        case otherSideStopped, clipThatFailed, soundWithoutWords, cueLongAgo
        case clipThatWasNotSaved, soundTheSpeechCheckRejected, speechTooQuietToSave

        var isKnown: Bool { self == .microphoneOnly || self == .call }

        var spoken: Float {
            switch self {
            case .cueLongAgo: cue
            case .speechTooQuietToSave: 0.0035
            default: chat
            }
        }
    }

    @Test(arguments: Before.allCases)
    func anOpeningIsHiddenOnlyWhenTheWordsBeforeItAreUnknown(_ before: Before) async throws {
        let call = try await Call(
            engine: Listener(
                failing: before == .clipThatFailed ? [chat] : [],
                wordless: before == .soundWithoutWords ? [chat] : []
            ),
            speechCheck: before == .soundTheSpeechCheckRejected ? RejectsChat() : nil
        )
        if before == .microphoneOnly {
            await call.recorder.apply(RecordingState())
            try #require(await eventually { !call.system.isRunning })
        } else {
            call.system.push(
                sound([(0, before == .missingOnTheOtherSide ? 15 : 40)]),
                startingAt: call.start + 5
            )
        }
        if before == .call {
            let system = try #require(call.pipeline.heardWords.recorder(for: .system))
            #expect(
                await eventually {
                    !system.losses.mayMiss(
                        from: call.start + 16,
                        to: call.start + 44,
                        hasHeard: { _ in true }
                    )
                }
            )
        }
        if before == .otherSideStopped {
            call.system.stopForGood()
            try #require(await eventually { !call.system.isRunning })
        }
        if before == .otherSideNotFinished { call.system.setHoldsSound(true) }
        if before == .startOfRecording {
            call.mic.push(sound([(0, 2), (year, 1.5), (0, 3.5)]), startingAt: call.start)
        } else {
            let quiet = before == .cueLongAgo ? 11.0 : 4
            let database = call.context.database.database
            if before == .clipThatWasNotSaved {
                try database.execute(
                    "CREATE TRIGGER no_clips BEFORE INSERT ON audio_segments "
                        + "BEGIN SELECT RAISE(ABORT, 'no room'); END"
                )
            }
            call.mic.push(
                sound([(0, 12), (before.spoken, 1), (0, quiet)]),
                startingAt: call.start + 5
            )
            if before == .clipThatWasNotSaved {
                #expect(
                    await eventually {
                        await call.recorder.statusLine().contains("last save failed")
                    }
                )
                try database.execute("DROP TRIGGER no_clips")
            }
            let next = 5 + 13 + quiet + (before == .missingSound ? 1 : 0)
            call.mic.push(
                sound([(0, 1), (year, 1.5), (0, 3.5)]),
                startingAt: call.start + next
            )
        }
        #expect(
            await eventually {
                (try? call.rows(.mic).contains { $0.contains("good year") }) == true
            }
        )
        let expected =
            before.isKnown ? "2026 was a good year" : "[REDACTED:password] was a good year"
        #expect(try call.rows(.mic).last == expected)
        switch before {
        case .clipThatWasNotSaved, .soundTheSpeechCheckRejected, .speechTooQuietToSave:
            #expect(try call.clips(.mic) == 1)
        default: break
        }
        await call.close()
    }

    @Test(arguments: [false, true])
    func aClipWithoutWordsStaysUnknown(modelFails: Bool) async throws {
        let call = try await Call(engine: Listener(withoutModel: modelFails ? [chat] : []))
        await call.recorder.apply(RecordingState())
        call.mic.push(sound([(0, 12), (chat, 1), (0, 16)]), startingAt: call.start + 5)
        #expect(
            await eventually {
                let failed = await call.pipeline.counts().failed > 0
                return modelFails ? failed : (try? call.rows(.mic).count) == 1
            }
        )
        await call.pipeline.waitUntilIdle()
        let recorder = try #require(call.pipeline.heardWords.recorder(for: .mic))
        #expect(
            await eventually {
                !recorder.losses.mayMiss(
                    from: call.start + 13,
                    to: call.start + 23,
                    hasHeard: { _ in true }
                )
            }
        )
        let heard = call.pipeline.heardWords
        #expect(heard.mayMissWords(before: call.start + 23, on: .mic) == modelFails)
        #expect(await eventually { !heard.mayMissWords(before: call.start + 32, on: .mic) })
        await call.close()
    }

    @Test func clipsFromBeforeTheRestartAreUnknown() async throws {
        let call = try await Call()
        let heard = call.pipeline.heardWords
        for second in [-3_600.0, -20, 0, 5] {
            #expect(heard.mayMissWords(before: call.start + second, on: .mic))
            #expect(heard.mayMissWords(before: call.start + second, on: .system))
        }
        await call.close()
    }

    @Test func aClipThatIsNoLongerRememberedIsUnknown() async throws {
        let call = try await Call()
        await call.recorder.apply(RecordingState())
        call.mic.push(sound([(0, 12), (chat, 1), (0, 14)]), startingAt: call.start + 5)
        #expect(await eventually { (try? call.rows(.mic).count) == 1 })
        let heard = call.pipeline.heardWords
        #expect(await eventually { !heard.mayMissWords(before: call.start + 23, on: .mic) })
        for id in 1_000..<1_032 {
            let other = try #require(
                AudioSegment(
                    id: Int64(id),
                    stream: .mic,
                    file: "\(id).m4a",
                    startedAt: call.start,
                    endedAt: call.start,
                    bytes: 1
                ).identity
            )
            _ = heard.hear([], stream: .mic, source: other, deletesBefore: heard.deletes(of: .mic))
        }
        #expect(heard.mayMissWords(before: call.start + 23, on: .mic))
        await call.close()
    }

    @Test func aDeleteAndAPauseMakeTheWordsBeforeUnknown() async throws {
        let call = try await Call()
        let recorder = try #require(call.pipeline.heardWords.recorder(for: .system))
        let losses = recorder.losses
        call.system.push(sound([(0, 60)]), startingAt: call.start)
        #expect(await eventually { (try? await call.offered()) == "settled" })
        for pauses in [false, true] {
            let now = Date()
            #expect(!losses.mayMiss(from: now, to: now, hasHeard: { _ in true }))
            if pauses {
                await call.recorder.apply(RecordingState(paused: true, callMode: true))
            } else {
                await call.recorder.discardBuffered()
            }
            #expect(losses.mayMiss(from: now, to: now, hasHeard: { _ in true }))
            try await Task.sleep(for: .milliseconds(5))
        }
        await call.close()
    }

    @Test func soundWaitingForItsCheckIsNoticedOnlyWhenItIsLoud() {
        let now = ContinuousClock.now
        let start = Date()
        var held = HeldSystemAudio(keptFrom: now)
        func piece(_ level: Float, at second: Double) -> AudioSamples {
            AudioSamples(
                samples: sound([(level, 0.5)]),
                startedAt: start + second,
                heardAt: now + .seconds(second)
            )
        }
        _ = held.hold(piece(0, at: 0))
        #expect(!held.holdsSound(before: start + 5, loudness: -50))
        _ = held.hold(piece(cue, at: 1))
        #expect(held.holdsSound(before: start + 5, loudness: -50))
        #expect(!held.holdsSound(before: start + 1, loudness: -50))
        _ = held.release(surveyedAt: now + .seconds(3))
        #expect(!held.holdsSound(before: start + 5, loudness: -50))
    }
}
