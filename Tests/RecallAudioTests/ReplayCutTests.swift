import Foundation
import RecallCore
import RecallProcessTestSupport
import RecallStorage
import Testing

@testable import RecallAudio

private let start = Date(timeIntervalSince1970: 2_000)

private func makeChunker(replayCut: ReplayCutRules = .standard) -> AudioChunker {
    AudioChunker(stream: .mic, replayCut: replayCut, detector: ThresholdDetector())
}

private func feed(
    _ audio: [Float],
    into chunker: inout AudioChunker,
    after seconds: Double = 0,
    heard: Bool = true
) -> [AudioChunk] {
    var found: [AudioChunk] = []
    let step = AudioChunk.transcriptionSampleRate / 10
    for first in stride(from: 0, to: audio.count, by: step) {
        let time = start.addingTimeInterval(seconds + Double(first) / TestAudio.rate)
        found += chunker.appendSlice(
            audio[first..<min(first + step, audio.count)],
            startingAt: time
        )
        guard chunker.replayCutHead != nil else { continue }
        if heard, let head = chunker.cutForReplay() {
            found.append(head)
        } else {
            chunker.skipReplayCut()
        }
    }
    return found
}

private func chunks(
    of audio: [Float],
    cutAfter seconds: Double? = nil,
    replayCut: ReplayCutRules = .standard,
    heard: Bool = true
) -> [AudioChunk] {
    var chunker = makeChunker(replayCut: replayCut)
    let asked = seconds.map { Int($0 * TestAudio.rate) } ?? audio.count
    var found = feed(Array(audio[..<asked]), into: &chunker, heard: heard)
    if seconds != nil { chunker.cutAtNextPause() }
    found += feed(
        Array(audio[asked...]),
        into: &chunker,
        after: Double(asked) / TestAudio.rate,
        heard: heard
    )
    return found + [chunker.finish()].compactMap { $0 }
}

@Test func aReplayCutWaitsForAShortPauseAndASecondOfFollowOn() throws {
    var chunker = makeChunker()
    let speech = feed(TestAudio.tone(seconds: 5), into: &chunker)
    let taken = chunker.cutAtNextPause()
    let early = feed(TestAudio.silence(seconds: 1.2), into: &chunker, after: 5)
    let cut = feed(TestAudio.silence(seconds: 0.3), into: &chunker, after: 6.2)

    #expect(speech.isEmpty)
    #expect(taken)
    #expect(early.isEmpty)

    let chunk = try #require(cut.first)
    #expect(cut.count == 1)
    #expect(chunk.startedAt == start)
    #expect(abs(chunk.duration - 5.3) < 0.05)
    #expect(!chunk.skipsSpeechCheck)
}

@Test(arguments: [0.6, 1.6])
func speechAfterAReplayCutLosesNoSampleAndRepeatsNone(pause: Double) {
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: pause)
        + TestAudio.tone(seconds: 4, frequency: 330) + TestAudio.silence(seconds: 4)

    let whole = chunks(of: audio)
    let cut = chunks(of: audio, cutAfter: 5)

    #expect(whole.count == 1)
    #expect(cut.count == 2)
    #expect(cut.flatMap(\.samples) == whole.flatMap(\.samples))
    #expect(cut.first?.startedAt == whole.first?.startedAt)
    #expect(abs((cut.first?.duration ?? 0) - 5.3) < 0.05)
    #expect(abs((cut.last?.startedAt ?? start).timeIntervalSince(cut[0].endedAt)) < 0.001)
    #expect(abs((cut.last?.endedAt ?? start).timeIntervalSince(whole[0].endedAt)) < 0.001)
    #expect(cut.last?.skipsSpeechCheck == true)
}

