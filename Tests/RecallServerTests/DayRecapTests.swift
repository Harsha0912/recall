import Foundation
import Testing

import RecallCore

@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

private func at(_ hour: Int, _ minute: Int) -> Date {
    Date(timeIntervalSince1970: 1_764_288_000 + Double(hour * 3_600 + minute * 60))
}

private func moments(for visits: [WindowVisit]) -> [Moment] {
    visits.map {
        Moment(
            timestamp: $0.firstSeen,
            appName: $0.app,
            bundleID: $0.app,
            windowTitle: $0.windowTitle,
            url: $0.url,
            text: "text",
            source: .accessibility,
            updatedAt: $0.lastSeen
        )
    }
}

@Test func aRecapGroupsAppsAndListsTheLongestWindowsAndSearches() {
    let visits = [
        WindowVisit(
            app: "Xcode",
            windowTitle: "Recall.xcodeproj",
            url: nil,
            firstSeen: at(9, 0),
            lastSeen: at(12, 30)
        ),
        WindowVisit(
            app: "Safari",
            windowTitle: "swift - Stack Overflow",
            url: "https://stackoverflow.com/q/1",
            firstSeen: at(10, 5),
            lastSeen: at(10, 20)
        ),
        WindowVisit(
            app: "Xcode",
            windowTitle: "Line one\nline two",
            url: nil,
            firstSeen: at(14, 0),
            lastSeen: at(14, 10)
        ),
    ]
    let searches = [
        WebSearchList.Search(query: "swift actors", site: "www.google.com", searchedAt: at(10, 4))
    ]

    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: visits,
        moments: moments(for: visits),
        searches: searches,
        timeZone: utc
    )

    #expect(
        markdown == """
            # Recap for 2025-11-28

            Built by rules from apps, windows, speech and searches Recall saw. No model wrote it.

            ## Apps

            - Xcode: 09:00 to 14:10, 2 windows
            - Safari: 10:05 to 10:20, 1 window

            ## Windows, most time on screen

            - Xcode: Recall.xcodeproj, about 210 min
            - Safari: swift - Stack Overflow (stackoverflow.com), about 20 min
            - Xcode: Line one line two, about 10 min

            ## Searches

            - swift actors (www.google.com)
            """
    )
}

@Test func aLongTitleIsCutToOneShortLine() {
    let title = String(repeating: "a", count: 200)
    #expect(DayRecap.oneLine(title).count == DayRecap.titleLimit)
    #expect(DayRecap.oneLine(title).hasSuffix("…"))
    #expect(DayRecap.oneLine("  ") == "(untitled)")
}

@Test func aTitleOfStackedAccentsIsStillCutShort() {
    let title = "a" + String(repeating: "\u{0301}", count: 50_000)
    #expect(DayRecap.oneLine(title).unicodeScalars.count <= DayRecap.titleLimit)
}

@Test func controlAndDirectionCharactersDoNotReachTheRecap() {
    let line = DayRecap.oneLine("Sa\u{1B}[31mfari\tinvoice\u{202E}fdp.exe\u{2066}")
    #expect(line == "Sa [31mfari invoicefdp.exe")
}

@Test func aLongHostIsCutLikeATitle() {
    let host = String(repeating: "h", count: 4_000) + ".com"
    let visit = WindowVisit(
        app: "Safari",
        windowTitle: "Page",
        url: "https://\(host)/",
        firstSeen: at(9, 0),
        lastSeen: at(9, 5)
    )
    let search = WebSearchList.Search(query: "q", site: host, searchedAt: at(9, 0))
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: [visit],
        moments: [],
        searches: [search],
        timeZone: utc
    )
    #expect(markdown.utf8.count < 1_000)
}

@Test func appsWithTheSameTimeAreListedInNameOrder() {
    let visits = (0..<10).reversed().map {
        WindowVisit(
            app: "App\($0)",
            windowTitle: "t",
            url: nil,
            firstSeen: at(9, 0),
            lastSeen: at(9, 0)
        )
    }
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: visits,
        moments: [],
        searches: [],
        timeZone: utc
    )
    let apps = markdown.split(separator: "\n").filter {
        $0.hasPrefix("- App") && $0.hasSuffix("window")
    }
    #expect(apps.map { $0.prefix(6) } == (0..<8).map { "- App\($0)" })
}

