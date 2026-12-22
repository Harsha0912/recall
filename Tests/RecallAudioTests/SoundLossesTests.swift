import Foundation
import RecallStorage
import Testing

@testable import RecallAudio

private let start = Date(timeIntervalSince1970: 9_000)

struct SoundLossesTests {
    private func misses(_ losses: SoundLosses, at second: Double, heard: Bool = true) -> Bool {
        losses.mayMiss(from: start + second - 10, to: start + second, hasHeard: { _ in heard })
    }

    private func recording() -> SoundLosses {
        let losses = SoundLosses(knownFrom: start - 100)
        losses.began(at: start)
        losses.arrived(from: start, to: start + 30, afterGap: false)
        losses.arrived(from: start + 30.1, to: start + 60, afterGap: false)
        return losses
    }

    @Test func soundWithoutAGapIsKnown() {
        let losses = recording()
        #expect(misses(losses, at: 5))
        #expect(!misses(losses, at: 11))
        #expect(!misses(losses, at: 60))
        #expect(misses(losses, at: 61))
    }

    @Test func aGapCountsForTenSeconds() {
        let losses = recording()
        losses.arrived(from: start + 61, to: start + 90, afterGap: false)
        #expect(misses(losses, at: 60.5))
        #expect(misses(losses, at: 70))
        #expect(!misses(losses, at: 72))
        losses.arrived(from: start + 90, to: start + 120, afterGap: true)
        #expect(misses(losses, at: 99))
        #expect(!misses(losses, at: 101))
    }

    @Test func aClockThatStepsBackCounts() {
        let losses = recording()
        losses.arrived(from: start + 40, to: start + 80, afterGap: false)
        #expect(misses(losses, at: 49))
        #expect(!misses(losses, at: 51))
    }

    @Test func aStreamThatEndedStopsCounting() {
        let losses = recording()
        losses.ended(at: start + 60)
        #expect(misses(losses, at: 40))
        #expect(misses(losses, at: 69))
        #expect(!misses(losses, at: 71))
    }

    @Test func aStreamThatShouldRecordButDoesNotIsUnknown() {
        let losses = recording()
        losses.ended(at: start + 60)
        losses.expected(at: start + 60)
        #expect(misses(losses, at: 100))
        losses.expected(at: start + 110)
        losses.began(at: start + 200)
        losses.arrived(from: start + 200, to: start + 230, afterGap: false)
        #expect(misses(losses, at: 100))
        #expect(misses(losses, at: 209))
        #expect(!misses(losses, at: 211))
        losses.ended(at: start + 230)
        losses.expected(at: start + 230)
        losses.notExpected(at: start + 240)
        #expect(misses(losses, at: 249))
        #expect(!misses(losses, at: 251))
    }

    @Test func aClipThatWasListenedToIsKnown() throws {
        let losses = recording()
        let clip = try #require(
            AudioSegment(
                id: 2,
                stream: .mic,
                file: "b.m4a",
                startedAt: start + 20,
                endedAt: start + 25,
                bytes: 1
            ).identity
        )
        losses.saved(clip, from: start + 20, to: start + 25)
        let now = start + 30
        #expect(losses.mayMiss(from: now - 10, to: now, hasHeard: { _ in false }))
        #expect(
            !losses.mayMiss(
                from: now - 10,
                to: now,
                besides: [start + 20],
                hasHeard: { _ in false }
            )
        )
    }

    @Test func speechTooQuietToKeepIsReported() {
        var chunker = AudioChunker(stream: .mic)
        let sound =
            TestAudio.silence(seconds: 2) + TestAudio.tone(seconds: 1, level: 0.0035)
            + TestAudio.silence(seconds: 4)
        #expect(chunker.append(sound, startingAt: start - 2).isEmpty)
        let lost = chunker.takeLostSpeech()
        #expect(lost.count == 1)
        #expect(lost.first.map { $0.from <= start + 0.1 && $0.to >= start + 1 } == true)
        #expect(chunker.takeLostSpeech().isEmpty)
    }

    @Test func aSavedClipIsKnownOnceItIsHeard() throws {
        let losses = recording()
        let clip = try #require(
            AudioSegment(
                id: 1,
                stream: .mic,
                file: "a.m4a",
                startedAt: start + 20,
                endedAt: start + 25,
                bytes: 1
            ).identity
        )
        losses.saved(clip, from: start + 20, to: start + 25)
        #expect(misses(losses, at: 30, heard: false))
        #expect(!misses(losses, at: 30))
        #expect(!misses(losses, at: 36, heard: false))
    }

    @Test func whatIsForgottenIsUnknown() {
        let losses = recording()
        for index in 0..<300 {
            losses.lost(from: start + 60 + Double(index), to: start + 60 + Double(index))
        }
        #expect(misses(losses, at: 40))
    }
}
