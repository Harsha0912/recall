import Foundation
import RecallKit
import Testing

private let lateInTokyo = Date(timeIntervalSince1970: 1_797_345_000)

private func zone(_ name: String) throws -> TimeZone {
    try #require(TimeZone(identifier: name))
}

@Test func groupingSplitsAtLocalMidnightAndKeepsRankOrder() throws {
    let hits: [(date: Date, line: String)] = [
        (date: lateInTokyo.addingTimeInterval(3_600), line: "1"),
        (date: lateInTokyo, line: "2"),
        (date: lateInTokyo.addingTimeInterval(7_200), line: "3"),
        (date: lateInTokyo.addingTimeInterval(-86_400), line: "4"),
    ]
    let tokyoZone = try zone("Asia/Tokyo")
    let angelesZone = try zone("America/Los_Angeles")
    let tokyo = DayGrouping.group(hits, timeZone: tokyoZone) { _ in "" }
    #expect(tokyo.days.map(\.lines) == [["1", "3"], ["2"], ["4"]])
    #expect(tokyo.days.first?.start == lateInTokyo.addingTimeInterval(1_800))
    #expect(tokyo.shown == 4)

    let angeles = DayGrouping.group(hits, timeZone: angelesZone) { _ in "" }
    #expect(angeles.days.map(\.lines) == [["1", "2", "3"], ["4"]])
    #expect(angeles.shown == 4)
}

@Test func groupingStopsAtTheByteBudgetButAlwaysKeepsTheBestHit() throws {
    let utc = try zone("UTC")
    let header = "Tue Dec 15"
    let filler = String(repeating: "x", count: 99)
    let hits: [(date: Date, line: String)] = (0..<40).map { index in
        (date: lateInTokyo.addingTimeInterval(Double(index) * 40_000), line: filler)
    }
    let grouped = DayGrouping.group(hits, timeZone: utc, budget: DayGrouping.budget) { _ in
        header
    }
    let text = grouped.days.flatMap { [header] + $0.lines }.joined(separator: "\n")
    #expect(text.utf8.count <= DayGrouping.budget)
    #expect(grouped.shown < hits.count)
    #expect(grouped.shown == grouped.days.map(\.lines.count).reduce(0, +))

    let huge: [(date: Date, line: String)] = [
        (date: lateInTokyo, line: String(repeating: "y", count: 4_000)),
        (date: lateInTokyo, line: "next"),
    ]
    let first = DayGrouping.group(huge, timeZone: utc, budget: 480) { _ in header }
    #expect(first.shown == 1)
    #expect(first.days.map(\.lines.count) == [1])
}
