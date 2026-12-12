import Foundation
import RecallCore
import Testing

@testable import RecallStorage

private func at(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func audio(_ start: TimeInterval, _ end: TimeInterval) -> AudioSegment {
    AudioSegment(
        stream: .mic,
        file: "media/audio/day/\(start).m4a.enc",
        startedAt: at(start),
        endedAt: at(end),
        bytes: 100
    )
}

private func video(_ start: TimeInterval, _ end: TimeInterval) -> VideoSegment {
    VideoSegment(
        displayID: 1,
        file: "media/video/day/\(start).mov.enc",
        startedAt: at(start),
        endedAt: at(end),
        bytes: 1_000,
        width: 1_920,
        height: 1_080
    )
}

@Test func audioSegmentsComeBackByTimeAndDeleteWhole() throws {
    let database = try TempDatabase().openDatabase()
    let early = try database.audioSegments.insert(audio(0, 30))
    let late = try database.audioSegments.insert(audio(30, 60))
    #expect(early.id != nil)

    #expect(try database.audioSegments.segments(from: at(10), to: at(20)) == [early])
    #expect(try database.audioSegments.segments(from: at(0), to: at(100)) == [early, late])

    let deleted = try database.audioSegments.delete(from: at(25), to: at(29))
    #expect(deleted == [early])
    #expect(try database.audioSegments.segments(from: at(0), to: at(100)) == [late])
}

@Test func transcriptSearchFiltersBySpeakerAndTime() throws {
    let database = try TempDatabase().openDatabase()
    let segment = try database.audioSegments.insert(audio(0, 60))
    try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: segment.id,
            stream: .mic,
            startedAt: at(10),
            endedAt: at(14),
            speaker: "me",
            text: "Let us move the budget review to Friday"
        )
    )
    try database.transcripts.insert(
        TranscriptRecord(
            stream: .system,
            startedAt: at(100),
            endedAt: at(104),
            speaker: "speaker 2",
            text: "The budget is fine"
        )
    )

    #expect(try database.transcripts.search("budget").count == 2)
    #expect(try database.transcripts.search("budget", speaker: "ME").count == 1)
    #expect(try database.transcripts.search("budget", since: at(50)).count == 1)
    #expect(try database.transcripts.search("budget", until: at(50)).count == 1)
    let hit = try #require(try database.transcripts.search("friday").first)
    #expect(hit.snippet.contains("**Friday**"))
    #expect(hit.record.audioSegmentID == segment.id)
    #expect(try database.transcripts.search("C++ (draft)").isEmpty)
}

@Test func deletingAudioKeepsTheTranscriptButClearsTheLink() throws {
    let database = try TempDatabase().openDatabase()
    let segment = try database.audioSegments.insert(audio(0, 60))
    try database.transcripts.insert(
        TranscriptRecord(
            audioSegmentID: segment.id,
            stream: .mic,
            startedAt: at(70),
            endedAt: at(75),
            text: "kept text"
        )
    )

    try database.audioSegments.delete(from: at(0), to: at(60))

    let kept = try #require(try database.transcripts.search("kept").first)
    #expect(kept.record.audioSegmentID == nil)
}

@Test func deletedTranscriptsLeaveSearch() throws {
    let database = try TempDatabase().openDatabase()
    try database.transcripts.insert(
        TranscriptRecord(stream: .mic, startedAt: at(10), endedAt: at(12), text: "secret plan")
    )

    #expect(try database.transcripts.delete(from: at(0), to: at(11)) == 1)
    #expect(try database.transcripts.search("secret").isEmpty)
    #expect(try database.transcripts.count() == 0)
}

@Test func framesFindTheNearestOneAndTheirMoment() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("on screen", at: 5))
    let momentRowID = try #require(try database.moments.rowID(atOrBefore: at(12)))
    let segment = try database.video.insertSegment(video(0, 300))
    let segmentID = try #require(segment.id)
    let frames = try [10.0, 20.0, 40.0].map { seconds in
        try database.video.insertFrame(
            FrameRecord(
                capturedAt: at(seconds),
                displayID: 1,
                videoSegmentID: segmentID,
                offsetMilliseconds: Int(seconds * 1_000),
                momentRowID: seconds < 30 ? momentRowID : nil
            )
        )
    }

    #expect(try database.video.frame(nearest: at(14)) == frames[0])
    #expect(try database.video.frame(nearest: at(31)) == frames[2])
    #expect(try database.video.frame(nearest: at(31), displayID: 2) == nil)
    #expect(try database.video.frames(forMomentRowID: momentRowID) == Array(frames[0...1]))
    #expect(try database.video.frames(from: at(15), to: at(50)) == Array(frames[1...2]))
    let firstTwo = try database.video.frames(from: at(0), to: at(50), displayID: 1, limit: 2)
    #expect(firstTwo == Array(frames[0...1]))
    #expect(try database.video.frames(from: at(0), to: at(50), displayID: 2, limit: 9).isEmpty)
    #expect(try database.video.frames(from: at(0), to: at(50), displayID: nil, limit: 9) == frames)
    #expect(try database.video.segment(id: segmentID) == segment)
}

