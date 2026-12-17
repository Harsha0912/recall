import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallServer

private func timelineQueries(in folder: URL, screens: [TimeInterval]) throws -> RecallQueries {
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    for time in screens {
        try database.moments.insert(
            Moment(
                timestamp: Date(timeIntervalSince1970: time),
                appName: "Editor",
                bundleID: "com.example.editor",
                windowTitle: "Notes",
                text: String(repeating: "a", count: 2_500),
                source: .accessibility
            )
        )
    }
    return RecallQueries(
        database: database,
        searcher: ServiceSearch(database: database, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )
}

@Test func timelineKeepsLongScreensTogetherAcrossTheByteAndRowLimits() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let times = [50, 100, 100.25, 100.5, 100.75, 100.875]
    let queries = try timelineQueries(in: folder, screens: times)
    let page = try queries.timeline(
        QueryParameters(["limit": "4"], now: Date(timeIntervalSince1970: 110))
    )

    let shown = page.entries.map { $0.startedAt.timeIntervalSince1970 }
    #expect(shown == [100.875, 100.75, 100.5, 100.25, 100])
    #expect(page.entries.allSatisfy { $0.truncated == true })
    #expect(page.hasMore)
    let next = try #require(page.nextUntil)
    #expect(next == Date(timeIntervalSince1970: 51))

    let older = try queries.timeline(
        QueryParameters(["limit": "4", "until": next.ISO8601Format()])
    )
    #expect(older.entries.map(\.startedAt) == [Date(timeIntervalSince1970: 50)])
    #expect(!older.hasMore)
    #expect(older.nextUntil == nil)
}

@Test func timelineOrdersTiedSpeechAfterTheScreenAndPointsToTheFirstOmittedScreen() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let queries = try timelineQueries(in: folder, screens: [10, 20, 30.5, 40, 50])
    let tie = Date(timeIntervalSince1970: 50)
    try queries.database.transcripts.insert(
        TranscriptRecord(
            stream: .mic,
            startedAt: tie,
            endedAt: tie.addingTimeInterval(1),
            text: "Hi"
        )
    )
    let page = try queries.timeline(QueryParameters([:], now: tie.addingTimeInterval(10)))

    let clipped =
        String(repeating: "a", count: 500) + "\n…\n" + String(repeating: "a", count: 1_497)
    #expect(page.entries.map(\.kind) == [.screen, .audio, .screen])
    #expect(page.entries.map(\.startedAt) == [tie, tie, Date(timeIntervalSince1970: 40)])
    #expect(page.entries.map(\.text) == [clipped, "Hi", clipped])
    #expect(page.hasMore)
    #expect(page.nextUntil == Date(timeIntervalSince1970: 31))
}
