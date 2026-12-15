import Foundation
import RecallCore
import RecallServer
import Testing

@Test func historicalMessagesTitleIsMaskedInActivityAndKeywordSnippets() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    try test.database.moments.insert(
        Moment(
            timestamp: test.now.addingTimeInterval(-60),
            appName: "Messages",
            bundleID: "com.apple.MobileSMS",
            windowTitle: "Garden, (202) 555-0143",
            text: "seedlings arrive tomorrow",
            source: .accessibility
        )
    )
    let expected = "Garden, [REDACTED:phone]"
    let note = try test.queries.recentActivityNote(QueryParameters([:]))
    #expect(note.contains(expected))
    #expect(!note.contains("0143"))
    for word in ["Garden", "555", "seedlings"] {
        let reply = try await test.queries.search(QueryParameters(["q": word]))
        let hit = try #require(reply.results.first)
        #expect(hit.windowTitle == expected)
        #expect(hit.snippet == (word == "seedlings" ? "**seedlings** arrive tomorrow" : expected))
    }
}

@Test func historicalMessagesTitleKeepsItsDwellTimeAndIsMaskedInTimeline() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    let start = try #require(
        Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 12, hour: 10))
    )
    for (index, title) in ["+12025550143", "+12025550144"].enumerated() {
        let seen = start.addingTimeInterval(Double(index) * 120)
        try test.database.moments.insert(
            Moment(
                timestamp: seen,
                appName: "Mensajes",
                bundleID: "com.apple.MobileSMS",
                windowTitle: title,
                text: "meeting",
                source: .accessibility,
                updatedAt: seen.addingTimeInterval(120)
            )
        )
    }
    let range = QueryParameters(["since": "2001-01-12", "until": "2001-01-13"])
    let visits = try test.queries.recentActivity(range).windows
    #expect(visits.count == 1)
    #expect(visits.first?.firstSeen == start)
    #expect(visits.first?.lastSeen == start.addingTimeInterval(240))
    let timeline = try test.queries.timeline(range)
    #expect(timeline.entries.first?.windowTitle == "[REDACTED:phone]")
    let digest = try test.queries.digest(QueryParameters(["date": "2001-01-12"]))
    #expect(digest.markdown.contains("Mensajes: [REDACTED:phone], about 4 min"))
    #expect(!digest.markdown.contains("0143"))
}
