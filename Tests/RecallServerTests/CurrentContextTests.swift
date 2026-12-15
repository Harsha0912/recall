import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

private func at(_ hour: Int, _ minute: Int) -> Date {
    Date(timeIntervalSince1970: 1_764_288_000 + Double(hour * 3_600 + minute * 60))
}

private func header(_ minutes: Int) -> String {
    "Last \(minutes) minutes of windows and pages opened and searches made, newest first, "
        + "times in \(utc.identifier), no screen text:"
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

@Test func currentContextListsThePullRequestsAndTicketsOpenRecently() {
    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        handles: [
            Handle(name: "PR acme/app#347", lastSeen: at(9, 40)),
            Handle(name: "ENG-123", lastSeen: at(9, 5)),
        ],
        timeZone: utc
    )

    #expect(
        note.hasPrefix("Open in the last 4 hours: PR acme/app#347 (09:40), ENG-123 (09:05)\n")
    )
}

@Test func currentContextNamesTheLastThreeWorkSessionsNewestFirst() {
    let sessions = (0..<4).map { index in
        WorkSession(
            start: at(6 + index, 0),
            end: at(6 + index, 45),
            momentIDs: [],
            name: "topic \(index)"
        )
    }
    let visit = WindowVisit(
        app: "Xcode",
        windowTitle: "Main.swift",
        url: nil,
        firstSeen: at(9, 50),
        lastSeen: at(9, 55)
    )

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [visit],
        searches: [],
        sessions: sessions,
        timeZone: utc
    )

    #expect(
        note == """
            Work sessions in the last 4 hours, newest first, times in \(utc.identifier):
            09:00 to 09:45: topic 3
            08:00 to 08:45: topic 2
            07:00 to 07:45: topic 1
            \(header(30))
            09:55 Xcode: Main.swift
            """
    )
}

@Test func currentContextPutsResearchingBetweenSessionsAndRecentLines() {
    let session = WorkSession(start: at(9, 0), end: at(9, 40), momentIDs: [], name: "swift tests")
    let visit = WindowVisit(
        app: "Xcode",
        windowTitle: "Main.swift",
        url: nil,
        firstSeen: at(9, 50),
        lastSeen: at(9, 55)
    )
    let reading = ReadingRanker.rank(
        [
            (query: "swift actors", date: at(9, 10)),
            (query: "swift actor isolation", date: at(8, 0)),
            (query: "kayak paddle", date: at(7, 0)),
        ],
        now: at(10, 0)
    )

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [visit],
        searches: [],
        sessions: [session],
        lastActiveDay: at(0, 0),
        reading: reading,
        timeZone: utc
    )

    #expect(
        note == """
            Work sessions on Fri Nov 28, the last day with activity, newest first, \
            times in \(utc.identifier):
            09:00 to 09:40: swift tests
            Researching in the last 3 days, top topics first:
            - swift actors: 2 searches, last Fri Nov 28
            - kayak paddle: 1 search, last Fri Nov 28
            \(header(30))
            09:55 Xcode: Main.swift
            """
    )
}

@Test func currentContextFallsBackToTheLastActiveDayAndRanksSearches() throws {
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("recall-current-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let queries = RecallQueries(
        database: database,
        searcher: KeywordSearch(database: database),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder,
        mediaFiles: LazyMediaFiles {
            try EncryptedFileStore(
                dataDirectory: folder,
                key: DatabaseKey.random(),
                playbackFolder: folder.appendingPathComponent("playback")
            )
        }
    )
    let now = Date()
    let yesterday = now.addingTimeInterval(-30 * 3_600)
    for minute in 0..<10 {
        try database.moments.insert(
            Moment(
                timestamp: yesterday.addingTimeInterval(Double(minute * 60)),
                appName: "Xcode",
                bundleID: "com.apple.dt.Xcode",
                windowTitle: "ReadingRanker.swift",
                text: "",
                source: .accessibility
            )
        )
    }
    for (offset, address) in [
        (0.0, "https://www.google.com/search?q=swift+actors"),
        (60.0, "https://www.google.com/search?q=swift+actors&start=10"),
        (120.0, "https://duckduckgo.com/?q=kayak+paddle"),
    ] {
        try database.moments.insert(
            Moment(
                timestamp: yesterday.addingTimeInterval(offset),
                appName: "Safari",
                bundleID: "com.apple.Safari",
                windowTitle: "Search",
                url: address,
                text: "",
                source: .accessibility
            )
        )
    }

    let note = try queries.currentContext(minutes: 30, until: now)

    let lines = note.split(separator: "\n").map(String.init)
    #expect(lines.first?.contains("the last day with activity") == true)
    let researching = try #require(lines.firstIndex { $0.hasPrefix("Researching") })
    #expect(lines[researching + 1].hasPrefix("- swift actors: 2 searches"))
    #expect(lines[researching + 2].hasPrefix("- kayak paddle: 1 search"))
    #expect(lines.last == "Nothing was recorded in the last 30 minutes.")
}

