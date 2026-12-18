import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallAudio

private struct BriefSound: StoredAudioReader {
    let mic: [Float]
    let system: [Float]

    func samples(of segment: AudioSegment) throws -> [Float] {
        segment.stream == .mic ? mic : system
    }
}

private func pulse(offset: Int, level: Float) -> [Float] {
    let rate = AudioChunk.transcriptionSampleRate
    var samples = [Float](repeating: 0, count: rate * 4)
    for i in offset..<(offset + rate / 2) {
        samples[i] = i.isMultiple(of: 2) ? level : -level
    }
    return samples
}

@Test func briefSoundsStayDetectableAcrossWindowEdges() {
    for offset in [0, 12_000, 31_999, 56_000] {
        let samples = pulse(offset: offset, level: 0.018)
        #expect(!AudioLevel.hasSound(samples))
        #expect(AudioLevel.recordedLevel(samples) > AudioLevel.soundThreshold)
    }
    var impulse = silentSecond + silentSecond
    impulse[16_000] = 1
    for samples in [[], silentSecond, impulse, pulse(offset: 8_000, level: 0.009)] {
        #expect(AudioLevel.recordedLevel(samples) <= AudioLevel.soundThreshold)
    }
}

@Test func briefPairedSoundsRemainSearchableAfterAnEmptyLiveResult() async throws {
    let start = Date(timeIntervalSince1970: 100)
    let database = try makeTestDatabase()
    let source = BriefSound(
        mic: pulse(offset: 12_000, level: 0.018),
        system: pulse(offset: 31_999, level: 0.02)
    )
    let empty = ScriptedEngine { _ in [] }
    let first = TranscriptionPipeline(
        engine: empty,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )
    for stream in [AudioStream.mic, .system] {
        let segment = try insertAudioSegment(database, stream: stream, startedAt: start, seconds: 4)
        let chunk = AudioChunk(
            stream: stream,
            startedAt: start,
            samples: try source.samples(of: segment),
            audioSegment: segment
        )
        try await first.handle(chunk)
    }
    await first.waitUntilIdle()
    #expect(await empty.calls == 2)
    #expect(await first.counts().emptyWithSound == 2)
    #expect(try database.transcripts.count() == 0)
    #expect(try database.transcripts.pendingAudioSegments().count == 2)

    let engine = ScriptedEngine { samples in
        if samples == source.mic {
            return [TranscriptSegment(start: 0.75, end: 1.25, text: "jasper")]
        }
        if samples == source.system {
            return [TranscriptSegment(start: 2, end: 2.5, text: "ochre")]
        }
        throw EngineFailed()
    }
    let next = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: source
    )
    await next.catchUp()
    await next.waitUntilIdle()
    await next.catchUp()
    await next.waitUntilIdle()
    #expect(await engine.calls == 2)
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    #expect(try database.transcripts.search("jasper").map(\.record.stream) == [.mic])
    #expect(try database.transcripts.search("ochre").map(\.record.stream) == [.system])
}

@Test func deletedBriefSoundCannotReturnThroughCatchUp() async throws {
    let start = Date(timeIntervalSince1970: 120)
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: .mic, startedAt: start, seconds: 4)
    let samples = pulse(offset: 8_000, level: 0.018)
    let first = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [] },
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )
    try await first.handle(
        AudioChunk(stream: .mic, startedAt: start, samples: samples, audioSegment: segment)
    )
    await first.waitUntilIdle()
    #expect(try database.transcripts.pendingAudioSegments().map(\.id) == [segment.id])
    let id = try #require(segment.id)
    _ = try database.audioSegments.delete(id: id)
    let engine = ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "discarded")] }
    let next = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: BriefSound(mic: samples, system: [])
    )
    await next.catchUp()
    await next.waitUntilIdle()
    #expect(await engine.calls == 0)
    #expect(try database.transcripts.count() == 0)
}
