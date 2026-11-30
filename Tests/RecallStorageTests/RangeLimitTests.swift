import Foundation
import RecallCore
import Testing

@testable import RecallStorage

/// The server asks for a page of a time range. The stores must read only
/// that page from SQLite, not the whole range, so asking for one entry
/// since 2000 stays cheap on years of history.

@Test func momentsInARangeStopAtTheLimitOldestFirst() throws {
    let database = try TempDatabase().openDatabase()
    for index in 0..<500 {
        try database.moments.insert(makeMoment("note \(index)", at: 1_800_000_000 + Double(index)))
    }

    let page = try database.moments.moments(from: .distantPast, to: .distantFuture, limit: 3)

    #expect(page.map(\.text) == ["note 0", "note 1", "note 2"])
    #expect(try database.moments.moments(from: .distantPast, to: .distantFuture).count == 500)
}

@Test func transcriptSegmentsFilterBySpeakerAndStopAtTheLimit() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    for index in 0..<300 {
        let at = start.addingTimeInterval(Double(index))
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .mic,
                startedAt: at,
                endedAt: at.addingTimeInterval(1),
                speaker: index.isMultiple(of: 3) ? "Me" : "speaker 2",
                text: "line \(index)"
            )
        )
    }

    let page = try database.transcripts.segments(
        from: .distantPast,
        to: .distantFuture,
        speaker: "ME",
        limit: 2
    )

    #expect(page.map(\.text) == ["line 0", "line 3"])
}
