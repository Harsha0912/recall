import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func recentMomentPagesBreakTiesBySubSecondTimeThenNewestRow() throws {
    let database = try TempDatabase().openDatabase()
    let times = [0.25, 0.5, 0.5, 0.5, 0.75, 1.0 / 3.0]
    for (index, time) in times.enumerated() {
        try database.moments.insert(
            makeMoment("moment \(index)", title: "\(index)", at: 1_800_000_000 + time)
        )
    }
    try database.moments.insert(makeMoment("outside", title: "late", at: 1_800_000_001))
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = Date(timeIntervalSince1970: 1_800_000_001)

    var position: RecentPosition?
    var titles: [String] = []
    while true {
        let page = try database.moments.recentMoments(
            from: start,
            to: end,
            before: position,
            limit: 2
        )
        titles += page.map(\.moment.windowTitle)
        guard let last = page.last, page.count == 2 else { break }
        position = last.position
    }

    #expect(titles == ["4", "3", "2", "1", "5", "0"])
}

@Test func recentSpeechPagesKeepTiesAndSkipEmptyOrEarlierSegments() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let starts: [(Double, String)] = [
        (-2, "begins earlier"), (0.5, "a"), (0.5, "b"), (0.5, ""), (0.9, "c"),
    ]
    for (offset, text) in starts {
        try database.transcripts.insert(
            TranscriptRecord(
                stream: .system,
                startedAt: start.addingTimeInterval(offset),
                endedAt: start.addingTimeInterval(offset + 3),
                speaker: "Speaker 1",
                text: text
            )
        )
    }

    var position: RecentPosition?
    var texts: [String] = []
    while true {
        let page = try database.transcripts.recentSegments(
            from: start,
            to: start.addingTimeInterval(1),
            before: position,
            limit: 1
        )
        texts += page.map(\.record.text)
        guard let last = page.last else { break }
        position = last.position
    }

    #expect(texts == ["c", "b", "a"])
}
