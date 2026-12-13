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