@Test func theQuietAfterAReplayCutIsSavedAsTheRestOfItsChunk() throws {
    let speech = TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 5)
    let later = TestAudio.tone(seconds: 2, frequency: 330) + TestAudio.silence(seconds: 4)

    let whole = chunks(of: speech + later)
    let cut = chunks(of: speech + later, cutAfter: 5)

    #expect(whole.count == 2)
    try #require(cut.count == 3)
    #expect(abs(cut[0].duration - 5.3) < 0.05)
    #expect(cut[0].samples + cut[1].samples == whole[0].samples)
    #expect(abs(cut[1].startedAt.timeIntervalSince(cut[0].endedAt)) < 0.001)
    #expect(cut[1].samples.allSatisfy { $0 == 0 })
    #expect(cut[1].duration >= 1)
    #expect(cut[1].skipsSpeechCheck)
    #expect(cut[2] == whole[1])
}

@Test func quietWordsAfterAReplayCutAreSavedWithTheirChunk() {
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 1, level: 0.002) + TestAudio.silence(seconds: 4)

    let whole = chunks(of: audio)
    let cut = chunks(of: audio, cutAfter: 5)

    #expect(whole.count == 1)
    #expect(cut.count == 2)
    #expect(cut.flatMap(\.samples) == whole.flatMap(\.samples))
    #expect(cut.last?.samples.contains { $0 != 0 } == true)
    #expect(cut.last?.skipsSpeechCheck == true)
}

@Test func soundAfterAReplayCutIsKeptOnlyAsFarAsTheUncutChunkReaches() throws {
    let audio =
        TestAudio.tone(seconds: 4) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 40, frequency: 330) + TestAudio.silence(seconds: 4)

    let whole = chunks(of: audio)
    let cut = chunks(of: audio, cutAfter: 4)

    #expect(whole.count == 2)
    try #require(cut.count == 3)
    #expect(abs(whole[0].duration - 30) < 0.001)
    #expect(cut[0].samples + cut[1].samples == whole[0].samples)
    #expect(cut[1].skipsSpeechCheck)
    #expect(cut[2] == whole[1])
    #expect(!cut[2].skipsSpeechCheck)
}

@Test(arguments: [0.0, 4.0])
func aShortWordAfterAReplayCutStaysWithTheSpeechItFollows(quietBeforeStop: Double) {
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 0.09, frequency: 330)
        + TestAudio.silence(seconds: quietBeforeStop)

    let whole = chunks(of: audio)
    let cut = chunks(of: audio, cutAfter: 5)

    #expect(whole.count == 1)
    #expect(cut.count == 2)
    #expect(cut.flatMap(\.samples) == whole.flatMap(\.samples))
    #expect((cut.last?.duration ?? 0) >= 1)
    #expect(cut.last?.skipsSpeechCheck == true)
}

@Test(arguments: [0.4, 0.8, 1.1])
func stoppingBeforeTheFollowOnIsASecondLongLeavesTheChunkWhole(quiet: Double) {
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: quiet)
        + TestAudio.tone(seconds: 0.09, frequency: 330)

    #expect(chunks(of: audio, cutAfter: 5) == chunks(of: audio))
}

@Test func aReplayCutWaitsForAPauseAndLapsesWithoutOne() {
    var rules = ReplayCutRules()
    rules.waitLimit = 2
    let audio =
        TestAudio.tone(seconds: 8) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 2) + TestAudio.silence(seconds: 4)

    let whole = chunks(of: audio)
    let lapsed = chunks(of: audio, cutAfter: 5, replayCut: rules)
    let cut = chunks(of: audio, cutAfter: 5)

    #expect(lapsed == whole)
    #expect(cut.count == 2)
    #expect(abs((cut.first?.duration ?? 0) - 8.3) < 0.05)
    #expect(cut.flatMap(\.samples) == whole.flatMap(\.samples))
}

