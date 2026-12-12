import Foundation
import Testing

@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

private func at(_ hour: Int, _ minute: Int) -> Date {
    Date(timeIntervalSince1970: 1_764_288_000 + Double(hour * 3_600 + minute * 60))
}

private func header(_ minutes: Int) -> String {
    "Last \(minutes) minutes, newest first, times in \(utc.identifier), no screen text:"
}

@Test func currentContextMixesWindowsAndSearchesNewestFirst() {
    let visits = [
        WindowVisit(
            app: "Safari",
            windowTitle: "swift actors - Google Search",
            url: "https://www.google.com/search?q=swift+actors",
            firstSeen: at(10, 0),
            lastSeen: at(10, 5)
        ),
        WindowVisit(
            app: "Xcode",
            windowTitle: "Line one\nline two",
            url: nil,
            firstSeen: at(9, 50),
            lastSeen: at(10, 20)
        ),
    ]
    let searches = [
        WebSearchList.Search(query: "swift actors", site: "www.google.com", searchedAt: at(10, 4)),
        WebSearchList.Search(query: "sendable", site: "github.com", searchedAt: at(10, 12)),
    ]

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        searches: searches,
        timeZone: utc
    )

    #expect(
        note == """
            \(header(30))
            10:20 Xcode: Line one line two
            10:12 searched "sendable" on github.com
            10:04 searched "swift actors" on www.google.com
            """
    )
}

@Test func currentContextDropsTheOldestLinesAndSaysHowManyToStayUnderTheLimit() {
    let title = String(repeating: "日", count: 30)
    let visits = (0..<100).map { index in
        WindowVisit(
            app: "Safari",
            windowTitle: "\(title) \(index)",
            url: nil,
            firstSeen: at(8, 0),
            lastSeen: at(8, index)
        )
    }
    let clock = DayRecap.clockFormatter(utc)
    let newestFirst = visits.reversed().map { visit in
        "\(clock.string(from: visit.lastSeen)) Safari: \(visit.windowTitle)"
    }

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits.shuffled(),
        searches: [],
        timeZone: utc
    )

    let lines = note.split(separator: "\n").map(String.init)
    let shown = lines.count - 2
    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(shown > 1)
    #expect(Array(lines.dropLast()) == [header(30)] + newestFirst.prefix(shown))
    #expect(lines.last?.hasPrefix("\(100 - shown) older entries left out") == true)
    let oneMore = note.utf8.count + 1 + newestFirst[shown].utf8.count
    #expect(oneMore > RecallQueries.currentByteLimit)
}

@Test func currentContextLeavesOutUntitledWindowsAndSearchResultPages() {
    let visits = [
        WindowVisit(
            app: "SecurityAgent",
            windowTitle: "Untitled",
            url: nil,
            firstSeen: at(10, 0),
            lastSeen: at(10, 1)
        ),
        WindowVisit(
            app: "Google Chrome",
            windowTitle: "Untitled - Google Chrome - Anjali",
            url: "https://developer.apple.com/",
            firstSeen: at(10, 0),
            lastSeen: at(10, 1)
        ),
        WindowVisit(
            app: "ChatGPT",
            windowTitle: " (untitled) ",
            url: nil,
            firstSeen: at(10, 0),
            lastSeen: at(10, 2)
        ),
        WindowVisit(
            app: "Chrome",
            windowTitle: "SQLite WAL checkpoint - Google Search",
            url: "https://www.google.com/search?q=sqlite+wal+checkpoint",
            firstSeen: at(10, 0),
            lastSeen: at(10, 3)
        ),
        WindowVisit(
            app: "Chrome",
            windowTitle: "Write-Ahead Logging",
            url: "https://sqlite.org/wal.html",
            firstSeen: at(10, 3),
            lastSeen: at(10, 4)
        ),
    ]
    let searches = [
        WebSearchList.Search(
            query: "sqlite wal checkpoint",
            site: "www.google.com",
            searchedAt: at(10, 3)
        )
    ]

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        searches: searches,
        timeZone: utc
    )

    #expect(
        note == """
            \(header(30))
            10:04 Chrome: Write-Ahead Logging (sqlite.org)
            10:03 searched "sqlite wal checkpoint" on www.google.com
            """
    )
}

@Test func currentContextWithNothingRecordedSaysSo() {
    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        timeZone: utc
    )

    #expect(note == "Nothing was recorded in the last 30 minutes.")
}
