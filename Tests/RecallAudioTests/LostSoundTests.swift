import Foundation
import RecallCore
import RecallProcessTestSupport
import Testing
import os

@testable import RecallAudio
@testable import RecallStorage

private final class CountingInput: AudioInput {
    let samples = TestAudio.tone(seconds: 2)
    let missedSamples = OSAllocatedUnfairLock(initialState: 0)

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        onSamples(AudioSamples(samples: samples, startedAt: Date(), heardAt: .now))
    }

    func stop() async {}

    func missed(_ samples: ArraySlice<Float>) {
        missedSamples.withLock { $0 += samples.count }
    }
}

struct LostSoundTests {
    enum Save: CaseIterable, Sendable {
        case works, keptForLater, noteFails, cannotOpenStorage
    }

    @Test(arguments: Save.allCases)
    func theMicrophoneReportsOnlyClipsThatAreGone(_ save: Save) async throws {
        let base = try makeTestContext()
        let folder = MediaFolder(dataDirectory: base.dataDirectory).root
        defer { try? FileManager.default.removeItem(at: base.dataDirectory) }
        let url = base.dataDirectory.appendingPathComponent("busy.db")
        let keys = InMemoryKeyStore()
        let database = try RecallDatabase(databaseURL: url, keyStore: keys)
        let writer = try RecallDatabase(databaseURL: url, keyStore: keys)
        database.database.setBusyTimeout(milliseconds: 0)
        let mic = FakeAudioInput()
        let recorder = AudioRecorder(
            context: CaptureContext(
                config: base.config,
                hardware: base.hardware,
                database: database,
                mediaFiles: save == .cannotOpenStorage
                    ? LazyMediaFiles { throw CocoaError(.fileWriteOutOfSpace) }
                    : base.mediaFiles
            ),
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            timing: .fast,
            workFolder: base.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            busyRetry: BusyRetry(attempts: 2) {
                if save == .noteFails { Self.blockNotes(under: folder) }
            }
        )
        let lost = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
        recorder.onLostSound { range in lost.withLock { $0.append(range) } }
        try await recorder.start()
        let busy = save == .keptForLater || save == .noteFails
        if busy { try writer.database.execute("BEGIN IMMEDIATE") }
        let start = Date() - 10
        mic.push(TestAudio.syllables(seconds: 5), startingAt: start)
        await recorder.stop()
        if busy { try writer.database.execute("COMMIT") }

        let ranges = lost.withLock { $0 }
        let gone = save == .noteFails || save == .cannotOpenStorage
        #expect(ranges.count == (gone ? 1 : 0))
        #expect(ranges.allSatisfy { $0.overlaps(start...(start + 5)) })
        let folderNotes = PendingMediaRows.count(in: MediaFolder(dataDirectory: base.dataDirectory))
        #expect(folderNotes == (save == .keptForLater ? 1 : 0))
    }

    private static func blockNotes(under folder: URL) {
        for path in MediaSweep.files(under: folder) {
            let note = PendingMediaRows.sidecarPath(for: path)
            try? FileManager.default.createDirectory(
                at: folder.appendingPathComponent(note),
                withIntermediateDirectories: false
            )
        }
    }

