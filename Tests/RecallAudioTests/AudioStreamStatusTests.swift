import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

private actor RejectFirstClip: SpeechCheck {
    private var first = true

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        defer { first = false }
        return first ? .noSpeech : .speech
    }
}

private func totals(_ stream: AudioStream, samples: Int = 0, rejected: Int = 0, saved: Int = 0)
    -> String
{
    "\(stream.rawValue) totals: processed samples \(samples), "
        + "skipped for no speech \(rejected), saved clips \(saved)"
}

@Test func audioDetailsSeparateSamplesSpeechRejectionsAndSavesByStream() async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let mic = FakeAudioInput()
    let system = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: mic, .system: system],
        options: AudioRecorderOptions(),
        watchesSleep: false,
        speechCheck: RejectFirstClip(),
        reportsStreamCounts: true
    )
    try await recorder.start()
    #expect(await recorder.statusDetails() == [totals(.mic)])
    await recorder.apply(RecordingState(callMode: true))
    #expect(await recorder.statusDetails() == [totals(.mic), totals(.system)])

    let start = Date()
    let quiet = TestAudio.silence(seconds: 1)
    mic.push(quiet, startingAt: start)
    try await waitUntil("the quiet sound in the status details") {
        let details = await recorder.statusDetails()
        return details.count == 3 && details[0] == totals(.mic, samples: quiet.count)
            && details[1].hasPrefix(
                "mic gates: frames 33, above quiet threshold 0, detected 0, "
            )
            && details[2] == totals(.system)
    }
    let speech = TestAudio.syllables(seconds: 2) + TestAudio.silence(seconds: 4)
    mic.push(speech, startingAt: start.addingTimeInterval(1))
    let rejected = totals(.mic, samples: quiet.count + speech.count, rejected: 1)
    try await waitUntil("the rejected sound in the status details") {
        await recorder.statusDetails().first == rejected
    }
    let details = await recorder.statusDetails()
    let gates = try #require(details.first { $0.hasPrefix("mic gates:") })
    #expect(details == [rejected, gates, totals(.system)])
    #expect(gates.contains("emitted 1, checks 1, pending 0, invalidated 0, save failures 0"))

    system.push(speech, startingAt: start)
    let saved = totals(.system, samples: speech.count, saved: 1)
    try await waitUntil("all three status details") {
        await recorder.statusDetails() == [rejected, gates, saved]
    }
    #expect(recorder.lastSavedMicrophoneEnd == nil)
    #expect(
        await recorder.statusLine()
            == "mic recording, system recording, 1 clip saved, 1 without speech not saved"
    )

    await recorder.apply(RecordingState(paused: true, callMode: true))
    #expect(await recorder.statusDetails().isEmpty)
    await recorder.apply(RecordingState(callMode: true))
    #expect(await recorder.statusDetails() == [rejected, gates, saved])
    await recorder.stop()
    #expect(await recorder.statusDetails().isEmpty)
}

@Test func omittedMicrophoneHasNoAudioDetailEvenInCallMode() async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: FakeAudioInput(), .system: FakeAudioInput()],
        options: AudioRecorderOptions(streams: [.system]),
        watchesSleep: false,
        reportsStreamCounts: true
    )
    try await recorder.start()
    #expect(await recorder.statusDetails().isEmpty)
    await recorder.apply(RecordingState(callMode: true))
    #expect(await recorder.statusDetails() == [totals(.system)])
    await recorder.stop()
}

@Test func ordinaryAudioStatusIsStableWhileProcessingSamples() async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let mic = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: CollectingHandler(),
        inputs: [.mic: mic],
        options: AudioRecorderOptions(),
        watchesSleep: false
    )
    try await recorder.start()
    let summary = await recorder.statusLine()
    #expect(await recorder.statusDetails().isEmpty)
    mic.push(TestAudio.syllables(seconds: 2), startingAt: Date())
    try await waitUntil("the recorder to hold sound") { await recorder.isHoldingAudio() }
    #expect(await recorder.statusLine() == summary)
    #expect(await recorder.statusDetails().isEmpty)
    await recorder.apply(RecordingState(paused: true))
    await recorder.stop()
}
