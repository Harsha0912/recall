import Foundation
import RecallAudio
import RecallCore
import RecallStorage
import Testing

private let start = Date(timeIntervalSince1970: 1_000)
private let failingSound: Float = 0.3
private let wordlessSound: Float = 0.25
private let reason = EngineFailed().localizedDescription

private func pipeline() throws -> TranscriptionPipeline {
    let engine = ScriptedEngine { samples in
        if samples[0] >= failingSound { throw EngineFailed() }
        if samples[0] >= wordlessSound { return [] }
        return [TranscriptSegment(start: 0, end: 1, text: "hello")]
    }
    return TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: try makeTestDatabase(),
        storedAudio: nil
    )
}

private func play(
    _ pipeline: TranscriptionPipeline,
    _ stream: AudioStream,
    level: Float = 0.2,
    at seconds: TimeInterval
) async throws {
    try await pipeline.handle(
        AudioChunk(
            stream: stream,
            startedAt: start.addingTimeInterval(seconds),
            samples: [Float](repeating: level, count: AudioChunk.transcriptionSampleRate)
        )
    )
    await pipeline.waitUntilIdle()
}

@Test func aSystemAudioFailureIsNamedApartFromHealthyMicrophoneSpeech() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .system, level: failingSound, at: 0)
    try await play(pipeline, .mic, at: 1)

    let line = await pipeline.statusLine()
    #expect(line == "1 chunks transcribed, 1 failed in system audio, last: \(reason)")
    #expect(!line.contains(" failed, last: "))
    let counts = await pipeline.counts()
    #expect(counts.failed == 1)
    #expect(counts.lastError == reason)
}

@Test func aMicrophoneFailureKeepsItsWordingUntilSpeechTranscribes() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .mic, level: failingSound, at: 0)
    #expect(await pipeline.statusLine() == "0 chunks transcribed, 1 failed, last: \(reason)")

    try await play(pipeline, .mic, at: 1)
    #expect(await pipeline.statusLine() == "1 chunks transcribed")
}

@Test func failuresInBothStreamsAreEachReported() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .mic, level: failingSound, at: 0)
    try await play(pipeline, .system, level: failingSound, at: 1)

    #expect(
        await pipeline.statusLine()
            == "0 chunks transcribed, 1 failed, last: \(reason), "
            + "1 failed in system audio, last: \(reason)"
    )
    #expect(await pipeline.counts().failed == 2)
}

@Test func wordlessMicrophoneSoundNeverBorrowsASystemAudioFailure() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .system, level: failingSound, at: 0)
    try await play(pipeline, .mic, level: wordlessSound, at: 1)

    let line = await pipeline.statusLine()
    #expect(
        line
            == "0 chunks transcribed, 1 empty with sound, "
            + "1 failed in system audio, last: \(reason)"
    )
    #expect(!line.contains(" failed, last: "))
}

@Test func quietInputAfterARecoveredMicDoesNotReviveAnOldError() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .mic, level: failingSound, at: 0)
    try await play(pipeline, .mic, at: 1)
    try await play(pipeline, .mic, level: wordlessSound, at: 2)
    let line = await pipeline.statusLine()
    #expect(line == "1 chunks transcribed, 1 empty with sound")
    #expect(await pipeline.counts().failed == 1)
}

@Test func aWordlessClipDoesNotReplaceTheActualFailureReason() async throws {
    let pipeline = try pipeline()
    try await play(pipeline, .mic, level: failingSound, at: 0)
    try await play(pipeline, .mic, level: wordlessSound, at: 1)
    #expect(
        await pipeline.statusLine()
            == "0 chunks transcribed, 1 empty with sound, 1 failed, last: \(reason)"
    )
}

