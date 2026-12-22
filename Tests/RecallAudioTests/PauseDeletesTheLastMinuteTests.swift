import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

enum SpeechModelState: Sendable { case ready, missing, unreachable, downloading, listening }

private actor Model: TranscriptionEngine {
    nonisolated let tier = HardwareTier.light
    private var state: SpeechModelState
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var tries = 0

    init(_ state: SpeechModelState) { self.state = state }

    var isHoldingAClip: Bool { !waiting.isEmpty }

    func change(to state: SpeechModelState) { self.state = state }

    func load() {
        state = .ready
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }

    func prepare() async throws {
        tries += 1
        switch state {
        case .ready, .listening: return
        case .missing: throw TranscriptionError.modelUnavailable(model: "test", reason: "offline")
        case .unreachable:
            throw TranscriptionError.modelUnreachable(model: "test", reason: "offline")
        case .downloading: await withCheckedContinuation { waiting.append($0) }
        }
    }

    func transcribe(samples: [Float]) async throws -> [TranscriptSegment] {
        if state == .listening { await withCheckedContinuation { waiting.append($0) } }
        let seconds = Double(samples.count) / TestAudio.rate
        return [
            TranscriptSegment(start: 0, end: seconds, text: "\(Int(seconds.rounded())) seconds")
        ]
    }
}

