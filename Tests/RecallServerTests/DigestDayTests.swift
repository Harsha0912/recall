import Foundation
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