@Test(arguments: [true, false])
func aRequestRepeatedInOnePauseStillCutsAfterAnEarlierOneLapsed(asksAgain: Bool) {
    var rules = ReplayCutRules()
    rules.waitLimit = 1
    var chunker = makeChunker(replayCut: rules)
    _ = feed(TestAudio.tone(seconds: 5), into: &chunker)
    let first = chunker.cutAtNextPause()
    let lapsed = feed(TestAudio.silence(seconds: 1.2), into: &chunker, after: 5)
    let noHead = chunker.replayCutHead == nil
    let second = asksAgain ? chunker.cutAtNextPause() : false
    let cut = feed(TestAudio.silence(seconds: 0.3), into: &chunker, after: 6.2)
    let rest = feed(TestAudio.silence(seconds: 3), into: &chunker, after: 6.5)
    let audio = TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 4.5)

    #expect(first)
    #expect(lapsed.isEmpty)
    #expect(noHead)
    #expect(second == asksAgain)
    #expect(cut.count == (asksAgain ? 1 : 0))
    #expect(abs((cut.first?.duration ?? 5.3) - 5.3) < 0.05)
    #expect(rest.count == 1)
    #expect(rest.first?.skipsSpeechCheck == asksAgain)
    #expect((cut + rest).flatMap(\.samples) == chunks(of: audio).flatMap(\.samples))
}

@Test func aReplayCutUsesItsOwnTimings() {
    var slow = ReplayCutRules()
    slow.pauseLength = 1
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 0.6)
        + TestAudio.tone(seconds: 2) + TestAudio.silence(seconds: 4)
    let cut = chunks(of: audio, cutAfter: 5, replayCut: slow)
    #expect(cut.count == 2)
    #expect(abs((cut.first?.duration ?? 0) - 8.6) < 0.1)
    #expect(cut.flatMap(\.samples) == chunks(of: audio).flatMap(\.samples))

    var long = ReplayCutRules()
    long.followOnLength = 2
    var chunker = makeChunker(replayCut: long)
    _ = feed(TestAudio.tone(seconds: 5), into: &chunker)
    let taken = chunker.cutAtNextPause()
    let early = feed(TestAudio.silence(seconds: 2.2), into: &chunker, after: 5)
    let late = feed(TestAudio.silence(seconds: 0.3), into: &chunker, after: 7.2)
    #expect(taken)
    #expect(early.isEmpty)
    #expect(late.count == 1)
}

@Test func aReplayCutNeverReachesAChunkThatOpensLater() {
    var rules = ReplayCutRules()
    rules.waitLimit = 120
    let audio =
        TestAudio.tone(seconds: 32) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 2) + TestAudio.silence(seconds: 4)

    #expect(chunks(of: audio, cutAfter: 5, replayCut: rules) == chunks(of: audio))
}

@Test func aReplayCutOnlyTakesSpeechHeardByItsCutoff() throws {
    var chunker = makeChunker()
    _ = feed(TestAudio.tone(seconds: 5), into: &chunker)

    let tooEarly = chunker.cutAtNextPause(heardBy: start.addingTimeInterval(-0.5))
    let quiet = feed(TestAudio.silence(seconds: 1.6), into: &chunker, after: 5)
    let dueBefore = chunker.replayCutHead != nil
    let taken = chunker.cutAtNextPause(heardBy: start)
    let cut = chunker.cutForReplay()

    #expect(!tooEarly)
    #expect(quiet.isEmpty)
    #expect(!dueBefore)
    #expect(taken)
    let head = try #require(cut)
    #expect(abs(head.duration - 5.3) < 0.05)
}

@Test func aHeadWithNoSpeechHeardIsLeftInItsChunk() {
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 4, frequency: 330) + TestAudio.silence(seconds: 4)

    #expect(chunks(of: audio, cutAfter: 5, heard: false) == chunks(of: audio))
}

