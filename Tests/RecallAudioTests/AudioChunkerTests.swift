import Foundation
import RecallCore
import Testing

@testable import RecallAudio

private let start = Date(timeIntervalSince1970: 1_000)

private func makeChunker(rules: ChunkingRules = .standard) -> AudioChunker {
    AudioChunker(stream: .mic, rules: rules, detector: ThresholdDetector())
}

@Test func nonstopSpeechIsCutAtThirtySecondsWithNothingLost() throws {
    var chunker = makeChunker()

    var chunks = chunker.append(TestAudio.tone(seconds: 70), startingAt: start)
    chunks += [chunker.finish()].compactMap { $0 }

    #expect(chunks.map { Int($0.duration.rounded()) } == [30, 30, 10])
    #expect(chunks.map(\.samples.count).reduce(0, +) == 70 * 16_000)
    #expect(abs(chunks[1].startedAt.timeIntervalSince(chunks[0].endedAt)) < 0.001)
}

@Test func aPauseAfterTwentySecondsEndsTheChunk() throws {
    var chunker = makeChunker()
    var audio: [Float] = []
    for _ in 0..<8 {
        audio += TestAudio.tone(seconds: 4) + TestAudio.silence(seconds: 0.6)
    }

    let chunks = chunker.append(audio, startingAt: start)

    let first = try #require(chunks.first)
    #expect(abs(first.duration - 22.7) < 0.05)
}

@Test func pausesBeforeTwentySecondsDoNotCut() {
    var chunker = makeChunker()
    let audio =
        TestAudio.tone(seconds: 5) + TestAudio.silence(seconds: 3) + TestAudio.tone(seconds: 5)

    let chunks = chunker.append(audio, startingAt: start)

    #expect(chunks.isEmpty)
    #expect(abs((chunker.finish()?.duration ?? 0) - 13) < 0.05)
}

@Test func quietSpeechInsideAChunkIsKept() throws {
    var chunker = makeChunker()
    let quiet = TestAudio.tone(seconds: 5, level: 0.004)
    let audio = TestAudio.tone(seconds: 5) + quiet + TestAudio.tone(seconds: 5)

    _ = chunker.append(audio, startingAt: start)
    let finished = chunker.finish()
    let chunk = try #require(finished)

    #expect(chunk.samples == audio)
}

@Test func aPlainlySilentChunkIsSkipped() {
    var chunker = makeChunker()

    let silent = chunker.append(TestAudio.silence(seconds: 60), startingAt: start)
    let hum = chunker.append(
        TestAudio.noise(seconds: 30, level: 0.002),
        startingAt: start.addingTimeInterval(60)
    )

    #expect(silent.isEmpty)
    #expect(hum.isEmpty)
    #expect(chunker.finish() == nil)
}

@Test func oneShortSoundKeepsTheWholeChunk() throws {
    var chunker = makeChunker()
    let audio =
        TestAudio.silence(seconds: 14) + TestAudio.tone(seconds: 0.2, level: 0.05)
        + TestAudio.silence(seconds: 16)

    let chunks = chunker.append(audio, startingAt: start)

    #expect(chunks.map { Int($0.duration.rounded()) } == [20])
    #expect(chunker.finish() == nil)
}

@Test func withoutTheGateSilenceIsKept() {
    var rules = ChunkingRules.standard
    rules.silenceGate = nil
    var chunker = makeChunker(rules: rules)

    #expect(chunker.append(TestAudio.silence(seconds: 30), startingAt: start).count == 1)
}

@Test func finishReturnsTheOpenChunkAndDiscardDropsIt() {
    var finished = makeChunker()
    var discarded = makeChunker()

    _ = finished.append(TestAudio.tone(seconds: 5), startingAt: start)
    _ = discarded.append(TestAudio.tone(seconds: 5) + [0.1, 0.2], startingAt: start)
    #expect(discarded.isHoldingAudio)
    discarded.discard()

    #expect(abs((finished.finish()?.duration ?? 0) - 5) < 0.05)
    #expect(!discarded.isHoldingAudio)
    #expect(discarded.finish() == nil)
}

@Test func aTinyLastChunkIsNotKept() {
    var chunker = makeChunker()

    let chunks = chunker.append(TestAudio.tone(seconds: 30.5), startingAt: start)

    #expect(chunks.count == 1)
    #expect(chunker.finish() == nil)
}

@Test func oddPieceSizesGiveTheSameChunks() {
    let audio = TestAudio.syllables(seconds: 65)
    var whole = makeChunker()
    var pieces = makeChunker()

    let expected = whole.append(audio, startingAt: start)
    var actual: [AudioChunk] = []
    for offset in stride(from: 0, to: audio.count, by: 1234) {
        let end = min(offset + 1234, audio.count)
        let date = start.addingTimeInterval(Double(offset) / TestAudio.rate)
        actual += pieces.append(Array(audio[offset..<end]), startingAt: date)
    }

    #expect(expected.count == 2)
    #expect(actual.map(\.samples) == expected.map(\.samples))
    let gaps = zip(actual, expected).map { abs($0.startedAt.timeIntervalSince($1.startedAt)) }
    #expect(gaps.allSatisfy { $0 < 0.001 })
}

@Test func audioAfterADroppedStretchStartsANewChunkAtItsOwnTime() throws {
    var chunker = makeChunker()

    var chunks = chunker.append(TestAudio.tone(seconds: 5), startingAt: start)
    let later = start.addingTimeInterval(20)
    chunks += chunker.append(TestAudio.tone(seconds: 5), startingAt: later)
    chunks += [chunker.finish()].compactMap { $0 }

    #expect(chunks.count == 2)
    #expect(chunks.first?.startedAt == start)
    #expect(chunks.last?.startedAt == later)
    #expect(chunks.map { Int($0.duration.rounded()) } == [5, 5])
}

@Test func smallTimingJitterKeepsAudioInOneChunk() {
    var chunker = makeChunker()

    var chunks = chunker.append(TestAudio.tone(seconds: 5), startingAt: start)
    chunks += chunker.append(TestAudio.tone(seconds: 5), startingAt: start.addingTimeInterval(5.2))
    chunks += [chunker.finish()].compactMap { $0 }

    #expect(chunks.count == 1)
}
