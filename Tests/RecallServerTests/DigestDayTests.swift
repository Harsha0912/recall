import Foundation
import RecallCore
import Testing

@testable import RecallServer

@Test func digestReadsTodayAndYesterdayAsLocalDays() throws {
    let noon = try #require(
        Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 12))
    )
    #expect(RecallQueries.day(named: "today", now: noon) == "2026-11-28")
    #expect(RecallQueries.day(named: " Yesterday ", now: noon) == "2026-11-27")
    #expect(RecallQueries.day(named: "2026-11-01", now: noon) == "2026-11-01")
    #expect(RecallQueries.day(named: "3d", now: noon) == "3d")
}

@Test func aDigestKeepsAnAppsTimesInsideTheDay() async throws {
    let test = try await TestServer.start()
    defer { test.stop() }
    func time(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        try #require(
            Calendar.current.date(
                from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)
            )
        )
    }
    let stretches = [
        (try time(27, 23, 55), try time(28, 0, 10)),
        (try time(28, 19, 0), try time(29, 0, 20)),
    ]
    for (start, end) in stretches {
        try test.database.moments.insert(
            Moment(
                timestamp: start,
                appName: "Terminal",
                bundleID: "com.apple.Terminal",
                windowTitle: "zsh \(start.timeIntervalSince1970)",
                text: "ls",
                source: .accessibility,
                updatedAt: end
            )
        )
    }

    let digest = try test.queries.digest(QueryParameters(["date": "2026-11-28"]))

    #expect(digest.markdown.contains("- Terminal: 00:00 to 23:59, 2 windows"))
}