@Test func deletingAMomentClearsTheFrameLink() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("short lived", at: 5))
    let rowID = try database.moments.rowID(atOrBefore: at(5))
    let segmentID = try #require(try database.video.insertSegment(video(0, 300)).id)
    try database.video.insertFrame(
        FrameRecord(
            capturedAt: at(6),
            displayID: 1,
            videoSegmentID: segmentID,
            offsetMilliseconds: 6_000,
            momentRowID: rowID
        )
    )

    try database.moments.delete(from: at(0), to: at(10))

    #expect(try database.video.frames(from: at(0), to: at(10)).first?.momentRowID == nil)
}

@Test func deletingAVideoSegmentDeletesItsFrames() throws {
    let database = try TempDatabase().openDatabase()
    let segmentID = try #require(try database.video.insertSegment(video(0, 300)).id)
    try database.video.insertFrame(
        FrameRecord(
            capturedAt: at(250),
            displayID: 1,
            videoSegmentID: segmentID,
            offsetMilliseconds: 0
        )
    )

    let deleted = try database.video.deleteSegments(from: at(0), to: at(1))

    #expect(deleted.map(\.file) == ["media/video/day/0.0.mov.enc"])
    #expect(try database.video.frameCount() == 0)
}

@Test func deleteRecordsClearsEveryTableInTheRange() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("private moment", at: 100))
    try database.moments.insert(makeMoment("older moment", at: 10))
    try database.audioSegments.insert(audio(90, 120))
    try database.transcripts.insert(
        TranscriptRecord(stream: .mic, startedAt: at(95), endedAt: at(98), text: "private words")
    )
    let segmentID = try #require(try database.video.insertSegment(video(60, 360)).id)
    try database.video.insertFrame(
        FrameRecord(
            capturedAt: at(70),
            displayID: 1,
            videoSegmentID: segmentID,
            offsetMilliseconds: 0
        )
    )

    let deleted = try database.deleteRecords(from: at(95), to: at(200))

    #expect(deleted.moments == 1)
    #expect(deleted.transcriptSegments == 1)
    #expect(deleted.frames == 1)
    #expect(deleted.audioSegments.count == 1)
    #expect(deleted.videoSegments.count == 1)
    #expect(try database.moments.search("private").isEmpty)
    #expect(try database.transcripts.search("private").isEmpty)
    #expect(try database.moments.search("older").count == 1)
}

@Test func aMomentThatGrewIntoTheRangeIsDeleted() throws {
    let database = try TempDatabase().openDatabase()
    var moment = makeMoment("chat reply", at: 10)
    moment.updatedAt = at(50)
    try database.moments.insert(moment)

    #expect(try database.moments.moments(from: at(40), to: at(60)).count == 1)
    #expect(try database.moments.delete(from: at(40), to: at(60)) == 1)
}

private func linkedRowID(_ database: RecallDatabase, at seconds: TimeInterval) throws -> Int64? {
    _ = try database.insertVideo(
        video(seconds, seconds + 10),
        frames: [PendingFrame(capturedAt: at(seconds), offsetMilliseconds: 0)]
    )
    return try database.video.frames(from: at(seconds), to: at(seconds + 1)).first?.momentRowID
}

@Test func aMomentLastSeenLongBeforeTheFrameIsNotLinked() throws {
    let database = try TempDatabase().openDatabase()
    try database.moments.insert(makeMoment("long gone", at: 10))
    let late = 10 + MomentStore.onScreenLimit + 1

    #expect(try database.moments.rowID(atOrBefore: at(late)) == nil)
    #expect(try linkedRowID(database, at: late) == nil)
}

@Test func aMomentThatKeptGrowingIsStillLinkedLongAfterItStarted() throws {
    let database = try TempDatabase().openDatabase()
    var moment = makeMoment("chat reply", at: 10)
    let late = 10 + 2 * MomentStore.onScreenLimit
    moment.updatedAt = at(late - 30)
    try database.moments.insert(moment)

    let rowID = try #require(try database.moments.rowID(atOrBefore: at(late)))
    #expect(try linkedRowID(database, at: late) == rowID)
}