@Test func repeatedReplayOpensCutEachChunkAtMostOnce() {
    let block = TestAudio.tone(seconds: 2) + TestAudio.silence(seconds: 1.5)
    let audio = [[Float]](repeating: block, count: 9).flatMap { $0 }
    var chunker = makeChunker()
    var found: [AudioChunk] = []
    var taken: [Int] = []

    for index in 0..<9 {
        if chunker.cutAtNextPause() { taken.append(index) }
        found += feed(block, into: &chunker, after: Double(index) * 3.5)
    }
    found += [chunker.finish()].compactMap { $0 }

    let whole = chunks(of: audio)
    #expect(taken == [1, 7])
    #expect(whole.count == 2)
    #expect(found.count == 4)
    #expect(abs((found.first?.duration ?? 0) - 2.3) < 0.05)
    #expect(found[0].samples + found[1].samples == whole[0].samples)
    #expect(found[2].samples + found[3].samples == whole[1].samples)
}

@Test func aSecondRequestInsideTenSecondsOfAudioIsRefused() {
    var rules = ReplayCutRules()
    rules.spacing = 20
    var chunker = makeChunker(replayCut: rules)
    var standard = makeChunker()
    var taken: [Bool] = []
    var usual: [Bool] = []

    for index in 0..<3 {
        let start = Double(index) * 6
        _ = feed(TestAudio.tone(seconds: 2), into: &chunker, after: start)
        _ = feed(TestAudio.tone(seconds: 2), into: &standard, after: start)
        taken.append(chunker.cutAtNextPause())
        usual.append(standard.cutAtNextPause())
        _ = feed(TestAudio.silence(seconds: 4), into: &chunker, after: start + 2)
        _ = feed(TestAudio.silence(seconds: 4), into: &standard, after: start + 2)
    }

    #expect(taken == [true, false, false])
    #expect(usual == [true, false, true])
}

@Test func aReopenSoonAfterAStopDoesNotCutAgain() {
    var chunker = makeChunker()
    _ = feed(TestAudio.tone(seconds: 5), into: &chunker)
    let taken = chunker.cutAtNextPause()
    let heads = feed(TestAudio.silence(seconds: 1.5), into: &chunker, after: 5)
    let rest = chunker.finish()

    let speech = feed(TestAudio.tone(seconds: 5), into: &chunker, after: 10)
    let again = chunker.cutAtNextPause()
    let quiet = feed(TestAudio.silence(seconds: 1.6), into: &chunker, after: 15)
    let due = chunker.replayCutHead != nil

    #expect(taken)
    #expect(heads.count == 1)
    #expect((rest?.duration ?? 0) >= 1)
    #expect(speech.isEmpty)
    #expect(!again)
    #expect(quiet.isEmpty)
    #expect(!due)
}

@Test func aReplayCutLeavesSpeechTheGatesWouldDropInItsChunk() {
    let audio =
        TestAudio.silence(seconds: 1) + TestAudio.tone(seconds: 0.09)
        + TestAudio.silence(seconds: 1.6) + TestAudio.tone(seconds: 1)
        + TestAudio.silence(seconds: 4)

    let whole = chunks(of: audio)
    let cut = chunks(of: audio, cutAfter: 1.1)

    #expect(whole.count == 1)
    #expect(cut.count == 2)
    #expect(abs((cut.first?.duration ?? 0) - 4) < 0.06)
    #expect(cut.first?.startedAt == whole.first?.startedAt)
    #expect(cut.flatMap(\.samples) == whole.flatMap(\.samples))
}

@Test func aDiscardOrABreakForgetsAReplayCut() {
    let speech = TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 1.6)
    for discards in [true, false] {
        var chunker = makeChunker()
        _ = feed(TestAudio.tone(seconds: 5), into: &chunker)
        let taken = chunker.cutAtNextPause()
        var finished: AudioChunk?
        if discards {
            chunker.discard()
        } else {
            finished = chunker.finish()
        }
        let later = feed(speech, into: &chunker, after: 60)
        let due = chunker.replayCutHead != nil
        let closed = feed(TestAudio.silence(seconds: 1.5), into: &chunker, after: 66.6)

        #expect(taken)
        #expect((finished == nil) == discards)
        #expect(later.isEmpty)
        #expect(!due)
        #expect(closed.count == 1)
        #expect(abs((closed.first?.duration ?? 0) - 8) < 0.05)
    }
}

