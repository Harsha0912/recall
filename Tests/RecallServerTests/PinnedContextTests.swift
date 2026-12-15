import Foundation
import RecallCore
import RecallTestSupport
import Testing

@testable import RecallKit
@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

private func at(_ hour: Int, _ minute: Int, daysBack: Int = 0) -> Date {
    let seconds = Double(hour * 3_600 + minute * 60 - daysBack * 86_400)
    return Date(timeIntervalSince1970: 1_764_288_000 + seconds)
}

private let pinHeader = "Pinned in the last 7 days, newest first, times in \(utc.identifier):"

@Test func pinLinesShowTimeAppTitleHostAndNote() {
    let pins = [
        Pin(
            time: at(10, 5),
            app: "Safari",
            title: "Docs - Safari",
            url: "https://example.com/docs",
            note: "read\nlater"
        ),
        Pin(time: at(9, 0, daysBack: 2), app: "Notes", title: "Plan"),
    ]

    #expect(
        RecallQueries.pinLines(pins, now: at(10, 30), timeZone: utc) == [
            "10:05 Safari: Docs (example.com) - read later",
            "Wed Nov 26 Notes: Plan",
        ]
    )
}

@Test func pinLinesMaskACardBeforeCuttingTheNote() {
    let note = String(repeating: "x", count: 45) + " 4111 1111 1111 1111"
    let pins = [Pin(time: at(10, 5), app: "Notes", title: "Plan", note: note)]

    let line = RecallQueries.pinLines(pins, now: at(10, 30), timeZone: utc)[0]

    #expect(!line.contains("4111"))
    #expect(!line.contains("1111"))
}

@Test func currentContextPutsPinsRightAfterTheNowLine() {
    let visit = WindowVisit(
        app: "Xcode",
        windowTitle: "Main.swift",
        url: nil,
        firstSeen: at(10, 0),
        lastSeen: at(10, 29)
    )
    let session = WorkSession(start: at(9, 0), end: at(9, 40), momentIDs: [], name: "swift tests")

    let note = RecallQueries.currentContext(
        minutes: 30,
        visits: [visit],
        searches: [],
        sessions: [session],
        nowLine: "Now: Xcode: Main.swift",
        pinned: ["10:05 Safari: Docs (example.com)", "09:00 Notes: Plan"],
        timeZone: utc
    )

    let lines = note.split(separator: "\n").map(String.init)
    #expect(
        Array(lines.prefix(5)) == [
            "Now: Xcode: Main.swift",
            pinHeader,
            "10:05 Safari: Docs (example.com)",
            "09:00 Notes: Plan",
            "Work sessions in the last 4 hours, newest first, times in \(utc.identifier):",
        ]
    )
}

@Test func currentContextStaysUnderTheLimitWithPinsAndKeepsThem() {
    let long = String(repeating: "😀", count: 100)
    let pins = (0..<3).map { index in
        Pin(
            time: at(10, index),
            app: long,
            title: long,
            url: "https://\(long).example/\(index)",
            note: long
        )
    }
    let pinned = RecallQueries.pinLines(pins, now: at(10, 30), timeZone: utc)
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
        pinned: pinned,
        timeZone: utc
    )

    #expect(pinned.allSatisfy { $0.utf8.count < 300 })
    #expect(note.utf8.count <= RecallQueries.currentByteLimit)
    #expect(
        note.hasPrefix(
            (["Now: Xcode: Main.swift", pinHeader] + pinned).joined(separator: "\n") + "\n"
        )
    )
    #expect(note.contains("more entries left out"))
}

private func pin(
    _ secondsAgo: Double,
    _ app: String,
    _ bundleID: String?,
    _ title: String,
    url: String? = nil
) -> Pin {
    Pin(
        time: Date().addingTimeInterval(-secondsAgo),
        app: app,
        bundleID: bundleID,
        title: title,
        url: url
    )
}

@Test func theClaudeViewLeavesOutHiddenAndOldPins() throws {
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
    let pins = [
        pin(60, "Vault", "com.example.Vault", "Vault keys"),
        pin(120, "Safari", "com.apple.Safari", "Statement", url: "https://www.bank.example/a"),
        pin(180, "Vault", nil, "Saved before bundle IDs"),
        pin(240, "Notes", "com.apple.Notes", "Garden"),
        pin(300, "Notes", "com.apple.Notes", "Seeds"),
        pin(360, "Notes", "com.apple.Notes", "Compost"),
        pin(420, "Notes", "com.apple.Notes", "Fourth shown pin"),
        pin(8 * 86_400, "Notes", "com.apple.Notes", "Last month"),
    ]
    for pin in pins {
        try database.pins.insert(pin)
    }
    let shared = database.hiding(
        ShareFilter(bundleIDs: ["com.example.Vault"], hosts: ["bank.example"])
    )
    let queries = RecallQueries(
        database: shared,
        searcher: ServiceSearch(database: shared, engine: nil),
        control: RecordingControl(dataDirectory: folder),
        dataDirectory: folder
    )

    let note = try queries.currentContext(minutes: 30, until: Date())

    let header = "Pinned in the last 7 days, newest first, times in "
    #expect(note.hasPrefix(header + TimeZone.current.identifier + ":\n"))
    for shown in ["Garden", "Seeds", "Compost"] {
        #expect(note.contains(shown))
    }
    let leftOut = ["Vault", "Statement", "bank.example", "before bundle", "Fourth", "Last month"]
    for left in leftOut {
        #expect(!note.contains(left))
    }
    #expect(try database.pins.newest().count == pins.count)
}
