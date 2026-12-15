import Foundation
import Testing

@testable import RecallServer

@Test func compactSearchKeepsRankDatesMaskedLabelsAndConditions() throws {
    let zone = try #require(TimeZone(secondsFromGMT: 0))
    let screen = SearchResult(
        kind: .screen,
        startedAt: Date(timeIntervalSince1970: 0),
        snippet: "Atlas\nOnly after approval.",
        app: "Browser",
        windowTitle: "Board: #2\u{202E}",
        url: "https://example.test/private?view=hidden"
    )
    let speech = SearchResult(
        kind: .audio,
        startedAt: Date(timeIntervalSince1970: -60),
        snippet: "Do not release yet.",
        speaker: "A"
    )
    let reply = SearchReply(
        mode: .keyword,
        results: [screen, screen, speech, speech, screen, screen],
        note: "Keyword\nonly."
    )
    let result = MCPSearchLines.compact(reply, timeZone: zone)
    #expect(
        result == """
            Rank HHMM #source excerpt. Labels apply only to this reply.
            Thu Jan 1
            #1 screen Browser | Board: #2 (example.test)
            1 0000 #1 Atlas Only after approval.
            2 0000 #1 Atlas Only after approval.
            Wed Dec 31
            #2 audio A
            3 2359 #2 Do not release yet.
            4 2359 #2 Do not release yet.
            Thu Jan 1
            5 0000 #1 Atlas Only after approval.
            6 0000 #1 Atlas Only after approval.
            Note: Keyword only.
            """
    )
}

@Test func compactSearchUsesLinesForUniqueLabelsAndEmptyResults() {
    let hits = (0..<10).map { index in
        SearchResult(
            kind: .screen,
            startedAt: Date(timeIntervalSince1970: 0),
            snippet: "Keep every word.",
            app: "App \(index)"
        )
    }
    for results in [hits, []] {
        let reply = SearchReply(mode: .keyword, results: results, note: "Keyword only.")
        #expect(MCPSearchLines.compact(reply) == MCPSearchLines.text(reply, preview: false))
    }
}

@Test func compactSearchUsesLinesWhenTheLegendWouldIncreaseBytes() throws {
    let zone = try #require(TimeZone(secondsFromGMT: 0))
    let start = Date(timeIntervalSince1970: 0)
    let speech = SearchResult(kind: .audio, startedAt: start, snippet: "OK")
    let screen = SearchResult(kind: .screen, startedAt: start, snippet: "OK")
    let reply = SearchReply(mode: .keyword, results: [speech, speech, speech, speech, screen])
    let lines = MCPSearchLines.text(reply, preview: false, timeZone: zone)
    #expect(MCPSearchLines.compact(reply, timeZone: zone) == lines)
}
