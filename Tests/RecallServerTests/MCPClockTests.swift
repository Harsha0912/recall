import Foundation
import RecallKit
import Testing

@testable import RecallServer
@testable import RecallStorage

@Test func mcpClockDistinguishesUTCRecordsFromLocalDayLabels() throws {
    let zone = try #require(TimeZone(identifier: "America/Chicago"))
    let instant = try #require(QueryParameters.date(from: "2026-03-08T05:55:00Z"))
    let line = TranscriptRecord(stream: .mic, startedAt: instant, endedAt: instant, text: "marker")
    let hit = SearchResult(kind: .audio, startedAt: instant, snippet: "marker", speaker: "Guest")
    let reply = SearchReply(mode: .keyword, results: [hit])
    let transcript = try ServerJSON.encoder.encode(RecordEntry(transcript: line))
    let search = try ServerJSON.encoder.encode(reply)
    for data in [transcript, search] {
        #expect(String(decoding: data, as: UTF8.self).contains("2026-03-08T05:55:00Z"))
    }
    let plain = MCPSearchLines.text(reply, preview: false, timeZone: zone)
    let grouped = MCPSearchLines.text(reply, preview: false, byDay: true, timeZone: zone)
    #expect(plain.contains("Sat Mar 7 23:55"))
    #expect(grouped.contains("Sat Mar 7\n1. 23:55"))
    let repeated = SearchReply(mode: .keyword, results: Array(repeating: hit, count: 10))
    let compact = MCPSearchLines.compact(repeated, timeZone: zone)
    #expect(compact.hasPrefix("Rank HHMM #source"))
    #expect(compact.contains("Sat Mar 7"))
    #expect(compact.contains("1 2355 #1"))
    let guidance = MCPServer.instructions(timeZone: zone)
    #expect(guidance.contains("Search JSON and get_transcript use ISO 8601 in UTC"))
    #expect(guidance.contains("Display times in America/Chicago"))
}

@Test(arguments: [
    ("2026-03-08", "07:55", "01:55 -06:00 to 03:05 -05:00"),
    ("2026-11-01", "06:55", "01:55 -05:00 to 01:05 -06:00"),
])
func mcpClockLabelsBothOffsetsAcrossDST(day: String, time: String, expected: String) throws {
    let zone = try #require(TimeZone(identifier: "America/Chicago"))
    let start = try #require(QueryParameters.date(from: "\(day)T\(time):00Z"))
    let end = start.addingTimeInterval(600)
    let visit = WindowVisit(
        app: "Editor",
        windowTitle: "Draft",
        url: nil,
        firstSeen: start,
        lastSeen: end
    )
    let speech = TranscriptRecord(
        stream: .mic,
        startedAt: start,
        endedAt: end,
        text: "hidden marker"
    )
    let recap = DayRecap.markdown(
        day: day,
        visits: [visit],
        moments: [],
        speech: [speech],
        searches: [],
        timeZone: zone
    )
    #expect(recap.contains("Editor: \(expected)"))
    #expect(recap.contains("\(expected): 1 line"))
    #expect(!recap.contains("hidden marker"))
}
