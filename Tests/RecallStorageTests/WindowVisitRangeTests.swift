import Foundation
import RecallCore
import Testing

@testable import RecallStorage

@Test func windowVisitsStayInsideTheAskedDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Chicago"))
    func at(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
        try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute)
            )
        )
    }
    let start = try at(28, 0, 0)
    let end = try at(29, 0, 0)
    let database = try TempDatabase().openDatabase()
    var overnight = makeMoment("chat", app: "Claude", title: "Chat")
    overnight.timestamp = try at(27, 23, 55)
    overnight.updatedAt = try at(29, 0, 10)
    try database.moments.insert(overnight)
    var morning = makeMoment("notes", title: "Plan")
    let nine = try at(28, 9, 0)
    let halfPast = try at(28, 9, 30)
    morning.timestamp = nine
    morning.updatedAt = halfPast
    try database.moments.insert(morning)

    let visits = try database.moments.windowVisits(from: start, to: end, limit: 10)

    let claude = try #require(visits.first { $0.app == "Claude" })
    #expect(claude.firstSeen == start)
    #expect(claude.lastSeen == end)
    let notes = try #require(visits.first { $0.app == "Notes" })
    #expect(notes.firstSeen == nine)
    #expect(notes.lastSeen == halfPast)
}
