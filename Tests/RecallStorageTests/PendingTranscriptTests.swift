import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func audio(_ start: TimeInterval, stream: AudioStream = .mic) -> AudioSegment {
    AudioSegment(
        stream: stream,
        file: "media/audio/day/\(start).m4a.enc",
        startedAt: at(start),
        endedAt: at(start + 30),
        bytes: 100
    )
}

private func transcript(of segment: AudioSegment, text: String = "hi") -> TranscriptRecord {
    TranscriptRecord(
        audioSegmentID: segment.id,
        stream: segment.stream,
        startedAt: segment.startedAt,
        endedAt: segment.endedAt,
        speaker: "Speaker 1",
        text: text
    )
}

@Test func pendingSegmentsAreTheOnesNoTranscriptPointsAt() throws {
    let database = try TempDatabase().openDatabase()
    let done = try database.audioSegments.insert(audio(0))
    let silent = try database.audioSegments.insert(audio(30))
    let waiting = try database.audioSegments.insert(audio(60))
    let other = try database.audioSegments.insert(audio(90, stream: .system))
    try database.transcripts.insert(transcript(of: done))
    try database.transcripts.insert(transcript(of: silent, text: ""))

    #expect(try database.transcripts.pendingAudioSegments() == [waiting, other])
    #expect(try database.transcripts.pendingAudioSegments(stream: .mic) == [waiting])
    let identity = try #require(waiting.identity)
    #expect(try database.transcripts.pendingAudioSegments(excluding: [identity]) == [other])
    #expect(try database.transcripts.pendingAudioSegments(limit: 1) == [waiting])
}

@Test func hasTranscriptLooksOnlyAtTheGivenSegmentAndTime() throws {
    let database = try TempDatabase().openDatabase()
    let segment = try database.audioSegments.insert(audio(0))
    try database.transcripts.insert(transcript(of: segment))
    let id = try #require(segment.id)

    #expect(try database.transcripts.hasTranscript(audioSegmentID: id, from: at(10), to: at(20)))
    #expect(!(try database.transcripts.hasTranscript(audioSegmentID: id, from: at(40), to: at(50))))
    #expect(
        !(try database.transcripts.hasTranscript(audioSegmentID: id + 1, from: at(0), to: at(30)))
    )
}

@Test func updatedSpeakersAreSavedAndSearchable() throws {
    let database = try TempDatabase().openDatabase()
    let segment = try database.audioSegments.insert(audio(0))
    var saved = try database.transcripts.insert(transcript(of: segment, text: "budget review"))
    saved.speaker = "Speaker 4"

    try database.transcripts.updateSpeakers(of: [saved])

    let reread = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    #expect(reread.map(\.speaker) == ["Speaker 4"])
    #expect(try database.transcripts.search("budget", speaker: "Speaker 4").count == 1)
    #expect(try database.transcripts.search("budget", speaker: "Speaker 1").isEmpty)
}

@Test func withTextOnlyLeavesOutEmptyRowsBeforeTheLimit() throws {
    let database = try TempDatabase().openDatabase()
    let spoken = try database.audioSegments.insert(audio(0))
    let silent = try database.audioSegments.insert(audio(30))
    try database.transcripts.insert(transcript(of: spoken, text: "budget review"))
    try database.transcripts.insert(transcript(of: silent, text: ""))

    let all = try database.transcripts.segments(from: .distantPast, to: .distantFuture)
    let spokenOnly = try database.transcripts.segments(
        from: .distantPast,
        to: .distantFuture,
        limit: 1,
        newestFirst: true,
        withTextOnly: true
    )

    #expect(all.map(\.text) == ["budget review", ""])
    #expect(spokenOnly.map(\.text) == ["budget review"])
}