private struct Rig {
    let context: CaptureContext
    let writer: RecallDatabase
    let model: Model
    let pipeline: TranscriptionPipeline
    let recorder: AudioRecorder
    let saver: AudioSegmentSaver
    let mic = FakeAudioInput()
    let clockJump = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)
    let now = Date()

    init(_ state: SpeechModelState) throws {
        let base = try makeTestContext()
        let url = base.dataDirectory.appendingPathComponent("minute.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        context = CaptureContext(
            config: base.config,
            hardware: base.hardware,
            database: database,
            mediaFiles: base.mediaFiles
        )
        model = Model(state)
        let work = base.dataDirectory.appendingPathComponent("work")
        saver = AudioSegmentSaver(
            database: writer,
            mediaFiles: base.mediaFiles,
            workFolder: work
        )
        pipeline = TranscriptionPipeline(
            engine: model,
            makeDiarizer: { _ in nil },
            database: database,
            storedAudio: EncryptedAudioReader(mediaFiles: base.mediaFiles),
            modelRetry: .milliseconds(20)
        )
        recorder = AudioRecorder(
            context: context,
            chunkHandler: pipeline,
            inputs: [.mic: mic, .system: FakeAudioInput()],
            options: AudioRecorderOptions(),
            timing: .fast,
            workFolder: work,
            watchesSleep: false,
            wallClock: { [clockJump] in Date() + clockJump.withLock { $0 } }
        )
    }

    @discardableResult
    func say(at second: Double, for seconds: Double, stream: AudioStream = .mic) throws
        -> AudioSegment
    {
        try saver.save(
            AudioChunk(
                stream: stream,
                startedAt: now + second,
                samples: TestAudio.tone(seconds: seconds, level: 0.3)
            )
        )
    }

    func pause() async { await recorder.apply(RecordingState(paused: true)) }

    func clips() throws -> [AudioSegment] {
        try writer.audioSegments.segments(from: .distantPast, to: .distantFuture)
    }

    func starts() throws -> [Double] {
        try clips().map { $0.startedAt.timeIntervalSince(now).rounded() }.sorted()
    }

    func texts() throws -> [String] {
        try writer.transcripts.segments(from: .distantPast, to: .distantFuture)
            .sorted { $0.startedAt < $1.startedAt }.map(\.text)
    }

    func files() -> Set<String> {
        let root = context.dataDirectory.appendingPathComponent("media")
        return Set(
            (FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? [])
                .filter { $0.hasSuffix(".m4a.enc") || $0.hasSuffix(".row") }
                .map { "media/\($0)" }
        )
    }

    func close() async {
        await model.load()
        await recorder.stop()
        await recorder.waitForChunkHandler()
        await pipeline.waitUntilIdle()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

struct PauseDeletesTheLastMinuteTests {
    @Test(arguments: [SpeechModelState.missing, .downloading], [AudioStream.mic, .system])
    func onlyWaitingClipsFromTheLastMinuteAreDeleted(
        _ state: SpeechModelState,
        stream: AudioStream
    ) async throws {
        let rig = try Rig(state)
        try await rig.recorder.start()
        for second in [-300.0, -100, -40, -10] { try rig.say(at: second, for: 5, stream: stream) }
        await rig.pipeline.catchUp()
        if state == .downloading {
            #expect(await eventually { await rig.model.isHoldingAClip })
        } else {
            await rig.pipeline.waitUntilIdle()
        }
        await rig.pause()
        #expect(try rig.starts() == [-300, -100])
        #expect(rig.files() == Set(try rig.clips().map(\.file)))
        await rig.model.load()
        await rig.pipeline.catchUp()
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["5 seconds", "5 seconds"])
        await rig.close()
    }

    @Test func aRecentClipHeldUpByTheDownloadIsDeletedToo() async throws {
        let rig = try Rig(.downloading)
        try await rig.recorder.start()
        try rig.say(at: -20, for: 5)
        await rig.pipeline.catchUp()
        #expect(await eventually { await rig.model.isHoldingAClip })
        await rig.pause()
        #expect(try rig.clips().isEmpty)
        #expect(rig.files().isEmpty)
        await rig.model.load()
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts().isEmpty)
        #expect(await rig.pipeline.counts().failed == 0)
        await rig.close()
    }

    @Test func aClipAcrossTheLineKeepsOnlyItsOlderPart() async throws {
        let rig = try Rig(.missing)
        try await rig.recorder.start()
        let whole = try rig.say(at: -90, for: 60)
        let earliest = Date()
        await rig.pause()
        let latest = Date()
        let part = try #require(try rig.clips().first)
        #expect(try rig.clips().count == 1)
        #expect(part.file != whole.file)
        #expect(rig.files() == [part.file])
        #expect(abs(part.startedAt.timeIntervalSince(whole.startedAt)) < 0.001)
        #expect(part.endedAt > earliest - 60.01 && part.endedAt <= latest - 60)
        let sound = try EncryptedAudioReader(mediaFiles: rig.context.mediaFiles).samples(of: part)
        let length = part.endedAt.timeIntervalSince(part.startedAt)
        #expect(abs(Double(sound.count) / TestAudio.rate - length) < 0.2)
        await rig.model.load()
        await rig.pipeline.catchUp()
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["\(Int(length.rounded())) seconds"])
        await rig.close()
    }

    @Test func aClipAcrossTheLineThatCannotBeReadIsDeletedWhole() async throws {
        let rig = try Rig(.missing)
        try await rig.recorder.start()
        let whole = try rig.say(at: -90, for: 60)
        try Data("broken".utf8).write(
            to: rig.context.dataDirectory.appendingPathComponent(whole.file)
        )
        await rig.pause()
        #expect(try rig.clips().isEmpty)
        #expect(rig.files().isEmpty)
        await rig.close()
    }

    @Test(arguments: [SpeechModelState.missing, .downloading])
    func olderClipsStillInLineAreKept(_ state: SpeechModelState) async throws {
        let rig = try Rig(state)
        try await rig.recorder.start()
        rig.mic.push(TestAudio.syllables(seconds: 155), startingAt: rig.now - 400)
        #expect(await eventually { (try? rig.clips().count) ?? 0 >= 4 })
        try rig.say(at: -10, for: 5)
        await rig.pause()
        let kept = try rig.clips()
        #expect(kept.count >= 4)
        #expect(kept.allSatisfy { $0.endedAt < rig.now - 200 })
        await rig.model.load()
        if state == .missing { await rig.pipeline.catchUp() }
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts().count == kept.count)
        #expect(try rig.clips() == kept)
        await rig.close()
    }

    @Test func aBusyDatabaseLosesTheSoundFirstAndItsRowsLater() async throws {
        let rig = try Rig(.missing)
        rig.context.database.database.setBusyTimeout(milliseconds: 0)
        try await rig.recorder.start()
        let old = try rig.say(at: -200, for: 5)
        try rig.say(at: -90, for: 60)
        try rig.say(at: -10, for: 5)
        try rig.writer.database.execute("BEGIN IMMEDIATE")
        await rig.pause()
        #expect(rig.files() == [old.file])
        try rig.writer.database.execute("COMMIT")
        await rig.pause()
        #expect(try rig.clips().map(\.file) == [old.file])
        #expect(rig.files() == [old.file])
        await rig.close()
    }

    @Test func theLastMinuteIsGoneBeforeAPauseWaitsForTheDatabase() async throws {
        let rig = try Rig(.missing)
        rig.context.database.database.setBusyTimeout(milliseconds: 30_000)
        try await rig.recorder.start()
        let whole = try rig.say(at: -90, for: 60)
        let recent = try rig.say(at: -10, for: 5)
        try rig.writer.database.execute("BEGIN IMMEDIATE")
        let pausing = Task { await rig.pause() }
        #expect(await eventually { rig.files().isDisjoint(with: [whole.file, recent.file]) })
        #expect(try rig.clips().count == 2)
        try rig.writer.database.execute("COMMIT")
        await pausing.value
        let kept = try rig.clips()
        #expect(kept.count == 1)
        #expect(rig.files() == Set(kept.map(\.file)))
        await rig.close()
    }

    @Test(arguments: [SpeechModelState.missing, .downloading], [-3_600.0, -10, 50, 3_600])
    func aClockThatJumpsKeepsNothingFromTheLastMinute(
        _ state: SpeechModelState,
        jump: Double
    ) async throws {
        let rig = try Rig(state)
        try await rig.recorder.start()
        let old = try rig.say(at: -400, for: 5)
        rig.mic.push(
            TestAudio.syllables(seconds: 10) + TestAudio.noise(seconds: 4, level: 0.0005),
            startingAt: rig.now - 15
        )
        #expect(await eventually { (try? rig.clips().count) == 2 })
        rig.clockJump.withLock { $0 = jump }
        await rig.pause()
        #expect(try rig.clips().map(\.file) == [old.file])
        #expect(rig.files() == [old.file])
        await rig.close()
    }

    @Test(arguments: [AudioStream.mic, .system])
    func aLongBacklogGetsItsWordsAfterResumeWithoutTheLastMinute(stream: AudioStream) async throws {
        let rig = try Rig(.unreachable)
        try await rig.recorder.start()
        for minute in 2...21 { try rig.say(at: Double(minute) * -60, for: 2, stream: stream) }
        try rig.say(at: -10, for: 5, stream: stream)
        await rig.pipeline.catchUp()
        #expect(await eventually { await rig.model.tries >= 3 })
        await rig.pause()
        #expect(try rig.starts() == (2...21).map { Double($0) * -60 }.sorted())
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts().isEmpty)
        await rig.model.load()
        await rig.recorder.apply(RecordingState())
        #expect(await eventually { (try? rig.texts().count) == 20 })
        #expect(try rig.texts() == Array(repeating: "2 seconds", count: 20))
        await rig.close()
    }

    @Test(arguments: [SpeechModelState.missing, .unreachable])
    func aPauseDoesNotTryAModelThatFailed(_ state: SpeechModelState) async throws {
        let rig = try Rig(state)
        try rig.say(at: -200, for: 5)
        await rig.pipeline.catchUp()
        await rig.pipeline.waitUntilIdle()
        #expect(await rig.model.tries == 1)
        await rig.recorder.apply(RecordingState(paused: true))
        try await rig.recorder.start()
        await rig.pipeline.waitUntilIdle()
        #expect(await rig.model.tries == 1)
        #expect(try rig.starts() == [-200])
        await rig.close()
    }

    @Test func aModelThatLoadsForADeletedClipStillBringsBackOlderOnes() async throws {
        let rig = try Rig(.missing)
        try await rig.recorder.start()
        try rig.say(at: -200, for: 5, stream: .system)
        await rig.pipeline.catchUp()
        await rig.pipeline.waitUntilIdle()
        await rig.model.change(to: .downloading)
        let recent = try rig.say(at: -10, for: 3)
        try await rig.pipeline.handle(
            AudioChunk(
                stream: .mic,
                startedAt: recent.startedAt,
                samples: TestAudio.tone(seconds: 3, level: 0.3),
                audioSegment: recent
            )
        )
        #expect(await eventually { await rig.model.isHoldingAClip })
        await rig.pause()
        await rig.model.load()
        await rig.pipeline.waitUntilIdle()
        await rig.recorder.apply(RecordingState())
        #expect(await eventually { (try? rig.texts()) == ["5 seconds"] })
        #expect(try rig.starts() == [-200])
        await rig.close()
    }

    @Test func aPauseDuringATimedRetryKeepsOnlyOlderSpeech() async throws {
        let rig = try Rig(.unreachable)
        try await rig.recorder.start()
        let old = try rig.say(at: -200, for: 5)
        try rig.say(at: -20, for: 5)
        await rig.pipeline.catchUp()
        #expect(await eventually { await rig.model.tries >= 3 })
        await rig.model.change(to: .downloading)
        #expect(await eventually { await rig.model.isHoldingAClip })
        await rig.pause()
        #expect(rig.files() == [old.file])
        await rig.model.load()
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["5 seconds"])
        #expect(try rig.clips().map(\.file) == [old.file])
        await rig.close()
    }

    @Test func aClipJustGettingItsWordsStaysAndTheNextOneGoes() async throws {
        let rig = try Rig(.listening)
        try await rig.recorder.start()
        let first = try rig.say(at: -20, for: 5)
        try rig.say(at: -10, for: 3)
        await rig.pipeline.catchUp()
        #expect(await eventually { await rig.model.isHoldingAClip })
        await rig.pause()
        #expect(rig.files() == [first.file])
        await rig.model.load()
        await rig.pipeline.waitUntilIdle()
        #expect(try rig.texts() == ["5 seconds"])
        await rig.close()
    }

    @Test func clipsWaitingInARecoveryNoteFollowTheSameRule() async throws {
        let rig = try Rig(.missing)
        try await rig.recorder.start()
        let store = try rig.context.mediaFiles.store()
        var notes: [String] = []
        for second in [-200.0, -10] {
            let file = try store.write(
                try AACFile.encode(TestAudio.tone(seconds: 5, level: 0.3)),
                kind: .audio,
                startedAt: rig.now + second,
                fileExtension: "m4a"
            )
            let clip = AudioSegment(
                stream: .mic,
                file: file,
                startedAt: rig.now + second,
                endedAt: rig.now + second + 5,
                bytes: 1
            )
            try PendingMediaRows.keep(.audio(clip), in: store)
            notes.append(file)
        }
        await rig.pause()
        #expect(rig.files() == [notes[0], PendingMediaRows.sidecarPath(for: notes[0])])
        await rig.close()
    }

    @Test func wordsAlreadySavedStay() async throws {
        let rig = try Rig(.ready)
        try await rig.recorder.start()
        try rig.say(at: -10, for: 5)
        await rig.pipeline.catchUp()
        await rig.pipeline.waitUntilIdle()
        await rig.pause()
        #expect(try rig.starts() == [-10])
        #expect(try rig.texts() == ["5 seconds"])
        await rig.close()
    }
}
