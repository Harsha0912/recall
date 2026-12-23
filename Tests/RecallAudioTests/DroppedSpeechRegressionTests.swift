import Foundation
import RecallCore
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

private struct GivesUpItsClips: AudioChunkHandler {
    func handle(_ chunk: AudioChunk) async throws {}
    func takeWaiting(_ clips: [AudioSegment]) -> [AudioSegment] { clips }
}

private actor HeldSpeechCheck: SpeechCheck {
    private var held: CheckedContinuation<Void, Never>?
    private var watchers: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        if !isOpen {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                held = continuation
                watchers.forEach { $0.resume() }
                watchers = []
            }
        }
        return .speech
    }

    func began() async {
        guard held == nil else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func release() {
        isOpen = true
        held?.resume()
        held = nil
    }
}

private final class SlowOpeningMic: AudioInput {
    let began = AsyncStream.makeStream(of: Void.self)
    let released = AsyncStream.makeStream(of: Void.self)
    private let opened = SuspendingClock.now
    private let batcher = OSAllocatedUnfairLock<AudioSampleBatcher?>(initialState: nil)

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let next = AudioSampleBatcher(openedAt: opened, deliver: onSamples)
        batcher.withLock { $0 = next }
        began.continuation.yield()
        for await _ in released.stream { break }
    }

    func stop() async {
        batcher.withLock {
            $0?.close()
            $0 = nil
        }
    }

    func discardHeld() { batcher.withLock { $0?.discard() } }

    func hear(_ level: Float, captured: Duration, delivered: Duration, startingAt date: Date) {
        var piece = AudioSamples(
            samples: Array(repeating: level, count: 2 * AudioChunk.transcriptionSampleRate),
            startedAt: date,
            heardAt: .now
        )
        piece.captured = .at(opened + captured)
        let late = piece
        batcher.withLock { $0?.add(late, uptime: opened + delivered) }
    }
}

private struct MicRecorder {
    let context: CaptureContext
    let handler = CollectingHandler()
    let queue: ChunkQueue
    let lost = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
    let recorder: StreamRecorder

    init(
        _ input: any AudioInput,
        speechCheck: (any SpeechCheck)? = nil,
        saveGate: AudioSaveGate? = nil
    ) throws {
        let lost = lost
        context = try makeTestContext()
        queue = ChunkQueue(handler: handler)
        recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .mic, detector: ThresholdDetector()),
            timing: .fast,
            speechCheck: speechCheck,
            previews: PreviewAudioGate(),
            saveGate: saveGate,
            onLoss: { range in lost.withLock { $0.append(range) } },
            isAway: { false }
        )
    }

    var lostRanges: [ClosedRange<Date>] { lost.withLock { $0 } }

    func finish() async {
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        try? FileManager.default.removeItem(at: context.dataDirectory)
    }
}