@Test func currentContextShowsThePagesReadAfterEachTopic() {
    let reading = ReadingRanker.rank(
        [(query: "swift actors", date: at(9, 10))],
        pages: [
            ReadingPage(
                title: "Actors | Swift docs",
                host: "docs.swift.org",
                visits: [ReadingVisit(openedAt: at(9, 12), dwell: 300)]
            ),
            ReadingPage(
                title: "",
                host: "swift.org",
                visits: [ReadingVisit(openedAt: at(9, 13), dwell: 60)]
            ),
        ],
        now: at(10, 0)
    )

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        reading: reading,
        timeZone: utc
    )

    #expect(
        note == """
            Researching in the last 3 days, top topics first:
            - swift actors: 1 search, last Fri Nov 28
              read after: Actors | Swift docs
            Nothing was recorded in the last 30 minutes.
            """
    )
}

@Test func currentContextDropsPagesReadBeforeTopicsOrRecentLines() {
    let longTitle = String(repeating: "explained in depth with examples ", count: 4)
    let topics = ["swift actors", "kayak paddle", "banana bread"]
    let searches = topics.enumerated().map { index, topic in
        (query: topic, date: at(9, index * 10))
    }
    let pages = topics.enumerated().flatMap { index, topic in
        (0..<5).map { number in
            ReadingPage(
                title: "\(topic) \(number) \(longTitle)",
                host: "example.com",
                visits: [
                    ReadingVisit(
                        openedAt: at(9, index * 10 + 1),
                        dwell: Double(60 * (number + 1))
                    )
                ]
            )
        }
    }
    let reading = ReadingRanker.rank(searches, pages: pages, now: at(10, 0))
    #expect(reading.allSatisfy { $0.pages.count == ReadingRanker.pageLimit })
    let visits = (0..<30).map { minute in
        WindowVisit(
            app: "Xcode",
            windowTitle: "File\(minute) with a long window title for padding.swift",
            url: nil,
            firstSeen: at(9, 30),
            lastSeen: at(9, 30 + minute)
        )
    }

    let quiet = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        reading: reading,
        timeZone: utc
    )
    let busy = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        searches: [],
        reading: reading,
        timeZone: utc
    )

    for note in [quiet, busy] {
        let lines = note.split(separator: "\n").map(String.init)
        #expect(note.utf8.count <= RecallQueries.currentByteLimit)
        #expect(lines.filter { $0.hasPrefix("- ") }.count == topics.count)
    }
    #expect(quiet.components(separatedBy: "  read after: ").count == topics.count + 1)
    #expect(busy.components(separatedBy: "  read after: ").count == 2)
    let busyLines = busy.split(separator: "\n").map(String.init)
    if let topic = busyLines.firstIndex(where: { $0.hasPrefix("- ") }) {
        #expect(busyLines[topic + 1].hasPrefix("  read after: "))
    }
    let recentLines = busyLines.filter { $0.hasPrefix("09:") }
    #expect(recentLines.count >= RecallQueries.readingKeptRecentLines)
    #expect(busy.contains("09:59 Xcode: File29 with a long window title"))
    #expect(busy.contains("older entries left out"))
}

private func zoomCall(from start: Date, to end: Date) -> [Moment] {
    [
        Moment(
            timestamp: start,
            appName: "zoom.us",
            bundleID: "us.zoom.xos",
            windowTitle: "Zoom Meeting",
            text: "",
            source: .accessibility,
            updatedAt: end
        )
    ]
}

private func callSpeech(from hour: Int, _ minute: Int) -> [TranscriptRecord] {
    let speakers: [String?] = ["Ana", "Ben", "", nil, "Ana", " "]
    return speakers.enumerated().map { index, speaker in
        TranscriptRecord(
            stream: .system,
            startedAt: at(hour, minute + index * 5),
            endedAt: at(hour, minute + index * 5 + 4),
            speaker: speaker,
            text: "secret plans"
        )
    }
}

@Test func currentContextNamesACallThatEndedHalfAnHourAgo() throws {
    let line = try #require(
        RecallQueries.lastCallLine(
            moments: zoomCall(from: at(9, 0), to: at(9, 30)),
            transcripts: callSpeech(from: 9, 0),
            now: at(10, 0),
            clock: DayRecap.clockFormatter(utc)
        )
    )

    #expect(line == "Last call: Zoom, 09:00 to 09:30, 30 min, 2 speakers")
    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        lastCall: line,
        timeZone: utc
    )
    #expect(note.hasPrefix(line + "\n"))
    #expect(!note.contains("secret plans"))
}

@Test func lastCallCountsSpeakersPerStreamAndSkipsTheCountWithoutLabels() {
    let unlabeled = callSpeech(from: 9, 0).map { line in
        var line = line
        line.speaker = nil
        return line
    }
    let mixed = callSpeech(from: 9, 0).enumerated().map { index, line in
        var line = line
        line.stream = index.isMultiple(of: 2) ? .mic : .system
        line.speaker = "Speaker 2"
        return line
    }

    let quiet = RecallQueries.lastCallLine(
        moments: zoomCall(from: at(9, 0), to: at(9, 30)),
        transcripts: unlabeled,
        now: at(10, 0),
        clock: DayRecap.clockFormatter(utc)
    )
    let both = RecallQueries.lastCallLine(
        moments: zoomCall(from: at(9, 0), to: at(9, 30)),
        transcripts: mixed,
        now: at(10, 0),
        clock: DayRecap.clockFormatter(utc)
    )

    #expect(quiet == "Last call: Zoom, 09:00 to 09:30, 30 min")
    #expect(both == "Last call: Zoom, 09:00 to 09:30, 30 min, 2 speakers")
}