@Test func aReplayCutWithNothingOpenDoesNothing() {
    var chunker = makeChunker()
    _ = feed(TestAudio.silence(seconds: 2), into: &chunker)

    let taken = chunker.cutAtNextPause()
    let speech = TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 1.6)
    let found = feed(speech, into: &chunker, after: 2)

    #expect(!taken)
    #expect(found.isEmpty)
}

@Test(arguments: [
    ["my password is", "hunter2 correct horse"],
    ["my password", "is hunter2 correct horse"],
])
func aSecretSpokenAcrossAReplayCutIsStillMasked(words: [String]) async throws {
    let audio =
        TestAudio.tone(seconds: 5, level: 0.1) + TestAudio.silence(seconds: 1.6)
        + TestAudio.tone(seconds: 4, level: 0.3) + TestAudio.silence(seconds: 4)
    let cut = chunks(of: audio, cutAfter: 5)
    try #require(cut.count == 2)
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { samples in
        samples.contains { abs($0) > 0.2 }
            ? [TranscriptSegment(start: 1.4, end: 2.2, text: words[1])]
            : [TranscriptSegment(start: 4, end: 4.9, text: words[0])]
    }
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )

    for chunk in cut {
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()

    let texts = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.text)
    #expect(texts.first == words[0])
    #expect(texts.count == 2)
    #expect(!texts.joined().contains("hunter2"))
    #expect(texts.joined().contains("correct horse"))
}

private struct HearsLoudSound: SpeechCheck {
    var above: Float = 0.1

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        samples.contains { abs($0) > above } ? .speech : .noSpeech
    }
}

private actor LateSpeechCheck: SpeechCheck {
    private var loaded = false
    private(set) var asked = 0

    func load() { loaded = true }

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        asked += 1
        guard loaded else { return .unknown }
        return samples.contains { abs($0) > 0.25 } ? .speech : .noSpeech
    }
}

private final class WindowedCheck: SpeechCheck, @unchecked Sendable {
    let windowSamples = 4_096
    private let lock = NSLock()
    private var sizes: [Int] = []

    var judged: [Int] { lock.withLock { sizes } }

    func verdict(on samples: [Float]) async -> SpeechVerdict {
        lock.withLock { sizes.append(samples.count) }
        return samples.contains { abs($0) > 0.1 } ? .speech : .noSpeech
    }
}

private struct ReplayRig {
    let context: CaptureContext
    let mic = FakeAudioInput()
    let system = FakeAudioInput()
    let handler = CollectingHandler()
    let pipeline: TranscriptionPipeline?
    let recorder: AudioRecorder

    init(
        engine: (any TranscriptionEngine)? = nil,
        check: any SpeechCheck = HearsLoudSound()
    ) throws {
        let context = try makeTestContext()
        self.context = context
        let pipeline = engine.map {
            TranscriptionPipeline(
                engine: $0,
                makeDiarizer: { _ in nil },
                database: context.database,
                storedAudio: EncryptedAudioReader(mediaFiles: context.mediaFiles)
            )
        }
        self.pipeline = pipeline
        let chunks: any AudioChunkHandler
        if let pipeline {
            chunks = pipeline
        } else {
            chunks = handler
        }
        var patient = ReplayCutRules()
        patient.waitLimit = 60
        recorder = AudioRecorder(
            context: context,
            chunkHandler: chunks,
            inputs: [.mic: mic, .system: system],
            options: AudioRecorderOptions(),
            timing: .fast,
            workFolder: context.dataDirectory.appendingPathComponent("work"),
            watchesSleep: false,
            speechCheck: check,
            replayCut: patient
        )
    }

