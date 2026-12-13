import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private let steady = ContinuousClock.now
private let origin = Date(timeIntervalSince1970: 500)

private func sample(at offset: TimeInterval) -> AudioSamples {
    AudioSamples(
        samples: Array(repeating: 0.25, count: AudioChunk.transcriptionSampleRate / 4),
        startedAt: origin + offset,
        heardAt: steady + .seconds(offset)
    )
}

@Test func previewDropsBoundaryBuffersAndPreservesGapsBetweenPlays() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    var first = gate.start {
        #expect(gate.excludes(sample(at: 0)))
        return true
    }
    #expect(first != nil)
    #expect(!gate.excludes(sample(at: -0.25)))
    #expect(gate.excludes(sample(at: -0.125)))
    clock.set(origin + 2)
    first = nil
    clock.set(origin + 5)
    let second = gate.start { true }
    withExtendedLifetime(second) {
        #expect(gate.excludes(sample(at: 1)))
        #expect(gate.excludes(sample(at: 2.25)))
        #expect(!gate.excludes(sample(at: 3)))
        #expect(gate.excludes(sample(at: 6)))
    }
}

@Test func previewStillExcludesAudioWhenWallTimeMovesBack() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    var playback = gate.start { true }
    #expect(playback != nil)
    clock.set(origin + 1)
    clock.moveWallClock(by: -60)
    var current = sample(at: 1)
    current.startedAt = clock.now
    #expect(!gate.excludes(sample(at: -0.25)))
    #expect(gate.excludes(current))
    playback = nil
    #expect(gate.excludes(current))
    #expect(!gate.excludes(sample(at: 2)))
}

@Test func failedAndOverlappingPlayersReleaseCapture() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    #expect(gate.start { false } == nil)
    #expect(!gate.excludes(sample(at: 0.125)))
    var first = gate.start { true }
    var second = gate.start { true }
    #expect(first != nil && second != nil)
    clock.set(origin + 2)
    first = nil
    #expect(gate.excludes(sample(at: 4)))
    clock.set(origin + 5)
    second = nil
    #expect(gate.excludes(sample(at: 5.25)))
    #expect(!gate.excludes(sample(at: 6)))
}

@Test(arguments: [AudioStream.mic, .system])
func delayedPreviewSamplesNeverReachStorageOrTranscription(stream: AudioStream) async throws {
    let context = try makeTestContext()
    let input = FakeAudioInput()
    let handler = CollectingHandler()
    let queue = ChunkQueue(handler: handler)
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    let recorder = StreamRecorder(
        input: input,
        saver: AudioSegmentSaver(
            database: context.database,
            mediaFiles: context.mediaFiles,
            workFolder: context.dataDirectory.appendingPathComponent("work")
        ),
        chunker: AudioChunker(stream: stream),
        timing: .standard,
        previews: gate,
        isAway: { false }
    )
    await recorder.turnOn(sendingTo: queue)
    var preview = gate.start { true }
    #expect(preview != nil)
    clock.set(origin + 5)
    preview = nil
    let speech = TestAudio.syllables(seconds: 4)
    input.push(speech, startingAt: origin, heardAt: steady)
    input.push(speech, startingAt: origin + 6, heardAt: steady + .seconds(6))
    await recorder.turnOff(keepingOpenChunk: true)
    queue.finish()
    await queue.waitUntilDone()
    let saved = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(saved.map(\.startedAt) == [origin + 6])
    #expect(handler.chunks.map(\.startedAt) == [origin + 6])
}

@Test func failedStartDoesNotEraseAnotherPlayersTail() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    var playing = gate.start { true }
    #expect(playing != nil)
    clock.set(origin + 2)
    let failed = gate.start {
        playing = nil
        return false
    }
    #expect(failed == nil)
    #expect(gate.excludes(sample(at: 2.25)))
    #expect(!gate.excludes(sample(at: 3)))
}

@Test func repeatedPreviewsProtectLateBuffersAndKeepRecentGaps() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    for offset in stride(from: 0, to: 200, by: 2) {
        clock.set(origin + Double(offset))
        withExtendedLifetime(gate.start { true }) {
            clock.set(origin + Double(offset) + 0.5)
        }
    }
    #expect(gate.excludes(sample(at: 0.25)))
    #expect(gate.excludes(sample(at: 198.25)))
    #expect(!gate.excludes(sample(at: 197.5)))
    #expect(!gate.excludes(sample(at: 200)))
}