@Test func currentContextLeavesOutACallThatEndedThreeHoursAgo() {
    let line = RecallQueries.lastCallLine(
        moments: zoomCall(from: at(9, 0), to: at(9, 30)),
        transcripts: callSpeech(from: 9, 0),
        now: at(12, 30),
        clock: DayRecap.clockFormatter(utc)
    )

    #expect(line == nil)
}

@Test func currentContextHasNoCallLineWithoutACall() {
    let moments = [
        Moment(
            timestamp: at(9, 0),
            appName: "Xcode",
            bundleID: "com.apple.dt.Xcode",
            windowTitle: "Main.swift",
            text: "",
            source: .accessibility,
            updatedAt: at(9, 30)
        )
    ]
    let line = RecallQueries.lastCallLine(
        moments: moments,
        transcripts: callSpeech(from: 9, 0),
        now: at(10, 0),
        clock: DayRecap.clockFormatter(utc)
    )

    #expect(line == nil)
}

@Test func currentContextStaysUnderTheLimitWithTheCallLine() {
    let line = "Last call: Google Meet, 08:00 to 09:40, 100 min, 12 speakers"
    let visits = (0..<100).map { index in
        WindowVisit(
            app: "Safari",
            windowTitle: "\(String(repeating: "日", count: 30)) \(index)",
            url: nil,
            firstSeen: at(8, 0),
            lastSeen: at(8, index)
        )
    }

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        searches: [],
        lastCall: line,
        timeZone: utc
    )

    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(note.hasPrefix(line + "\n"))
    #expect(note.contains("older entries left out"))
}

@Test func researchingLabelsStayUnderTheirByteLimit() {
    let label = RecallQueries.shortLabel(String(repeating: "😀", count: 80))

    #expect(label.hasSuffix("…"))
    #expect(label.dropLast().utf8.count <= RecallQueries.readingLabelBytes)
    #expect(RecallQueries.shortLabel("swift actors") == "swift actors")
}

@Test func captureWarningSaysWhyRecentWorkMayBeMissing() {
    var status = AppStatus(
        pid: 1,
        version: "1",
        accessibilityTrusted: true,
        state: .recording,
        lastCaptureAt: at(9, 40),
        writtenAt: at(9, 40)
    )
    func warning(stale: Bool = false, now: Date = at(10, 0)) -> String? {
        RecallQueries.captureWarning(status, isStale: stale, now: now, timeZone: utc)
    }

    #expect(warning() == nil)
    #expect(
        warning(stale: true)
            == "Note: Recall.app is not running, so nothing after 09:40 was recorded."
    )
    #expect(
        warning(stale: true, now: at(33, 0))
            == "Note: Recall.app is not running, so nothing after Fri Nov 28 09:40 "
            + "was recorded."
    )
    status.state = .paused
    status.pausedUntil = at(10, 15)
    #expect(
        warning() == "Note: recording is paused until 10:15, so recent work may be missing."
    )
    status.state = .needsPermission
    #expect(warning()?.contains("missing a macOS permission") == true)
    status.state = .error
    #expect(warning()?.contains("capture error") == true)
}

@Test func readingPagesKeepTheTimeOnScreenOfEachOpening() {
    func moment(_ minute: Int, _ title: String, _ url: String?) -> Moment {
        Moment(
            timestamp: at(9, minute),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: title,
            url: url,
            text: "",
            source: .accessibility
        )
    }
    let moments = [
        moment(0, "swift actors - Google Search", "https://www.google.com/search?q=swift+actors"),
        moment(1, "Actors - Safari", "https://docs.swift.org/actors"),
        moment(3, "Main.swift", nil),
        moment(4, "Actors - Safari", "https://docs.swift.org/actors"),
        moment(6, "Untitled", "https://example.com/"),
        moment(7, "Done", nil),
    ]

    let pages = RecallQueries.readingPages(moments)

    #expect(pages.map(\.title) == ["Actors", ""])
    #expect(pages.map(\.host) == ["docs.swift.org", "example.com"])
    #expect(
        pages.first?.visits == [
            ReadingVisit(openedAt: at(9, 1), dwell: 120),
            ReadingVisit(openedAt: at(9, 4), dwell: 120),
        ]
    )
    #expect(pages.last?.visits == [ReadingVisit(openedAt: at(9, 6), dwell: 60)])

    let away = [DateInterval(start: at(9, 4), end: at(9, 5))]
    let awayPages = RecallQueries.readingPages(moments, away: away)

    #expect(awayPages.first?.visits.map(\.dwell) == [120, 60])
}