    @Test(arguments: [false, true])
    func soundLeftOutWhileAPreviewPlaysIsReportedToTheInput(playing: Bool) async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let input = CountingInput()
        let previews = PreviewAudioGate(clock: { .now - .seconds(5) })
        let playback = playing ? previews.start { true } : nil
        let queue = ChunkQueue(handler: CollectingHandler())
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .system, detector: ThresholdDetector()),
            timing: .fast,
            previews: previews,
            isAway: { false }
        )
        await recorder.turnOn(sendingTo: queue)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        #expect(input.missedSamples.withLock { $0 } == (playing ? input.samples.count : 0))
        withExtendedLifetime(playback) {}
    }

    private struct WaitingClips {
        let context: CaptureContext
        let engine = GatedEngine()
        let pipeline: TranscriptionPipeline
        let recorder: AudioRecorder
        let lost = OSAllocatedUnfairLock<[ClosedRange<Date>]>(initialState: [])
        let start = Date() - 70

        init() async throws {
            let (engine, lost) = (engine, lost)
            context = try makeTestContext()
            pipeline = TranscriptionPipeline(
                engine: engine,
                makeDiarizer: { _ in nil },
                database: context.database,
                storedAudio: FakeStoredAudio()
            )
            let ready = ContinuousClock.now
            let mic = FakeAudioInput()
            let recorder = AudioRecorder(
                context: context,
                chunkHandler: pipeline,
                inputs: [.mic: mic],
                options: AudioRecorderOptions(streams: [.mic]),
                timing: .fast,
                workFolder: context.dataDirectory.appendingPathComponent("work"),
                watchesSleep: false,
                reportsStreamCounts: true,
                recentClips: RecentClips(
                    wallClock: { [start] in start + 70 },
                    steadyClock: { [ready] in ready }
                )
            )
            self.recorder = recorder
            recorder.onLostSound { range in lost.withLock { $0.append(range) } }
            try await recorder.start()
            let words = TestAudio.syllables(seconds: 65)
            mic.push(words, startingAt: start)
            let audio = context.database.audioSegments
            try await waitUntil("one clip in the transcriber") { await engine.waitingCount == 1 }
            try await waitUntil("two saved clips") {
                (try? audio.segments(from: .distantPast, to: .distantFuture).count) == 2
            }
            let heard = "processed samples \(words.count),"
            try await waitUntil("the heard sound in the status details") {
                await recorder.statusDetails().contains { $0.contains(heard) }
            }
        }

        func files() -> Int {
            MediaSweep.files(under: MediaFolder(dataDirectory: context.dataDirectory).root).count
        }

        func close() async {
            await engine.openGate()
            await recorder.stop()
            await recorder.waitForChunkHandler()
            await pipeline.waitUntilIdle()
            try? FileManager.default.removeItem(at: context.dataDirectory)
        }
    }

    @Test(arguments: [true, false])
    func aPauseReportsTheClipsItDropsAndALockDoesNot(pause: Bool) async throws {
        let clips = try await WaitingClips()
        var state = RecordingState(paused: pause)
        state.isAway = !pause
        await clips.recorder.apply(state)
        let (start, ranges) = (clips.start, clips.lost.withLock { $0 })
        #expect(ranges.contains { $0.contains(start + 45) } == pause)
        #expect(ranges.contains { $0.contains(start + 62) } == pause)
        #expect(!ranges.contains { $0.contains(start + 10) })
        await clips.close()
    }

    private final class HeldDatabase: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (isHeld: false, isReleased: false))

        var isHeld: Bool { state.withLock { $0.isHeld } }

        init(_ database: RecallDatabase) {
            let state = state
            Thread.detachNewThread {
                database.database.locked {
                    state.withLock { $0.isHeld = true }
                    while !state.withLock({ $0.isReleased }) {
                        Thread.sleep(forTimeInterval: 0.01)
                    }
                    state.withLock { $0.isHeld = false }
                }
            }
        }

        func release() { state.withLock { $0.isReleased = true } }
    }

    @Test func aPauseDeletesTheSoundBeforeItWaitsForTheDatabase() async throws {
        let clips = try await WaitingClips()
        #expect(clips.files() == 2)
        let held = HeldDatabase(clips.context.database)
        defer { held.release() }
        try await waitUntil("the database to be held") { held.isHeld }
        let recorder = clips.recorder
        let pausing = Task { await recorder.apply(RecordingState(paused: true)) }
        try await waitUntil("one clip file") { clips.files() == 1 }
        #expect(held.isHeld)
        held.release()
        await pausing.value
        let ranges = clips.lost.withLock { $0 }
        #expect(ranges.contains { $0.contains(clips.start + 45) })
        let left = try clips.context.database.audioSegments.segments(
            from: .distantPast,
            to: .distantFuture
        )
        #expect(left.count == 1)
        #expect(left.allSatisfy { $0.startedAt < clips.start + 31 })
        await clips.close()
    }

    @Test(arguments: [true, false])
    func aShortWordBeforeAGapIsReportedAndANoiseIsNot(word: Bool) {
        var chunker = AudioChunker(stream: .mic, detector: ThresholdDetector())
        let start = Date()
        let sound = TestAudio.tone(seconds: word ? 0.5 : 0.06) + TestAudio.silence(seconds: 0.2)
        #expect(chunker.append(sound, startingAt: start).isEmpty)
        #expect(chunker.takeSpeechTooShortToKeep() == nil)
        #expect(chunker.append(TestAudio.silence(seconds: 1), startingAt: start + 5).isEmpty)
        let range = chunker.takeSpeechTooShortToKeep()
        #expect((range != nil) == word)
        #expect(range.map { $0.contains(start + 0.2) } ?? true)
        #expect(chunker.takeSpeechTooShortToKeep() == nil)
    }

    @Test func onlyAudibleSoundCountsAsMissed() {
        let heard = ContinuousClock.now
        func held(_ samples: [Float]) -> HeldSystemAudio {
            var held = HeldSystemAudio(keptFrom: heard)
            _ = held.hold(AudioSamples(samples: samples, startedAt: Date(), heardAt: heard))
            return held
        }
        var loud = held(TestAudio.syllables(seconds: 1))
        #expect(!loud.missedSound)
        _ = loud.release(surveyedAt: heard + .seconds(2))
        #expect(!loud.missedSound)
        var dropped = held(TestAudio.syllables(seconds: 1))
        _ = dropped.dropAll()
        #expect(dropped.missedSound)
        var suspect = held(TestAudio.syllables(seconds: 1))
        _ = suspect.release(surveyedAt: heard + .seconds(2), suspectFrom: heard)
        #expect(suspect.missedSound)
        var early = held(TestAudio.syllables(seconds: 1))
        _ = early.drop(heardBefore: heard + .seconds(1))
        #expect(early.missedSound)
        var quiet = held(TestAudio.silence(seconds: 5))
        _ = quiet.dropAll()
        #expect(!quiet.missedSound)
        var click = held(TestAudio.syllables(seconds: 0.1))
        _ = click.dropAll()
        #expect(!click.missedSound)
    }
}
