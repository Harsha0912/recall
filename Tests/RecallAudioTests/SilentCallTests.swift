import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

private final class CountingSpeechCheck: SpeechCheck, @unchecked Sendable {
    private let lock = NSLock()
    private let answer: SpeechVerdict
    private var count = 0

    init(_ answer: SpeechVerdict) {
        self.answer = answer
    }

    var asked: Int { lock.withLock { count } }

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        lock.withLock { count += 1 }
        return answer
    }
}

private enum SilentCall: String, CaseIterable {
    case unsure, speech, noSpeech, callModeOff

    var verdict: SpeechVerdict {
        switch self {
        case .unsure, .callModeOff: .unknown
        case .speech: .speech
        case .noSpeech: .noSpeech
        }
    }

    var heard: [AudioStream] {
        self == .callModeOff ? [.mic] : [.mic, .system]
    }

    var kept: [AudioStream] {
        self == .noSpeech ? [] : heard
    }
}

private func peak(_ samples: [Float]) -> Float {
    samples.reduce(0) { max($0, abs($1)) }
}

private func letGo(_ engine: ScriptedEngine, onceAsked clips: Int) async throws {
    do {
        try await waitUntil("every kept clip to be listened to") {
            await engine.calls >= clips
        }
    } catch {
        await engine.letGo()
        throw error
    }
    await engine.letGo()
}

@Test(arguments: SilentCall.allCases)
private func aCallFedThroughFakeInputsKeepsEachRouteApartThroughToSearch(
    call: SilentCall
) async throws {
    let context = try makeTestContext()
    defer { try? FileManager.default.removeItem(at: context.dataDirectory) }
    let seconds = 12
    let near = TestAudio.syllables(seconds: Double(seconds))
    let far = near.map { $0 / 2 }
    let loud = (peak(near) + peak(far)) / 2
    let engine = ScriptedEngine(held: true) { samples in
        let text = peak(samples) > loud ? "saffron harbour" : "cobalt lantern"
        return [TranscriptSegment(start: 1, end: 3, text: text)]
    }
    let reader = EncryptedAudioReader(mediaFiles: context.mediaFiles)
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: context.database,
        storedAudio: reader
    )
    let check = CountingSpeechCheck(call.verdict)
    let mic = FakeAudioInput()
    let system = FakeAudioInput()
    let recorder = AudioRecorder(
        context: context,
        chunkHandler: pipeline,
        inputs: [.mic: mic, .system: system],
        options: AudioRecorderOptions(),
        workFolder: context.dataDirectory.appendingPathComponent("work"),
        watchesSleep: false,
        speechCheck: check
    )

    try await recorder.start()
    await recorder.apply(RecordingState(callMode: call != .callModeOff))
    let start = Date()
    mic.push(near, startingAt: start)
    system.push(far, startingAt: start)
    async let answers: Void = letGo(engine, onceAsked: call.kept.count)
    await recorder.stop()
    await recorder.waitForChunkHandler()
    try await answers
    await pipeline.waitUntilIdle()

    #expect(check.asked == call.heard.count)
    #expect(await engine.calls == call.kept.count)
    let segments = try context.database.audioSegments
        .segments(from: .distantPast, to: .distantFuture)
        .sorted { $0.stream.rawValue < $1.stream.rawValue }
    #expect(segments.map(\.stream) == call.kept)
    let media = MediaFolder(dataDirectory: context.dataDirectory).root
    let saved = FileManager.default.enumerator(atPath: media.path)?.compactMap { $0 as? String }
    #expect((saved ?? []).filter { $0.hasSuffix(".enc") }.count == call.kept.count)

    let rows = try context.database.transcripts
        .segments(from: .distantPast, to: .distantFuture)
        .filter { !$0.text.isEmpty }
        .sorted { $0.stream.rawValue < $1.stream.rawValue }
    #expect(rows.map(\.stream) == call.kept)
    for (segment, row) in zip(segments, rows) {
        let stored = try reader.samples(of: segment)
        let length = seconds * AudioChunk.transcriptionSampleRate
        #expect(abs(stored.count - length) < 3_200)
        #expect((peak(stored) > loud) == (segment.stream == .mic))
        #expect(row.audioSegmentID == segment.id)
        #expect(row.text == (segment.stream == .mic ? "saffron harbour" : "cobalt lantern"))
    }
    if let first = segments.first, let last = segments.last, segments.count == 2 {
        #expect(first.startedAt < last.endedAt && last.startedAt < first.endedAt)
    }
    let transcripts = context.database.transcripts
    #expect(
        try transcripts.search("saffron").map(\.record.stream)
            == call.kept.filter { $0 == .mic }
    )
    #expect(
        try transcripts.search("cobalt").map(\.record.stream)
            == call.kept.filter { $0 == .system }
    )
}
