import Foundation
import Testing

@testable import RecallServer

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
    #expect(tokyo.map(\.lines) == [["1", "3"], ["2"], ["4"]])
    #expect(tokyo.first?.start == lateInTokyo.addingTimeInterval(1_800))

    let angeles = DayGrouping.group(hits, timeZone: angelesZone) { _ in "" }
    #expect(angeles.map(\.lines) == [["1", "2", "3"], ["4"]])
}

@Test func groupingStopsAtTheByteBudgetButAlwaysKeepsTheBestHit() throws {
    let utc = try zone("UTC")
    let header = "Tue Dec 15"
    let filler = String(repeating: "x", count: 99)
    let hits: [(date: Date, line: String)] = (0..<40).map { index in
        (date: lateInTokyo.addingTimeInterval(Double(index) * 40_000), line: filler)
    }
    let budget = MCPSearchPreview.budget
    let grouped = DayGrouping.group(hits, timeZone: utc, budget: budget) { _ in header }
    let text = grouped.flatMap { [header] + $0.lines }.joined(separator: "\n")
    #expect(text.utf8.count <= budget)
    #expect(grouped.reduce(0) { $0 + $1.lines.count } < hits.count)

    let unlimited = DayGrouping.group(hits, timeZone: utc) { _ in header }
    #expect(unlimited.reduce(0) { $0 + $1.lines.count } == hits.count)

    let huge: [(date: Date, line: String)] = [
        (date: lateInTokyo, line: String(repeating: "y", count: 4_000)),
        (date: lateInTokyo, line: "next"),
    ]
    let first = DayGrouping.group(huge, timeZone: utc, budget: budget) { _ in header }
    #expect(first.map(\.lines.count) == [1])
}