    var segments: [AudioSegment] {
        (try? context.database.audioSegments.segments(from: .distantPast, to: .distantFuture))
            ?? []
    }
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private let inputs: [FakeAudioInput]
    private let began: Date
    private var samples: [Float] = []

    init(by inputs: [FakeAudioInput], from began: Date) {
        self.inputs = inputs
        self.began = began
    }

    var all: [Float] { lock.withLock { samples } }

    func push(_ more: [Float]) {
        let at = lock.withLock {
            defer { samples += more }
            return began.addingTimeInterval(Double(samples.count) / TestAudio.rate)
        }
        for input in inputs {
            input.push(more, startingAt: at)
        }
    }

    func pushRoomTone() {
        guard all.count < Int(7 * TestAudio.rate) else { return }
        push(TestAudio.noise(seconds: 0.1))
    }
}

private let spoken =
    TestAudio.noise(seconds: 1) + TestAudio.syllables(seconds: 4) + TestAudio.noise(seconds: 1)

@Test func speechIsSavedSoonAfterItEndsWithNoScreenMomentToMatch() async throws {
    let engine = ScriptedEngine { samples in
        samples.contains { abs($0) > 0.1 }
            ? [TranscriptSegment(start: 1, end: 4, text: "kettle on the stove")] : []
    }
    let rig = try ReplayRig(engine: engine)
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let transcripts = rig.context.database.transcripts
    let began = Date()
    let heard = Heard(by: [rig.mic], from: began)

    heard.push(spoken)
    let always = [Date.distantPast...Date.distantFuture]
    #expect(await rig.recorder.saveBuffered(capturedIn: always) == nil)
    try await waitUntil("the early cut within seven seconds of sound") {
        if await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) {
            heard.pushRoomTone()
        }
        return (try? transcripts.count()) == 1
    }
    await rig.recorder.stop()
    await rig.pipeline?.waitUntilIdle()

    let segments = rig.segments.sorted { $0.startedAt < $1.startedAt }
    try #require(segments.count == 2)
    let ended = segments[0].endedAt.timeIntervalSince(began)
    #expect(ended > 5.1 && ended < 5.4)
    #expect(abs(segments[1].startedAt.timeIntervalSince(segments[0].endedAt)) < 0.001)
    #expect(segments[1].endedAt.timeIntervalSince(segments[1].startedAt) >= 1)
    let reader = EncryptedAudioReader(mediaFiles: rig.context.mediaFiles)
    let decoded = try reader.samples(of: segments[0]) + reader.samples(of: segments[1])
    let length = segments[1].endedAt.timeIntervalSince(segments[0].startedAt)
    #expect(abs(Double(decoded.count) / TestAudio.rate - length) < 0.001)
    #expect(abs(Double(decoded.count - heard.all.count) / TestAudio.rate) < 0.1)
    #expect(decoded.contains { abs($0) > 0.1 })
    let rows = try transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(rows.map(\.text) == ["kettle on the stove", ""])
    #expect(rows.map(\.audioSegmentID) == segments.map(\.id))
    #expect(try transcripts.pendingAudioSegments().isEmpty)
}

@Test func aReplayCutMakesNoPlayableAudioBeforeTheWordsAreSaved() async throws {
    let engine = GatedEngine()
    let rig = try ReplayRig(engine: engine)
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let transcripts = rig.context.database.transcripts
    let heard = Heard(by: [rig.mic], from: Date())

    heard.push(spoken)
    try await waitUntil("the early cut") {
        if await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) {
            heard.pushRoomTone()
        }
        return rig.segments.count == 1
    }
    try await waitUntil("one clip in the transcriber") { await engine.waitingCount == 1 }

    #expect(try transcripts.count() == 0)
    #expect(try transcripts.pendingAudioSegments().map(\.id) == rig.segments.map(\.id))
    let store = try rig.context.mediaFiles.store()
    #expect(!FileManager.default.fileExists(atPath: store.playbackFolder.path))

    await engine.openGate()
    try await waitUntil("one transcript") { (try? transcripts.count()) == 1 }
    #expect(try transcripts.pendingAudioSegments().isEmpty)
    await rig.recorder.stop()
    await rig.pipeline?.waitUntilIdle()
    #expect(rig.segments.count == 2)
    #expect(try transcripts.pendingAudioSegments().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: store.playbackFolder.path))
}

