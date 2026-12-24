import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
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
    let media = try context.mediaFiles.store().folder.root
    try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
    let blocked = media.appendingPathComponent("audio")
    try Data().write(to: blocked, options: .withoutOverwriting)
    let mic = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: mic],
        options: AudioRecorderOptions(),
        watchesSleep: false,
        reportsStreamCounts: true
    )
    try await recorder.start()
    mic.pushInOnePiece(frames(10) + frames(8, level: 0.2) + frames(100), startingAt: Date())
    try await waitUntil("one failed save in the status details") {
        await recorder.statusDetails().contains { $0.hasSuffix("save failures 1") }
    }
    let details = await recorder.statusDetails()
    await recorder.stop()
    #expect(details.contains { $0.contains("skipped for no speech 0, saved clips 0") })
    #expect(details.contains { $0.contains("emitted 1, checks 0") })
    #expect(!details.joined().contains(blocked.path))
    #expect(recorder.lastSavedMicrophoneEnd == nil)
    let rows = try context.database.audioSegments.segments(from: .distantPast, to: .distantFuture)
    #expect(rows.isEmpty)
}

private struct FixedDetailedSpeechCheck: DetailedSpeechCheck {
    let answer: SpeechOutcome

    func outcome(on samples: [Float]) async -> SpeechOutcome { answer }

    func verdict(on samples: [Float]) async -> SpeechVerdict { answer.verdict }
}

@Test(arguments: [SpeechOutcome.speech, .unavailable, .failed, .noSpeech], [true, false])
func audioGatesReportWhyClipsWereSavedWithoutChangingSavePolicy(
    _ outcome: SpeechOutcome,
    _ reportsStreamCounts: Bool
) async throws {
    let expected: (verdict: SpeechVerdict, speech: Int, unavailable: Int, failed: Int)
    switch outcome {
    case .speech: expected = (.speech, 1, 0, 0)
    case .unavailable: expected = (.unknown, 0, 1, 0)
    case .failed: expected = (.unknown, 0, 0, 1)
    case .noSpeech: expected = (.noSpeech, 0, 0, 0)
    }
    #expect(outcome.verdict == expected.verdict)
    let saved = expected.speech + expected.unavailable + expected.failed
    let skipped = 1 - saved
    let expectedStatus = saved == 1 ? "1 clip saved" : "1 without speech not saved"

    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let mic = FakeAudioInput()
    let handler = CollectingHandler()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: handler,
        inputs: [.mic: mic],
        options: AudioRecorderOptions(),
        watchesSleep: false,
        speechCheck: FixedDetailedSpeechCheck(answer: outcome),
        reportsStreamCounts: reportsStreamCounts
    )
    try await recorder.start()
    mic.pushInOnePiece(frames(10) + frames(8, level: 0.2) + frames(100), startingAt: Date())

    try await waitUntil("the expected status line") {
        await recorder.statusLine().contains(expectedStatus)
    }
    let details = await recorder.statusDetails()
    await recorder.stop()

    if reportsStreamCounts {
        let reasons =
            "saved speech \(expected.speech), saved unavailable \(expected.unavailable), "
            + "saved after check failure \(expected.failed)"
        #expect(details.contains { $0.hasPrefix("mic gates:") && $0.contains(reasons) })
        let totals = "skipped for no speech \(skipped), saved clips \(saved)"
        #expect(details.contains { $0.hasSuffix(totals) })
    } else {
        #expect(details.isEmpty)
    }
    let segments = try context.database.audioSegments.segments(
        from: .distantPast,
        to: .distantFuture
    )
    #expect(segments.count == saved)
    #expect(handler.chunks.count == saved)
}