@Test func aTabSeenInTheMorningAndEveningDoesNotRankAsEightHours() {
    let tab = WindowVisit(
        app: "Safari",
        windowTitle: "Docs",
        url: "https://docs.example.com/",
        firstSeen: at(9, 0),
        lastSeen: at(17, 0)
    )
    let editor = WindowVisit(
        app: "Xcode",
        windowTitle: "main.swift",
        url: nil,
        firstSeen: at(9, 1),
        lastSeen: at(11, 0)
    )
    let shell = WindowVisit(
        app: "Terminal",
        windowTitle: "zsh",
        url: nil,
        firstSeen: at(12, 0),
        lastSeen: at(12, 30)
    )
    var morning = tab
    morning.lastSeen = at(9, 0)
    var evening = tab
    evening.firstSeen = at(17, 0)
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: [tab, editor, shell],
        moments: moments(for: [morning, editor, shell, evening]),
        searches: [],
        timeZone: utc
    )

    #expect(
        markdown.hasSuffix(
            """
            ## Windows, most time on screen

            - Xcode: main.swift, about 124 min
            - Terminal: zsh, about 35 min
            - Safari: Docs (docs.example.com), about 1 min
            """
        )
    )
}

@Test(arguments: [
    ("Write-Ahead Logging - Google Chrome - Anjali", "Write-Ahead Logging"),
    ("Docs - Google Chrome", "Docs"),
    ("Google Chrome tips - Google Chrome", "Google Chrome tips"),
    ("Google Chrome", "Google Chrome"),
    ("A - B - C", "A - B - C"),
])
func theBrowsersOwnNameIsCutFromTheTitle(title: String, expected: String) {
    #expect(DayRecap.title(title, app: "Google Chrome") == expected)
}

@Test(arguments: [
    (0.0, "under a minute"),
    (29.0, "under a minute"),
    (90.0, "about 2 min"),
    (3_600.0, "about 60 min"),
])
func timeOnScreenIsRoundedToMinutes(seconds: Double, expected: String) {
    #expect(DayRecap.onScreen(seconds) == expected)
}

private func said(
    _ hour: Int,
    _ minute: Int,
    by speaker: String? = nil,
    _ text: String = "hello"
) -> TranscriptRecord {
    TranscriptRecord(
        stream: .mic,
        startedAt: at(hour, minute),
        endedAt: at(hour, minute).addingTimeInterval(20),
        speaker: speaker,
        text: text
    )
}

@Test func speechIsListedAsTimedStretchesWithoutWhatWasSaid() {
    let speech = [
        said(9, 0, by: "Speaker 1", "I'll send the draft tonight"),
        said(9, 5, by: "Speaker 2"),
        said(9, 14, by: "Speaker 1"),
        said(14, 0),
    ]
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: [],
        moments: [],
        speech: speech,
        searches: [],
        timeZone: utc
    )

    #expect(
        markdown == """
            # Recap for 2025-11-28

            Built by rules from apps, windows, speech and searches Recall saw. No model wrote it.

            ## Apps


            ## Windows, most time on screen


            ## Speech

            - 09:00 to 09:05: 2 lines, 2 speaker labels
            - 09:14 to 09:14: 1 line
            - 14:00 to 14:00: 1 line

            Use get_transcript with since and until to read speech by start time.
            """
    )
    #expect(!markdown.contains("draft"))
}

@Test func onlyTheLongestStretchesAreKeptInTimeOrder() {
    let speech = (0..<8).flatMap { stretch in
        (0...stretch).map { said(stretch + 8, $0) }
    }
    let markdown = DayRecap.markdown(
        day: "2025-11-28",
        visits: [],
        moments: [],
        speech: speech,
        searches: [],
        timeZone: utc
    )
    let talks = markdown.split(separator: "\n").filter { $0.hasPrefix("- ") }

    #expect(talks.count == DayRecap.talkLimit + 1)
    #expect(talks.first?.hasPrefix("- 10:00 to") == true)
    #expect(talks.last == "- and 2 more")
}

@Test func aGapOfExactlyFiveMinutesSplitsSpeechAfterTheLatestEnd() {
    var first = said(9, 0)
    first.endedAt = at(9, 2)
    var next = said(9, 7)
    let overlap = said(9, 1)
    #expect(DayRecap.conversations([first, overlap, next]).map(\.count) == [2, 1])

    next.startedAt = next.startedAt.addingTimeInterval(-0.1)
    #expect(DayRecap.conversations([first, overlap, next]).map(\.count) == [3])
}