@Test func speechOnBothStreamsCarriesOnInTheSameStretchAfterAReplayCut() async throws {
    let rig = try ReplayRig()
    let handler = rig.handler
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    let began = Date()
    let heard = Heard(by: [rig.mic, rig.system], from: began)

    heard.push(spoken)
    try await waitUntil("the early cut") {
        if await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) {
            heard.pushRoomTone()
        }
        return handler.chunks.count == 2
    }
    heard.push(TestAudio.syllables(seconds: 2) + TestAudio.noise(seconds: 3.5))
    try await waitUntil("four clips in the handler") { handler.chunks.count == 4 }
    await rig.recorder.stop()

    #expect(handler.chunks.count == 4)
    #expect(rig.segments.count == 4)
    for stream in AudioStream.allCases {
        let pair = handler.chunks.filter { $0.stream == stream }
            .sorted { $0.startedAt < $1.startedAt }
        try #require(pair.count == 2)
        let ended = pair[0].endedAt.timeIntervalSince(began)
        #expect(ended > 5.1 && ended < 5.4)
        #expect(!pair[0].skipsSpeechCheck)
        #expect(abs(pair[1].startedAt.timeIntervalSince(pair[0].endedAt)) < 0.001)
        #expect(!pair[1].startsNewStretch)
        #expect(pair[1].skipsSpeechCheck)
        var stretch = SpeechStretch(startedAt: pair[0].startedAt)
        stretch.append(pair[0])
        #expect(stretch.canTake(pair[1]))
        let saved = pair[0].samples + pair[1].samples
        #expect(saved == Array(heard.all.prefix(saved.count)))
        #expect(pair[1].samples.contains { abs($0) > 0.1 })
    }
}

@Test func speechOnBothStreamsThatNobodyAskedForClosesOnTheUsualQuiet() async throws {
    let rig = try ReplayRig()
    let handler = rig.handler
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    await rig.recorder.apply(RecordingState(callMode: true))
    let began = Date()
    let heard = Heard(by: [rig.mic, rig.system], from: began)

    heard.push(spoken + TestAudio.noise(seconds: 3.5))
    try await waitUntil("two clips in the handler") { handler.chunks.count == 2 }
    await rig.recorder.stop()

    #expect(handler.chunks.count == 2)
    #expect(rig.segments.count == 2)
    for stream in AudioStream.allCases {
        let whole = handler.chunks.filter { $0.stream == stream }
        try #require(whole.count == 1)
        #expect(!whole[0].skipsSpeechCheck)
        #expect(abs(whole[0].endedAt.timeIntervalSince(began) - 8) < 0.2)
        #expect(whole[0].samples == Array(heard.all.prefix(whole[0].samples.count)))
    }
}

@Test func aReplayCutAskedBeforeAPauseDoesNotReachSpeechAfterIt() async throws {
    let rig = try ReplayRig()
    let handler = rig.handler
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let began = Date()

    rig.mic.push(Array(spoken.dropLast(16_000)), startingAt: began)
    try await waitUntil("the early cut to be asked for") {
        await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture)
    }
    await rig.recorder.apply(RecordingState(paused: true))
    #expect(await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) == false)
    await rig.recorder.apply(RecordingState())

    let resumed = began.addingTimeInterval(30)
    rig.mic.push(spoken + TestAudio.noise(seconds: 2.5), startingAt: resumed)
    try await waitUntil("one clip in the handler") { handler.chunks.count == 1 }
    await rig.recorder.stop()

    let chunk = try #require(handler.chunks.first)
    #expect(handler.chunks.count == 1)
    #expect(rig.segments.count == 1)
    #expect(chunk.startedAt >= resumed.addingTimeInterval(-0.001))
    #expect(abs(chunk.duration - 8) < 0.2)
}

