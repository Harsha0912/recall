import Foundation
import Testing

@testable import RecallStorage

@Test func awayStretchesRoundTripAndAreDeletedWithTheirRange() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let end = start.addingTimeInterval(600)
    try database.moments.recordAway(from: start, to: end)

    let stretches = try database.moments.awayStretches(
        from: start.addingTimeInterval(-60),
        to: start.addingTimeInterval(60)
    )

    #expect(stretches == [DateInterval(start: start, end: end)])
    #expect(try database.moments.awayStretches(from: end, to: .distantFuture).isEmpty)
    try database.moments.delete(from: start.addingTimeInterval(-1), to: .distantFuture)
    #expect(try database.moments.awayStretches(from: .distantPast, to: .distantFuture).isEmpty)
}

@Test func deletingARangeKeepsTheTimeAwayOutsideIt() throws {
    let database = try TempDatabase().openDatabase()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    try database.moments.recordAway(from: start, to: start.addingTimeInterval(600))

    try database.moments.delete(
        from: start.addingTimeInterval(200),
        to: start.addingTimeInterval(300)
    )

    #expect(
        try database.moments.awayStretches(from: .distantPast, to: .distantFuture) == [
            DateInterval(start: start, end: start.addingTimeInterval(200)),
            DateInterval(start: start.addingTimeInterval(300), end: start.addingTimeInterval(600)),
        ]
    )
}
