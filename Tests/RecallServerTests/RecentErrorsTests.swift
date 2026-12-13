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
