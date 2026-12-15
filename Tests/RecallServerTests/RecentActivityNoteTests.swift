import Foundation
import Testing

@testable import RecallServer
@testable import RecallStorage

private let utc = TimeZone(identifier: "UTC") ?? .current

@Test func recentActivityIsOneShortLinePerWindow() {
    let visits = [
        WindowVisit(
            app: "Google Chrome",
            windowTitle: "Write-Ahead Logging - Google Chrome",
            url: "https://sqlite.org/wal.html",
            firstSeen: Date(timeIntervalSince1970: 1_764_324_000),
            lastSeen: Date(timeIntervalSince1970: 1_764_325_200)
        ),
        WindowVisit(
            app: "Xcode",
            windowTitle: "Main.swift\nsecond line",
            url: nil,
            firstSeen: Date(timeIntervalSince1970: 1_764_320_400),
            lastSeen: Date(timeIntervalSince1970: 1_764_321_000)
        ),
    ]

    let note = RecallQueries.activityNote(visits, timeZone: utc)

    #expect(
        note == """
            Windows, most recent first, first and last seen, times in \(utc.identifier), \
            no screen text:
            11-28 10:00 to 10:20 Google Chrome: Write-Ahead Logging (sqlite.org)
            11-28 09:00 to 09:10 Xcode: Main.swift second line
            """
    )
    #expect(RecallQueries.activityNote([], timeZone: utc).hasPrefix("No windows"))
}

@Test func recentActivityKeepsTheNewestTemporaryWindowForThreeMinutes() {
    let visits = [
        visit("Loading… - Safari", secondsAgo: 0),
        visit("Sign in", secondsAgo: 10),
        visit("SIGN IN...", secondsAgo: 20),
        visit("loading...", secondsAgo: 180),
        visit("Loading", secondsAgo: 181),
    ]

    let note = RecallQueries.activityNote(visits, timeZone: utc)

    #expect(
        note.split(separator: "\n").dropFirst() == [
            "11-28 10:00 to 10:00 Safari: Loading… (example.org)",
            "11-28 09:59 to 09:59 Safari: Sign in (example.org)",
            "11-28 09:56 to 09:56 Safari: Loading (example.org)",
        ]
    )
}

@Test func recentActivityKeepsDistinctAppsSitesAndSpecificTitles() {
    let visits = [
        visit("Sign in", secondsAgo: 0),
        visit("Sign in", secondsAgo: 1, app: "Chrome"),
        visit("Sign in", secondsAgo: 2, host: "other.example"),
        visit("Sign in to your account", secondsAgo: 3),
        visit("Sign in to your account", secondsAgo: 4),
        visit("Loading data in Swift", secondsAgo: 5),
        visit("Loading data in Swift", secondsAgo: 6),
        visit("Sign in - Safari help", secondsAgo: 7),
    ]

    let note = RecallQueries.activityNote(visits, timeZone: utc)

    #expect(note.split(separator: "\n").count == visits.count + 1)
}

private func visit(
    _ title: String,
    secondsAgo: TimeInterval,
    app: String = "Safari",
    host: String = "example.org"
) -> WindowVisit {
    let seen = Date(timeIntervalSince1970: 1_764_324_000 - secondsAgo)
    return WindowVisit(
        app: app,
        windowTitle: title,
        url: "https://\(host)/\(Int(secondsAgo))",
        firstSeen: seen,
        lastSeen: seen
    )
}
