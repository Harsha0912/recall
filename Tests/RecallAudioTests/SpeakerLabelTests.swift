import Foundation
import RecallAudio
import RecallCore
import Testing

@Test(arguments: [("a", "b"), ("b", "a")])
func microphoneGroupsAreAnonymousInEitherOrder(order: (String, String)) {
    var labels = SpeakerLabels(stream: .mic)

    #expect(labels.label(for: order.0) == "Speaker 1")
    #expect(labels.label(for: order.1) == "Speaker 2")
    #expect(labels.label(for: order.0) == "Speaker 1")
    #expect(labels.speakerCount == 2)
}

@Test(arguments: AudioStream.allCases)
func missingVoiceIDsStayUnknownWithoutTakingANumber(stream: AudioStream) {
    var labels = SpeakerLabels(stream: stream)
    #expect(labels.label(for: nil) == nil)
    #expect(labels.label(for: "") == nil)
    #expect(labels.label(for: " \t") == nil)
    #expect(labels.speakerCount == 0)
    #expect(labels.label(for: "Me") == "Speaker 1")
    #expect(labels.label(for: nil) == nil)
    #expect(labels.label(for: "") == nil)
    #expect(labels.speakerCount == 1)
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

@Test func liveStreamsNumberTheSameVoiceIDsIndependently() async throws {
    let database = try makeTestDatabase()
    let pipeline = TranscriptionPipeline(
        engine: ScriptedEngine { _ in
            [
                TranscriptSegment(start: 0, end: 0.25, text: "first"),
                TranscriptSegment(start: 0.25, end: 0.5, text: "unmatched"),
                TranscriptSegment(start: 0.5, end: 1, text: "second"),
            ]
        },
        makeDiarizer: { stream in
            FixedDiarizer(turns: [
                SpeakerTurn(start: 0, end: 0.25, speakerID: stream == .mic ? "A" : "B"),
                SpeakerTurn(start: 0.5, end: 1, speakerID: stream == .mic ? "B" : "A"),
            ])
        },
        database: database,
        storedAudio: nil
    )
    let start = Date(timeIntervalSince1970: 4_000)
    for time in [start, start + 1] {
        for stream in AudioStream.allCases {
            try await pipeline.handle(
                AudioChunk(stream: stream, startedAt: time, samples: loudSecond)
            )
        }
    }
    await pipeline.waitUntilIdle()

    let rows = try database.transcripts.segments(from: start, to: start + 2)
    for stream in AudioStream.allCases {
        let labels = rows.filter { $0.stream == stream }.map(\.speaker)
        #expect(labels == ["Speaker 1", nil, "Speaker 2", "Speaker 1", nil, "Speaker 2"])
    }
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

@Test(arguments: [false, true])
func anOverlappingLineCannotBorrowAnotherLinesTurn(reversed: Bool) {
    let matched = TranscriptSegment(start: 2, end: 10, text: "Second line")
    let turns = [SpeakerTurn(start: 2, end: 10, speakerID: "voice")]
    for other in [
        TranscriptSegment(start: 0, end: 8, text: "Before"),
        TranscriptSegment(start: 4, end: 12, text: "After"),
    ] {
        let segments = reversed ? [matched, other] : [other, matched]
        let expected: [String?] = reversed ? ["voice", nil] : [nil, "voice"]
        #expect(SpeakerAssignment.speakerIDs(for: segments, turns: turns) == expected)
        #expect(SpeakerAssignment.speakerIDs(for: [other], turns: turns) == ["voice"])
    }
}

@Test func aTurnCanCoverSeparateLinesAndDistinctPartsOfOverlappingLines() {
    let turns = [SpeakerTurn(start: 1, end: 11, speakerID: "voice")]
    let first = TranscriptSegment(start: 0, end: 8, text: "First")
    let separate = TranscriptSegment(start: 9, end: 12, text: "Separate")
    let partial = TranscriptSegment(start: 2, end: 12, text: "Partial")
    let inside = TranscriptSegment(start: 4, end: 6, text: "Inside")
    for lines in [[first, separate], [first, partial], [inside, first], [first, first]] {
        #expect(SpeakerAssignment.speakerIDs(for: lines, turns: turns) == ["voice", "voice"])
    }
}

@Test func otherSpeakersStillCompeteByTotalTimeOnAnOverlappingLine() {
    let segments = [
        TranscriptSegment(start: 0, end: 8, text: "First"),
        TranscriptSegment(start: 2, end: 10, text: "Second"),
    ]
    let turns = [
        SpeakerTurn(start: 2, end: 10, speakerID: "neighbor"),
        SpeakerTurn(start: 0, end: 0.75, speakerID: "a"),
        SpeakerTurn(start: 1, end: 1.75, speakerID: "a"),
        SpeakerTurn(start: 0, end: 1.5, speakerID: "b"),
    ]
    #expect(SpeakerAssignment.speakerIDs(for: segments, turns: turns) == ["a", "neighbor"])
    let reversed = SpeakerAssignment.speakerIDs(for: segments, turns: turns.reversed())
    #expect(reversed == ["a", "neighbor"])
}
