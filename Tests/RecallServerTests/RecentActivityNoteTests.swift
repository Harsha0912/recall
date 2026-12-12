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