@Test func aHeadTheSpeechCheckCannotJudgeIsLeftInItsChunk() async throws {
    let check = LateSpeechCheck()
    let rig = try ReplayRig(check: check)
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let heard = Heard(by: [rig.mic], from: Date())

    heard.push(spoken)
    try await waitUntil("the first speech check") {
        if await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) {
            heard.pushRoomTone()
        }
        return await check.asked == 1
    }
    await check.load()
    heard.push(TestAudio.noise(seconds: 3.5))
    try await waitUntil("the clip without speech to be left out") {
        await rig.recorder.statusLine().contains("1 without speech not saved")
    }
    await rig.recorder.stop()

    #expect(rig.segments.isEmpty)
    #expect(rig.handler.chunks.isEmpty)
    #expect(await check.asked == 2)
}

@Test func aHeadIsJudgedOnWholeWindowsOfTheSpeechCheck() async throws {
    let check = WindowedCheck()
    let rig = try ReplayRig(check: check)
    let handler = rig.handler
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let began = Date()
    let heard = Heard(by: [rig.mic], from: began)

    heard.push(spoken)
    try await waitUntil("the early cut") {
        if await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture) {
            heard.pushRoomTone()
        }
        return handler.chunks.count == 1
    }
    await rig.recorder.stop()

    let head = try #require(handler.chunks.first)
    let judged = try #require(check.judged.first)
    let ended = head.endedAt.timeIntervalSince(began)
    #expect(ended > 5.1 && ended < 5.4)
    #expect(!head.skipsSpeechCheck)
    #expect(judged > 0)
    #expect(judged % 4_096 == 0)
    #expect(head.samples.count >= judged)
    #expect(head.samples.count - judged < 4_096)
}

@Test func soundAfterAnEarlyCutIsSavedOnlyWhereTheUncutChunkWouldSaveIt() async throws {
    let rig = try ReplayRig(check: HearsLoudSound(above: 0.25))
    let handler = rig.handler
    defer { try? FileManager.default.removeItem(at: rig.context.dataDirectory) }
    try await rig.recorder.start()
    let began = Date()
    let heard = Heard(by: [rig.mic], from: began)

    heard.push(TestAudio.noise(seconds: 1) + TestAudio.syllables(seconds: 4).map { $0 * 1.5 })
    try await waitUntil("the early cut to be asked for") {
        await rig.recorder.saveSpeechAtNextPause(heardBy: .distantFuture)
    }
    heard.push(
        TestAudio.noise(seconds: 1.6) + TestAudio.syllables(seconds: 40)
            + TestAudio.noise(seconds: 3.5)
    )
    try await waitUntil("the clip without speech to be left out") {
        await rig.recorder.statusLine().contains("1 without speech not saved")
    }
    await rig.recorder.stop()

    let chunks = handler.chunks.sorted { $0.startedAt < $1.startedAt }
    try #require(chunks.count == 2)
    #expect(abs(chunks[0].endedAt.timeIntervalSince(began) - 5.2) < 0.2)
    #expect(abs(chunks[1].startedAt.timeIntervalSince(chunks[0].endedAt)) < 0.001)
    #expect(abs(chunks[1].endedAt.timeIntervalSince(began) - 30) < 0.05)
    let saved = chunks[0].samples + chunks[1].samples
    #expect(saved == Array(heard.all.prefix(saved.count)))
    #expect(rig.segments.count == 2)
}
