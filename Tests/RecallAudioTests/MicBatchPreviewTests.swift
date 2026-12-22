import Foundation
import RecallCore
import RecallStorage
import Testing
import os

@testable import RecallAudio

private final class BatchedMic: AudioInput {
    private let batcher = OSAllocatedUnfairLock<AudioSampleBatcher?>(initialState: nil)

    private let isAway: @Sendable () -> Bool
    private let now: @Sendable () -> ContinuousClock.Instant

    init(
        isAway: @escaping @Sendable () -> Bool = { false },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.isAway = isAway
        self.now = now
    }

    func savingNothing() -> String? {
        batcher.withLock { $0 }?.deliveryIssue(at: now())
    }

    func permission() -> AudioPermission { .granted }

    func start(
        onSamples: @escaping @Sendable (AudioSamples) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws {
        let next = AudioSampleBatcher(isAway: isAway, deliver: onSamples)
        next.started(at: now())
        batcher.withLock { $0 = next }
    }

    func stop() async {
        batcher.withLock {
            $0?.close()
            $0 = nil
        }
    }

    func discardHeld() {
        batcher.withLock { $0?.discard() }
    }

    func push(_ piece: AudioSamples) {
        batcher.withLock { $0?.add(piece, at: now()) }
    }
}

struct MicBatchPreviewTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)
    private let origin = ContinuousClock.now
    private let prefix =
        Array(repeating: Float.zero, count: 480) + Array(repeating: Float(0.2), count: 18_720)

    private func piece(_ ms: Int, _ samples: [Float]) -> AudioSamples {
        AudioSamples(
            samples: samples,
            startedAt: date.addingTimeInterval(Double(ms) / 1000),
            heardAt: origin + .milliseconds(ms)
        )
    }

    private func record(
        isAway: @escaping @Sendable () -> Bool = { false },
        _ feed: (BatchedMic, StreamRecorder, PreviewAudioGate, TestClock, ChunkQueue) async throws
            -> Void
    ) async throws -> AudioChunk {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clock = TestClock(date, origin: origin)
        let input = BatchedMic(isAway: isAway, now: { clock.instant })
        let handler = CollectingHandler()
        let queue = ChunkQueue(handler: handler)
        let gate = PreviewAudioGate(clock: { clock.instant })
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .mic),
            timing: .standard,
            previews: gate,
            isAway: isAway,
            now: { clock.instant }
        )
        await recorder.turnOn(sendingTo: queue)
        try await feed(input, recorder, gate, clock, queue)
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        let saved = try context.database.audioSegments.segments(
            from: .distantPast,
            to: .distantFuture
        )
        try #require(saved.count == 1 && handler.chunks.count == 1)
        return try #require(handler.chunks.first)
    }

    @Test func micDeliveryStatusResetsOnResumeAndTracksSilentSamples() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let clock = TestClock(date, origin: origin)
        let mic = BatchedMic(now: { clock.instant })
        let recorder = AudioRecorder(
            context: context,
            chunkHandler: CollectingHandler(),
            inputs: [.mic: mic],
            options: AudioRecorderOptions(streams: [.mic]),
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            now: { clock.instant }
        )
        try await recorder.start()
        clock.set(date + 10)
        #expect(await recorder.statusLine().hasPrefix("mic saving nothing (no microphone input"))
        mic.push(piece(10_000, []))
        #expect(await recorder.statusLine().contains("without usable samples"))
        mic.push(piece(10_000, [0]))
        #expect(await recorder.statusLine() == "mic recording, 0 clips saved")
        await recorder.apply(RecordingState(paused: true))
        clock.set(date + 60)
        #expect(await recorder.statusLine() == "mic off, 0 clips saved")
        await recorder.apply(RecordingState())
        #expect(await recorder.statusLine() == "mic recording, 0 clips saved")
        await recorder.stop()
    }

    @Test(arguments: [false, true])
    func previewInsideDriftingTailDropsOnlyThatPiece(finished: Bool) async throws {
        let first = piece(0, Array(repeating: 0.1, count: 800))
        let second = piece(70, Array(repeating: 0.3, count: 800))
        let chunk = try await record { input, _, gate, clock, _ in
            input.push(piece(-1200, prefix))
            clock.set(date + 0.050)
            input.push(first)
            clock.set(date + 0.110)
            var player = gate.start { true }
            #expect(player != nil)
            if finished {
                clock.set(date + 0.115)
                player = nil
            }
            clock.set(date + 0.120)
            withExtendedLifetime(player) {
                #expect(!gate.excludes(first))
                #expect(gate.excludes(second))
                input.push(second)
            }
        }
        #expect(chunk.samples.count == prefix.count + first.samples.count)
        #expect(!chunk.samples.contains(0.3))
        #expect(chunk.samples.suffix(800).allSatisfy { $0 == 0.1 })
    }

    @Test func discardKeepsTheFirstFullyFreshPiece() async throws {
        let fresh = piece(50, Array(repeating: 0, count: 800))
        let speech = Array(repeating: Float(0.2), count: 19_200)
        let chunk = try await record { input, recorder, _, clock, _ in
            input.push(piece(-50, Array(repeating: 0.4, count: 800)))
            clock.set(date + 0.040)
            await recorder.discardOpenChunk()
            clock.set(date + 0.050)
            input.push(piece(0, Array(repeating: 0.3, count: 800)))
            clock.set(date + 0.100)
            input.push(fresh)
            input.push(piece(100, speech))
        }
        #expect(chunk.startedAt == fresh.startedAt)
        #expect(chunk.samples == fresh.samples + speech)
    }

    @Test func firstSampleBeyondPreviewTailKeepsItsOwnTimestamp() async throws {
        let fresh = AudioSamples(
            samples: Array(repeating: 0, count: 1599),
            startedAt: date + 1.0 / 16_000,
            heardAt: origin + .nanoseconds(62_500)
        )
        let speech = Array(repeating: Float(0.2), count: 19_200)
        let chunk = try await record { input, _, gate, clock, _ in
            clock.set(date - 1)
            var playback = gate.start { true }
            #expect(playback != nil)
            clock.set(date - 0.5)
            playback = nil
            clock.set(date + 0.1)
            let boundary = piece(0, [0.4])
            #expect(gate.excludes(boundary))
            #expect(!gate.excludes(fresh))
            input.push(boundary)
            input.push(fresh)
            input.push(piece(100, speech))
        }
        #expect(chunk.startedAt == fresh.startedAt)
        #expect(chunk.samples == fresh.samples + speech)
    }

    @Test func awayCallbackCannotRideTheNextBatchAfterReturn() async throws {
        let away = OSAllocatedUnfairLock(initialState: false)
        let chunk = try await record(isAway: { away.withLock { $0 } }) { input, _, _, _, _ in
            input.push(piece(0, Array(repeating: 0, count: 400)))
            away.withLock { $0 = true }
            input.push(piece(25, Array(repeating: 0.4, count: 400)))
            away.withLock { $0 = false }
            input.push(piece(50, prefix))
        }
        #expect(chunk.startedAt == date + 0.050)
        #expect(chunk.samples == prefix)
    }

    @Test func deliveryStillRejectsAHeldTailWhenAwayStarts() async throws {
        let away = OSAllocatedUnfairLock(initialState: false)
        let chunk = try await record(isAway: { away.withLock { $0 } }) { input, _, _, _, _ in
            input.push(piece(-1200, prefix))
            input.push(piece(0, Array(repeating: 0.4, count: 800)))
            away.withLock { $0 = true }
        }
        #expect(chunk.samples == prefix)
    }

    @Test func pauseDropsHeldTailBeforeRestart() async throws {
        let chunk = try await record { input, recorder, _, clock, queue in
            input.push(piece(-50, Array(repeating: 0.4, count: 800)))
            await recorder.turnOff(keepingOpenChunk: false)
            clock.set(date + 0.010)
            await recorder.turnOn(sendingTo: queue)
            input.push(piece(10, prefix))
        }
        #expect(chunk.samples == prefix)
    }
}