@Test(arguments: [true, false])
func retryingTheFailedClipFromDiskRestoresTheMicStatus(heardWords: Bool) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: .mic, startedAt: start)
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { samples in
            if samples[0] >= failingSound { throw EngineFailed() }
            return heardWords ? [TranscriptSegment(start: 0, end: 1, text: "recovered")] : []
        },
        makeDiarizer: { _ in nil },
        makeStretchDiarizer: { _ in
            FixedDiarizer(turns: [SpeakerTurn(start: 0, end: 1, speakerID: "voice")])
        },
        database: database,
        storedAudio: FakeStoredAudio()
    )
    try await pipeline.handle(
        AudioChunk(
            stream: .mic,
            startedAt: start,
            samples: [Float](repeating: failingSound, count: AudioChunk.transcriptionSampleRate),
            audioSegment: segment
        )
    )
    await pipeline.waitUntilIdle()
    let counts = await pipeline.counts()
    #expect(counts.failed == 1)
    #expect(counts.caughtUp == (heardWords ? 1 : 0))
    #expect(counts.emptyWithSound == (heardWords ? 0 : 1))
    #expect(try database.transcripts.pendingAudioSegments().isEmpty)
    let status = heardWords ? "1 chunks transcribed" : "0 chunks transcribed, 1 empty with sound"
    #expect(await pipeline.statusLine() == status)

    let before = try database.transcripts.segments(from: start, to: start + 1)
    var expected = try #require(before.first)
    #expect(expected.audioSegmentID == segment.id)
    #expect(expected.speaker == nil)
    #expect(expected.text == (heardWords ? "recovered" : ""))
    await pipeline.finishStretches()
    if heardWords { expected.speaker = "Speaker 1" }
    #expect(try database.transcripts.segments(from: start, to: start + 1) == [expected])
    #expect(await pipeline.counts().relabeled == (heardWords ? 1 : 0))
}

@Test func catchingUpAnotherClipCannotClearAnUnreadableClipWarning() async throws {
    struct Reader: StoredAudioReader {
        let missing: String
        func samples(of segment: AudioSegment) throws -> [Float] {
            guard segment.file != missing else { throw CocoaError(.fileNoSuchFile) }
            return loudSecond
        }
    }
    let database = try makeTestDatabase()
    let first = try insertAudioSegment(database, stream: .mic, startedAt: start)
    _ = try insertAudioSegment(database, stream: .mic, startedAt: start.addingTimeInterval(3))
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in [TranscriptSegment(start: 0, end: 1, text: "other")] },
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: Reader(missing: first.file)
    )
    await pipeline.catchUp()
    await pipeline.waitUntilIdle()
    let counts = await pipeline.counts()
    #expect(counts.failed == 1)
    #expect(counts.caughtUp == 1)
    #expect(try database.transcripts.pendingAudioSegments().map(\.file) == [first.file])
    #expect(await pipeline.statusLine().contains("1 failed, last: "))
}

@Test(.timeLimit(.minutes(1)), arguments: [AudioStream.mic, .system])
func onlyAnActiveSavedMicClipShowsTranscriptionWork(_ stream: AudioStream) async throws {
    let database = try makeTestDatabase()
    let segment = try insertAudioSegment(database, stream: stream, startedAt: start)
    let engine = GatedEngine()
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in nil },
        database: database,
        storedAudio: nil
    )
    try await pipeline.handle(
        AudioChunk(
            stream: stream,
            startedAt: start,
            samples: loudSecond,
            audioSegment: segment
        )
    )
    let end = ContinuousClock.now.advanced(by: .seconds(10))
    while await engine.waitingCount == 0, ContinuousClock.now < end {
        await Task.yield()
    }
    let waiting = await engine.waitingCount
    let line = await pipeline.statusLine()
    await engine.openGate()
    await pipeline.waitUntilIdle()
    try #require(waiting == 1)
    #expect(line.contains("processing mic audio") == (stream == .mic))
    #expect(await pipeline.statusLine() == "1 chunks transcribed")
    #expect(try database.transcripts.count() == 1)
}
