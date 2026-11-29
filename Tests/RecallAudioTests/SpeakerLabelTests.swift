import Foundation
import RecallAudio
import RecallCore
import Testing

@Test func onTheMicTheFirstVoiceIsMe() {
    var labels = SpeakerLabels(stream: .mic)

    #expect(labels.label(for: "a") == "Me")
    #expect(labels.label(for: "b") == "Speaker 2")
    #expect(labels.label(for: "a") == "Me")
    #expect(labels.label(for: nil) == "Me")
}

@Test func onSystemAudioVoicesAreNumberedInTheOrderTheySpoke() {
    var labels = SpeakerLabels(stream: .system)

    #expect(labels.label(for: "x") == "Speaker 1")
    #expect(labels.label(for: "y") == "Speaker 2")
    #expect(labels.label(for: "x") == "Speaker 1")
    #expect(labels.label(for: nil) == nil)
    #expect(labels.speakerCount == 2)
}

@Test func speakerNamesStayTheSameAcrossChunks() async throws {
    let database = try makeTestDatabase()
    let engine = ScriptedEngine { _ in
        [
            TranscriptSegment(start: 0, end: 0.4, text: "first"),
            TranscriptSegment(start: 0.5, end: 0.9, text: "second"),
        ]
    }
    // The live diarizer gives the same IDs in every chunk, the way FluidAudio
    // matches a known voice.
    let diarizer = FixedDiarizer(turns: [
        SpeakerTurn(start: 0, end: 0.45, speakerID: "voice-b"),
        SpeakerTurn(start: 0.45, end: 1, speakerID: "voice-a"),
    ])
    let pipeline = TranscriptionPipeline(
        engine: engine,
        makeDiarizer: { _ in diarizer },
        database: database,
        storedAudio: nil
    )

    for index in 0..<2 {
        let chunk = AudioChunk(
            stream: .system,
            startedAt: Date(timeIntervalSince1970: Double(index * 10)),
            samples: loudSecond
        )
        try await pipeline.handle(chunk)
    }
    await pipeline.waitUntilIdle()

    let speakers = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
        .map(\.speaker)
    #expect(speakers == ["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2"])
}

@Test func aSegmentGetsTheSpeakerWhoTalkedLongestDuringIt() {
    let segments = [
        TranscriptSegment(start: 0, end: 2, text: "a"),
        TranscriptSegment(start: 5, end: 6, text: "b"),
    ]
    let turns = [
        SpeakerTurn(start: 0, end: 0.5, speakerID: "short"),
        SpeakerTurn(start: 0.5, end: 2, speakerID: "long"),
    ]

    #expect(SpeakerAssignment.speakerIDs(for: segments, turns: turns) == ["long", nil])
}

@Test func tiedOverlapsAlwaysPickTheSameSpeaker() {
    let segments = [TranscriptSegment(start: 0, end: 2, text: "a")]
    let turns = [
        SpeakerTurn(start: 1, end: 2, speakerID: "b"),
        SpeakerTurn(start: 0, end: 1, speakerID: "a"),
    ]

    #expect(SpeakerAssignment.speakerIDs(for: segments, turns: turns) == ["a"])
}