extension MicBatchPreviewTests {
    @Test func aPreviewTailDoesNotMoveLaterSpeechOutsideItsStorageTimeRange() async throws {
        let context = try makeTestContext()
        defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
        let input = BatchedMic()
        let handler = CollectingHandler()
        let queue = ChunkQueue(handler: handler)
        let clock = TestClock(date, origin: origin)
        let gate = PreviewAudioGate(clock: { clock.instant })
        let recorder = StreamRecorder(
            input: input,
            saver: AudioSegmentSaver(
                database: context.database,
                mediaFiles: context.mediaFiles,
                workFolder: context.dataDirectory.appendingPathComponent("work")
            ),
            chunker: AudioChunker(stream: .mic),
            timing: .standard,
            previews: gate,
            isAway: { false },
            now: { clock.instant }
        )
        await recorder.turnOn(sendingTo: queue)
        input.push(piece(-1200, prefix))
        var preview = gate.start { true }
        for start in stride(from: 0, to: 900, by: 100) {
            if start == 400 {
                clock.set(date + 0.470)
                #expect(preview != nil)
                preview = nil
            }
            clock.set(date + Double(start + 100) / 1000)
            input.push(piece(start, Array(repeating: 0.4, count: 1600)))
        }
        clock.set(date + 0.990)
        input.push(piece(900, Array(repeating: 0.4, count: 1440)))
        clock.set(date + 1.040)
        input.push(piece(990, Array(repeating: 0.1, count: 800)))
        for start in stride(from: 1040, to: 2240, by: 100) {
            clock.set(date + Double(start + 100) / 1000)
            input.push(piece(start, Array(repeating: 0.2, count: 1600)))
        }
        await recorder.turnOff(keepingOpenChunk: true)
        queue.finish()
        await queue.waitUntilDone()
        let late = try context.database.audioSegments.segments(
            from: date + 1.5,
            to: date + 2.2
        )
        #expect(late.count == 1)
        #expect(!handler.chunks.flatMap(\.samples).contains(0.4))
        let final = try #require(handler.chunks.last)
        #expect(abs(final.endedAt.timeIntervalSince(date + 2.240)) < 0.001)
        #expect(abs(final.startedAt.timeIntervalSince(date + 0.990)) < 0.001)
        #expect(handler.chunks.count == 2)
        let earlierChunk = try #require(handler.chunks.first)
        var stretch = SpeechStretch(startedAt: earlierChunk.startedAt)
        stretch.append(earlierChunk)
        #expect(!stretch.canTake(final))
        #expect(final.startsNewStretch)
        #expect(final.audioSegmentID == late.first?.id)
        var uninterrupted = final
        uninterrupted.startsNewStretch = false
        #expect(stretch.canTake(uninterrupted))
        uninterrupted.audioSegment = nil
        #expect(!stretch.canTake(uninterrupted))
        let deleted = try context.database.audioSegments.delete(from: date + 1.5, to: date + 2.2)
        #expect(deleted.map(\.id) == late.map(\.id))
        let remaining = try context.database.audioSegments.segments(
            from: .distantPast,
            to: .distantFuture
        )
        #expect(remaining.count == 1)
        let earlier = try #require(remaining.first)
        #expect(abs(earlier.startedAt.timeIntervalSince(date - 1.2)) < 0.001)
    }
}

extension MicBatchPreviewTests {
    @Test func returningBeforeAPreviewCannotAdmitAnAwayTap() async throws {
        let away = OSAllocatedUnfairLock(initialState: false)
        let chunk = try await record(isAway: { away.withLock { $0 } }) { input, _, gate, clock, _ in
            input.push(piece(-1200, prefix))
            away.withLock { $0 = true }
            clock.set(date + 0.050)
            input.push(piece(0, Array(repeating: 0.7, count: 800)))
            clock.set(date + 0.060)
            away.withLock { $0 = false }
            clock.set(date + 0.075)
            let player = gate.start { true }
            clock.set(date + 0.100)
            withExtendedLifetime(player) {
                input.push(piece(50, Array(repeating: 0.4, count: 800)))
            }
        }
        #expect(!chunk.samples.contains(0.7))
        #expect(!chunk.samples.contains(0.4))
        #expect(chunk.samples == prefix)
    }
}
