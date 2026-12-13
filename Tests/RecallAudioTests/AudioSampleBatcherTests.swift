import Foundation
import Testing

@testable import RecallAudio

private let rate = Double(AudioChunk.transcriptionSampleRate)

private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var pieces: [AudioSamples] = []

    var all: [AudioSamples] { lock.withLock { pieces } }

    func add(_ piece: AudioSamples) {
        lock.withLock { pieces.append(piece) }
    }
}

private struct PieceMaker {
    let date = Date(timeIntervalSinceReferenceDate: 1_000)
    let instant = ContinuousClock.now

    func piece(at offset: Int, count: Int, level: Float = 0.1) -> AudioSamples {
        let seconds = Double(offset) / rate
        return AudioSamples(
            samples: Array(repeating: level, count: count),
            startedAt: date.addingTimeInterval(seconds),
            heardAt: instant + .seconds(seconds)
        )
    }
}

@Test func batcherHandsOverOnceTheBatchReachesTheThreshold() {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()

    batcher.add(maker.piece(at: 0, count: 800))
    #expect(out.all.isEmpty)
    batcher.add(maker.piece(at: 800, count: 799))
    #expect(out.all.isEmpty)
    batcher.add(maker.piece(at: 1_599, count: 1))

    #expect(out.all.count == 1)
    #expect(out.all.first?.samples.count == 1_600)
}

@Test func batchKeepsTheFirstPieceTimesAndCoversTheWholeRange() throws {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()
    let first = maker.piece(at: 0, count: 1_000, level: 0.1)
    let second = maker.piece(at: 1_000, count: 1_000, level: 0.2)

    batcher.add(first)
    batcher.add(second)

    let batch = try #require(out.all.first)
    #expect(batch.startedAt == first.startedAt)
    #expect(batch.heardAt == first.heardAt)
    #expect(batch.samples == first.samples + second.samples)
    let end = batch.startedAt.addingTimeInterval(Double(batch.samples.count) / rate)
    let secondEnd = second.startedAt.addingTimeInterval(Double(second.samples.count) / rate)
    #expect(abs(end.timeIntervalSince(secondEnd)) < 0.000_001)
}

@Test func batcherHandsOverWhatIsLeftWhenClosed() {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()

    batcher.add(maker.piece(at: 0, count: 500))
    batcher.close()

    #expect(out.all.map(\.samples.count) == [500])
    batcher.add(maker.piece(at: 500, count: 10))
    #expect(out.all.map(\.samples.count) == [500, 10])
}

@Test func batcherHandsOverBeforeAPieceThatDoesNotFollowOn() throws {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()
    let early = maker.piece(at: 0, count: 500)
    let late = maker.piece(at: 500 + 16_000, count: 500)

    batcher.add(early)
    batcher.add(late)

    #expect(out.all.count == 1)
    let first = try #require(out.all.first)
    #expect(first.heardAt == early.heardAt)
    #expect(first.samples.count == 500)
    batcher.close()
    let second = try #require(out.all.last)
    #expect(second.heardAt == late.heardAt)
    #expect(second.startedAt == late.startedAt)
}

@Test func batcherTreatsSmallTimingJitterAsFollowingOn() {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()

    batcher.add(maker.piece(at: 0, count: 800))
    batcher.add(maker.piece(at: 800 + 160, count: 800))

    #expect(out.all.map(\.samples.count) == [1_600])
}

@Test func batcherDropsHeldAudioWhenDiscarded() {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()

    batcher.add(maker.piece(at: 0, count: 500))
    batcher.discard()
    batcher.close()

    #expect(out.all.isEmpty)
}

@Test func batcherIgnoresEmptyPieces() {
    let out = Collected()
    let batcher = AudioSampleBatcher(minimumSamples: 1_600, deliver: { out.add($0) })
    let maker = PieceMaker()

    batcher.add(maker.piece(at: 0, count: 0))
    batcher.close()

    #expect(out.all.isEmpty)
}
