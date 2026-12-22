import Foundation
import RecallCore
import Testing

@testable import RecallServer

private let utc = TimeZone(identifier: "UTC") ?? .current

private func moment(_ minute: Double, _ app: String, _ text: String, title: String = "") -> Moment {
    Moment(
        timestamp: Date(timeIntervalSince1970: 1_764_324_000 + minute * 60),
        appName: app,
        bundleID: "",
        windowTitle: title,
        text: text,
        source: .accessibility
    )
}

@Test func recentErrorsListEachErrorOnceNewestFirst() {
    let moments = [
        moment(2, "Terminal", "npm ERR! code ENOENT\nnpm ERR! code ENOENT"),
        moment(1, "Xcode", "/Users/sam/App.swift:3:1: error: cannot find 'x' in scope"),
        moment(0, "Terminal", "npm ERR! code ENOENT"),
    ]

    let note = RecallQueries.errorNote(moments, limit: 5, timeZone: utc)

    #expect(
        note.split(separator: "\n").dropFirst().map(String.init) == [
            "10:02 Terminal: npm ERR! code ENOENT",
            "10:01 Xcode: ~/App.swift:3:1: error: cannot find 'x' in scope",
        ]
    )
}

@Test func recentErrorsStopAtTheLimitAndSayWhenThereAreNone() {
    let moments = [
        moment(1, "Safari", "", title: "404 Not Found"),
        moment(0, "Terminal", "ValueError: bad input"),
    ]

    #expect(RecallQueries.errorNote(moments, limit: 1, timeZone: utc).hasSuffix("404 Not Found"))
    #expect(
        RecallQueries.errorNote([moment(0, "Notes", "milk")], limit: 5, timeZone: utc)
            == "No error lines were on screen in that time."
    )
}

private func search(
    _ minute: Double,
    _ query: String,
    site: String = "www.google.com"
) -> WebSearchList.Search {
    WebSearchList.Search(
        query: query,
        site: site,
        searchedAt: Date(timeIntervalSince1970: 1_764_324_000 + minute * 60)
    )
}

@Test func recentErrorsShowTheSearchesMadeWithinTenMinutesOfFirstSeeingThem() {
    let moments = [
        moment(30, "Terminal", "npm ERR! code ENOENT"),
        moment(5, "Xcode", "/Users/sam/App.swift:3:1: error: cannot find 'x' in scope"),
        moment(1, "Xcode", "/Users/sam/App.swift:3:1: error: cannot find 'x' in scope"),
    ]
    let searches = [
        search(0, "too early"),
        search(2, "swift cannot find in scope"),
        search(3, "Swift Cannot Find In Scope"),
        search(4, "swift scope rules", site: "duckduckgo.com"),
        search(9, "a third search"),
        search(12, "too late"),
        search(31, "npm enoent"),
    ]

    let note = RecallQueries.errorNote(moments, searches: searches, limit: 5, timeZone: utc)

    #expect(
        note.split(separator: "\n").dropFirst().map(String.init) == [
            "10:30 Terminal: npm ERR! code ENOENT",
            "  then searched \"npm enoent\" on www.google.com",
            "10:05 Xcode: ~/App.swift:3:1: error: cannot find 'x' in scope",
            "  then searched \"swift cannot find in scope\" on www.google.com",
            "  then searched \"swift scope rules\" on duckduckgo.com",
        ]
    )
}

@Test func recentErrorsWithoutLaterSearchesHaveNoSearchLines() {
    let moments = [moment(20, "Terminal", "ValueError: bad input")]

    let note = RecallQueries.errorNote(
        moments,
        searches: [search(10, "before the error")],
        limit: 5,
        timeZone: utc
    )

    #expect(note.split(separator: "\n").count == 2)
}

@Test func recentErrorsNameThePageReadLongestAfterTheError() {
    func page(_ minute: Double, _ title: String, _ url: String) -> Moment {
        var page = moment(minute, "Safari", "", title: title)
        page.url = url
        return page
    }
    let moments = [
        moment(6, "Terminal", "Build succeeded"),
        page(2, "Actor reentrancy - Stack Overflow", "https://stackoverflow.com/q/1"),
        page(1, "swift actors - Google Search", "https://www.google.com/search?q=swift+actors"),
        moment(0, "Xcode", "/Users/sam/App.swift:3:1: error: actor-isolated property"),
    ]

    let lines = RecallQueries.errorNote(moments, limit: 5, timeZone: utc)
        .split(separator: "\n").dropFirst().map(String.init)

    #expect(
        lines == [
            "10:00 Xcode: ~/App.swift:3:1: error: actor-isolated property",
            "  then read \"Actor reentrancy - Stack Overflow\" (stackoverflow.com) "
                + "for about 4 min",
        ]
    )
    #expect(
        !RecallQueries.errorNote(Array(moments.dropFirst(2)), limit: 5, timeZone: utc)
            .contains("then read")
    )
    let missing = [moment(3, "Notes", "x"), page(0, "404 Not Found", "https://a.example/x")]
    #expect(!RecallQueries.errorNote(missing, limit: 5, timeZone: utc).contains("then read"))
}

@Test func recentErrorsScanAnUnchangedWindowWithoutErrorsOnce() {
    let code = String(repeating: "let mirror: Mirror\n", count: 100)
    let moments = (0..<50).reversed().map { moment(Double($0), "Editor", code, title: "Code") }
    var scans = 0

    let note = RecallQueries.errorNote(moments, limit: 5, timeZone: utc) { text, title in
        scans += 1
        return ErrorLineDetector.errors(in: text, title: title)
    }

    #expect(scans == 1)
    #expect(note == "No error lines were on screen in that time.")
}

@Test func recentErrorsScanAWindowAgainOnlyWhenItsTextChanges() {
    let chat = String(repeating: "a long chat line\n", count: 1_000) + "TypeError: x is undefined"
    let edited = chat + "\nReferenceError: y is not defined"
    let moments =
        [moment(55, "Slack", edited, title: "Chat")]
        + (1...50).reversed().map { moment(Double($0), "Slack", chat, title: "Chat") }
        + [moment(0, "Terminal", "npm ERR! code ENOENT")]
    var scans = 0

    let note = RecallQueries.errorNote(moments, limit: 5, timeZone: utc) { text, title in
        scans += 1
        return ErrorLineDetector.errors(in: text, title: title)
    }

    #expect(scans == 3)
    #expect(
        note.split(separator: "\n").dropFirst().map(String.init) == [
            "10:55 Slack: TypeError: x is undefined",
            "10:55 Slack: ReferenceError: y is not defined",
            "10:00 Terminal: npm ERR! code ENOENT",
        ]
    )
}
