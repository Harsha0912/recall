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

private func recallLeftOut(_ piece: AudioSamples) -> AudioSamples {
    var piece = piece
    piece.leavesOutRecall = true
    return piece
}

@Test func thePlanPausesSystemAudioUntilTheLiveStreamLeavesRecallOut() {
    let gate = PreviewAudioGate()
    #expect(gate.plan(recording: [.mic, .system]).pausing == [.mic, .system])
    #expect(
        gate.plan(recording: [.mic, .system]).warning == [
            "Microphone recording pauses while sound plays.",
            "System audio recording pauses while sound plays.",
        ]
    )
    gate.systemLeavesOutRecall(from: steady - .seconds(1))
    let plan = gate.plan(recording: [.mic, .system])
    #expect(plan.pausing == [.mic])
    #expect(
        plan.warning == [
            "Microphone recording pauses while sound plays.",
            "System audio keeps recording without Recall's own sound.",
            "If Recall's sound can no longer be left out, playback stops and asks again.",
        ]
    )
    #expect(plan.status == ["Microphone paused while Recall plays sound"])
    #expect(
        gate.plan(recording: [.mic]).warning == ["Microphone recording pauses while sound plays."]
    )
    gate.systemLeavesOutRecall(from: nil)
    #expect(gate.plan(recording: [.mic, .system]).pausing == [.mic, .system])
}

@Test func theExistingStartStillPausesSystemAudioThatLeavesRecallOut() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    gate.systemLeavesOutRecall(from: steady - .seconds(1))
    var playback = gate.start { true }
    #expect(playback != nil)
    #expect(gate.excludes(recallLeftOut(sample(at: 0.5)), in: .system))
    clock.set(origin + 1)
    playback = nil
    #expect(gate.excludes(recallLeftOut(sample(at: 1.25)), in: .system))
    #expect(!gate.excludes(recallLeftOut(sample(at: 2)), in: .system))
}

@Test func aConfirmedPlanLetsOnlySystemAudioWithoutRecallThrough() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    gate.systemLeavesOutRecall(from: steady - .seconds(1))
    let plan = gate.plan(recording: [.mic, .system])
    var playback: PreviewAudioGate.Playback?
    if case .playing(let started) = gate.start(
        confirmed: plan,
        recording: [.mic, .system],
        { true }
    ) {
        playback = started
    }
    #expect(playback != nil)
    #expect(!gate.excludes(recallLeftOut(sample(at: 0.5)), in: .system))
    #expect(gate.excludes(sample(at: 0.5), in: .system))
    #expect(gate.excludes(sample(at: 0.5), in: .mic))
    #expect(gate.excludes(recallLeftOut(sample(at: 0.5)), in: .mic))
    clock.set(origin + 2)
    playback = nil
    #expect(gate.excludes(sample(at: 2.25), in: .mic))
    #expect(gate.excludes(sample(at: 2.25), in: .system))
    #expect(!gate.excludes(recallLeftOut(sample(at: 2.25)), in: .system))
    #expect(!gate.excludes(sample(at: 3), in: .system))
    #expect(!gate.excludes(sample(at: 3), in: .mic))
}

@Test func aConfirmedStartAsksAgainWhenTheTruthChangedAfterTheWarning() {
    let gate = PreviewAudioGate()
    gate.systemLeavesOutRecall(from: steady - .seconds(1))
    let shown = gate.plan(recording: [.mic])
    var played = 0
    let play = {
        played += 1
        return true
    }
    guard case .changed(let wider) = gate.start(confirmed: shown, recording: [.mic, .system], play)
    else {
        Issue.record("a stream that started recording after the warning was not announced")
        return
    }
    #expect(wider == gate.plan(recording: [.mic, .system]))
    gate.systemLeavesOutRecall(from: nil)
    guard case .changed(let lost) = gate.start(confirmed: wider, recording: [.mic, .system], play)
    else {
        Issue.record("losing self-exclusion after the warning did not ask again")
        return
    }
    #expect(lost.pausing == [.mic, .system])
    #expect(played == 0)
    guard case .failed = gate.start(confirmed: lost, recording: [.mic, .system], { false }) else {
        Issue.record("a player that did not start was reported as playing")
        return
    }
    #expect(!gate.excludes(sample(at: 0.1), in: .mic))
    #expect(!gate.excludes(sample(at: 0.1), in: .system))
}

@Test func aSelfExclusionThatHasNotSettledStillPausesSystemAudio() {
    let clock = TestClock(origin, origin: steady)
    let gate = PreviewAudioGate(clock: { clock.instant })
    gate.systemLeavesOutRecall(from: steady + .seconds(2))
    #expect(gate.plan(recording: [.system]).pausing == [.mic, .system])
    clock.set(origin + 2)
    #expect(gate.plan(recording: [.system]).pausing == [.mic])
}
