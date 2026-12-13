import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private func frames(_ count: Int, level: Float = 0) -> [Float] {
    Array(repeating: level, count: count * 480)
}

@Test func audioGatesSeparateQuietSteadyAndDetectedFrames() {
    let start = Date(timeIntervalSince1970: 0)
    var mic = AudioChunker(stream: .mic)
    mic.enableGateCounts()
    let steady = frames(10, level: 0.2)
    #expect(mic.append(steady + frames(10), startingAt: start).isEmpty)
    #expect(mic.gates?.frames == 20)
    #expect(mic.gates?.aboveQuietest == 10)
    #expect(mic.gates?.detected == 0)
    #expect(mic.gates?.opened == 0)

    let chunks = mic.append(steady + frames(100), startingAt: start + 0.6)
    #expect(chunks.count == 1)
    #expect(mic.gates?.aboveQuietest == 20)
    #expect(mic.gates?.detected == 10)
    #expect(mic.gates?.opened == 1)
    #expect(mic.gates?.emitted == 1)
}

@Test func audioGatesDistinguishRejectedAndDiscardedCandidates() {
    let start = Date(timeIntervalSince1970: 0)
    var mic = AudioChunker(stream: .mic)
    mic.enableGateCounts()
    let click = frames(1) + frames(1, level: 0.2)
    #expect(mic.append(click + frames(100), startingAt: start).isEmpty)
    #expect(mic.gates?.insufficientSpeech == 1)
    let faint = frames(1) + frames(6, level: 0.002) + frames(100)
    #expect(mic.append(faint, startingAt: start + 4).isEmpty)
    #expect(mic.gates?.silent == 1)
    #expect(mic.append(click, startingAt: start + 8).isEmpty)
    #expect(mic.finish() == nil)
    #expect(mic.gates?.tooShort == 1)
    #expect(mic.append(click, startingAt: start + 9).isEmpty)
    mic.discard()
    mic.discard()
    #expect(mic.gates?.opened == 4)
    #expect(mic.gates?.discarded == 1)
    #expect(mic.gates?.emitted == 0)
}

@Test func audioGatesAreOptInAndLeaveChunksIdentical() {
    let start = Date(timeIntervalSince1970: 0)
    let samples = frames(10) + frames(8, level: 0.2) + frames(100)
    var ordinary = AudioChunker(stream: .mic)
    var measured = AudioChunker(stream: .mic)
    var system = AudioChunker(stream: .system)
    measured.enableGateCounts()
    system.enableGateCounts()
    let expected = ordinary.append(samples, startingAt: start)
    #expect(expected.count == 1)
    #expect(measured.append(samples, startingAt: start) == expected)
    #expect(ordinary.gates == nil)
    #expect(system.gates == nil)
    #expect(measured.gates?.emitted == 1)
}

@Test func audioGatesSeparateSaveFailureFromSpeechRejection() async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let blocked = context.dataDirectory.appendingPathComponent("blocked")
    try Data().write(to: blocked, options: .withoutOverwriting)
    let mic = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: mic],
        options: AudioRecorderOptions(),
        workFolder: blocked,
        watchesSleep: false,
        reportsStreamCounts: true
    )
    try await recorder.start()
    mic.pushInOnePiece(frames(10) + frames(8, level: 0.2) + frames(100), startingAt: Date())
    #expect(
        await eventually {
            await recorder.statusDetails().contains { $0.hasSuffix("save failures 1") }
        }
    )
    let details = await recorder.statusDetails()
    await recorder.stop()
    #expect(details.contains { $0.contains("skipped for no speech 0, saved clips 0") })
    #expect(details.contains { $0.contains("emitted 1, checks 0") })
    #expect(!details.joined().contains(blocked.path))
}
