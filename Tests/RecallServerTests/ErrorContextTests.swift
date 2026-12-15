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

private func moment(_ time: Date, _ app: String, _ text: String, bundleID: String = "") -> Moment {
    Moment(
        timestamp: time,
        appName: app,
        bundleID: bundleID,
        windowTitle: "Window",
        text: text,
        source: .accessibility
    )
}

private let pinHeader = "Pinned in the last 7 days, newest first:"

@Test func lastErrorLineNamesTheNewestErrorOnScreen() {
    let newestFirst = [
        moment(at(10, 20), "Xcode", "Build succeeded"),
        moment(at(10, 15), "Terminal", "$ node app.js\nTypeError: x is undefined\nError: second"),
        moment(at(10, 5), "Safari", "Error: older"),
    ]

    #expect(
        RecallQueries.lastErrorLine(newestFirst, timeZone: utc)
            == "Last error (screen text): 10:15 Terminal: TypeError: x is undefined"
    )
}

@Test func lastErrorLineIsAbsentWithoutAnError() {
    let newestFirst = [moment(at(10, 20), "Xcode", "Build succeeded\nAll tests passed")]

    #expect(RecallQueries.lastErrorLine(newestFirst, timeZone: utc) == nil)
    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        nowLine: "Now: Xcode: Main.swift",
        lastError: RecallQueries.lastErrorLine(newestFirst, timeZone: utc),
        timeZone: utc
    )
    #expect(!note.contains("Last error"))
}

@Test func lastErrorLineMasksACardBeforeCuttingTheError() throws {
    let text = "Error: " + String(repeating: "x", count: 85) + " 4111 1111 1111 1111"
    let newestFirst = [moment(at(10, 15), "Terminal", text)]

    let line = try #require(RecallQueries.lastErrorLine(newestFirst, timeZone: utc))

    #expect(line.hasPrefix("Last error (screen text): 10:15 Terminal: Error: xxx"))
    #expect(!line.contains("4111"))
    #expect(!line.contains("1111"))
}

@Test func currentContextPutsTheErrorRightAfterThePins() {
    let session = WorkSession(start: at(9, 0), end: at(9, 40), momentIDs: [], name: "swift tests")

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        sessions: [session],
        nowLine: "Now: Xcode: Main.swift",
        pinned: ["10:05 Safari: Docs (example.com)"],
        lastError: "Last error (screen text): 10:15 Terminal: TypeError: x is undefined",
        timeZone: utc
    )

    let lines = note.split(separator: "\n").map(String.init)
    #expect(
        Array(lines.prefix(5)) == [
            "Now: Xcode: Main.swift",
            pinHeader,
            "10:05 Safari: Docs (example.com)",
            "Last error (screen text): 10:15 Terminal: TypeError: x is undefined",
            "Work sessions in the last 4 hours, newest first:",
        ]
    )
}

@Test func currentContextStaysUnderTheLimitWithTheErrorLine() throws {
    let long = String(repeating: "😀", count: 100)
    let error = try #require(
        RecallQueries.lastErrorLine(
            [moment(at(10, 15), long, "Error: " + String(repeating: "日", count: 100))],
            timeZone: utc
        )
    )
    let visits = (0..<100).map { index in
        WindowVisit(
            app: "Safari",
            windowTitle: "\(String(repeating: "日", count: 30)) \(index)",
            url: nil,
            firstSeen: at(8, 0),
            lastSeen: at(8, index)
        )
    }
    let onScreen = Dictionary(
        uniqueKeysWithValues: visits.map { visit in
            (DayRecap.WindowKey(app: visit.app, title: visit.windowTitle, url: nil), 600.0)
        }
    )

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: visits,
        onScreen: onScreen,
        searches: [],
        nowLine: "Now: Xcode: Main.swift",
        pinned: ["10:05 Safari: Docs (example.com)"],
        lastError: error,
        timeZone: utc
    )

    #expect(error.utf8.count == 200)
    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(note.contains("\n" + error + "\n"))
    #expect(note.contains("more entries left out"))
}

@Test func currentContextDropsTheErrorBeforeThePins() {
    let pinned = (0..<3).map { "10:0\($0) Notes: " + String(repeating: "x", count: 360) }
    let error = "Last error (screen text): 10:15 Terminal: " + String(repeating: "y", count: 100)

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [],
        searches: [],
        nowLine: "Now: Xcode: Main.swift",
        pinned: pinned,
        lastError: error,
        timeZone: utc
    )

    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(!note.contains("Last error"))
    #expect(
        note.hasPrefix(
            (["Now: Xcode: Main.swift", pinHeader] + pinned).joined(separator: "\n") + "\n"
        )
    )
}

@Test func theClaudeViewLeavesOutErrorsFromHiddenApps() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let now = Date()
    try database.moments.insert(
        moment(
            now.addingTimeInterval(-600),
            "Terminal",
            "TypeError: shown error",
            bundleID: "com.apple.Terminal"
        )
    )
    try database.moments.insert(
        moment(
            now.addingTimeInterval(-60),
            "Vault",
            "Error: hidden error",
            bundleID: "com.example.Vault"
        )
    )
    let shared = database.hiding(ShareFilter(bundleIDs: ["com.example.Vault"]))
    let queries = RecallQueries(
        database: shared,
        searcher: ServiceSearch(database: shared, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )

    let note = try queries.currentContext(minutes: 30, until: now)

    #expect(note.contains("Last error (screen text): "))
    #expect(note.contains(" Terminal: TypeError: shown error"))
    #expect(!note.contains("hidden error"))
    #expect(!note.contains("Vault"))
}