@Suite(.timeLimit(.minutes(20))) struct DroppedSpeechRegressionTests {
    @Test func aRowThatCouldNotBeDeletedDuringAPauseGoesAtTheResume() async throws {
        let base = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: base.dataDirectory) }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let steady = ContinuousClock.now
        let recent = RecentClips(wallClock: { start }, steadyClock: { steady })
        let work = base.dataDirectory.appendingPathComponent("work")
        let saver = AudioSegmentSaver(
            database: writer,
            mediaFiles: base.mediaFiles,
            workFolder: work,
            recentClips: recent
        )
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: base.mediaFiles
            ),
            chunkHandler: GivesUpItsClips(),
            inputs: [.mic: FakeAudioInput()],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: work,
            watchesSleep: false,
            recentClips: recent
        )
        func rows() throws -> Int {
            try writer.audioSegments.segments(from: .distantPast, to: .distantFuture).count
        }
        try await recorder.start()
        _ = try saver.save(
            AudioChunk(stream: .mic, startedAt: start - 10, samples: TestAudio.tone(seconds: 5))
        )
        try writer.database.execute("BEGIN IMMEDIATE")
        await recorder.apply(RecordingState(paused: true))
        try writer.database.execute("COMMIT")
        #expect(try rows() == 1)

        await recorder.apply(RecordingState())
        #expect(try rows() == 0)
        await recorder.stop()
    }

    @Test func aStaleDeleteLeavesTheNewClipThatGotItsNumber() throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clips = context.database.audioSegments
        let saver = AudioSegmentSaver(
            database: context.database,
            mediaFiles: context.mediaFiles,
            workFolder: context.dataDirectory
        )
        let samples = TestAudio.tone(seconds: 2)
        let old = try saver.save(AudioChunk(stream: .mic, startedAt: start, samples: samples))
        let stale = try #require(old.identity)
        try clips.delete(id: stale.id, matchingFile: stale.file)
        let next = try saver.save(
            AudioChunk(stream: .mic, startedAt: start + 60, samples: samples)
        )
        try #require(next.id == old.id && next.file != old.file)

        saver.delete(segments: [stale])

        let left = try clips.segments(from: .distantPast, to: .distantFuture)
        #expect(left.map(\.file) == [next.file])
        let file = context.dataDirectory.appendingPathComponent(next.file)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aDeleteAlsoHoldsBackAClipFromTheSameSecond() {
        let gate = AudioSaveGate(savedControl: {
            RecordingState(discardBuffersRequestedAt: start)
        })
        func allows(_ second: TimeInterval) -> Bool {
            gate.permission(startedAt: start + second, answered: 0, input: .standard).allows()
        }
        #expect(!allows(-5))
        #expect(!allows(0.6))
        #expect(allows(1.5))
        gate.handleSavedDelete()
        #expect(allows(0.6))
    }

    @Test func soundFromAPauseDuringASlowStartStaysOutWhenItComesLate() async throws {
        let mic = SlowOpeningMic()
        defer { mic.released.continuation.finish() }
        let rig = try MicRecorder(mic)
        let (recorder, queue) = (rig.recorder, rig.queue)
        let starting = Task { await recorder.turnOn(sendingTo: queue) }
        for await _ in mic.began.stream { break }
        await recorder.turnOff(keepingOpenChunk: false)
        await recorder.turnOn(sendingTo: queue)

        mic.hear(0.5, captured: .seconds(2), delivered: .seconds(4), startingAt: start)
        mic.hear(0.25, captured: .seconds(4), delivered: .seconds(6), startingAt: start + 2)
        mic.released.continuation.yield()
        await starting.value
        await rig.finish()

        let heard = Set(rig.handler.chunks.flatMap(\.samples))
        #expect(!heard.contains(0.5))
        #expect(heard.contains(0.25))
    }

    @Test func aClipDroppedDuringItsSpeechCheckIsReportedAsLost() async throws {
        let check = HeldSpeechCheck()
        let mic = FakeAudioInput(heard: { _ in .now })
        let rig = try MicRecorder(mic, speechCheck: check)
        await rig.recorder.turnOn(sendingTo: rig.queue)
        mic.push(TestAudio.tone(seconds: 31), startingAt: start)
        await check.began()

        await rig.recorder.discardOpenChunk()
        await check.release()
        await rig.finish()
        #expect(rig.lostRanges.contains { $0.contains(start + 5) })
    }

    @Test func aClipRefusedBecauseOfASavedPauseIsReportedAsLost() async throws {
        let mic = FakeAudioInput(heard: { _ in .now })
        let gate = AudioSaveGate(savedControl: { RecordingState(paused: true) })
        let rig = try MicRecorder(mic, saveGate: gate)
        await rig.recorder.turnOn(sendingTo: rig.queue)
        mic.push(TestAudio.tone(seconds: 31), startingAt: start)
        await rig.finish()
        #expect(rig.handler.chunks.isEmpty)
        #expect(rig.lostRanges.contains { $0.contains(start + 5) })
    }

    @Test func aShortWordBeforeTheMicrophoneStopsIsReportedAsLost() async throws {
        let mic = FakeAudioInput(heard: { _ in .now })
        let rig = try MicRecorder(mic)
        await rig.recorder.turnOn(sendingTo: rig.queue)
        mic.push(
            TestAudio.tone(seconds: 0.5) + TestAudio.silence(seconds: 0.2),
            startingAt: start
        )
        await rig.finish()
        #expect(rig.handler.chunks.isEmpty)
        #expect(rig.lostRanges.count == 1)
        #expect(rig.lostRanges.allSatisfy { $0.contains(start + 0.2) })
    }
}
