import Foundation
import RecallEmbeddings
import RecallTestSupport
import Testing

@testable import RecallKit

private struct TimedHistory {
    let fixture: MeaningFixture
    let now: Date

    init() throws {
        fixture = try MeaningFixture()
        let day = Calendar.current.startOfDay(for: MeaningFixture.start)
        now = day.addingTimeInterval(14 * 3_600)
    }

    func add(_ text: String, daysAgo: Int, hour: Int) throws {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: now))!
        let time = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
        try fixture.addMoment(
            text,
            title: "Day \(daysAgo) hour \(hour)",
            minutes: time.timeIntervalSince(MeaningFixture.start) / 60
        )
    }

    func search(_ query: String, limit: Int = 20) async throws -> SearchResponse {
        _ = try await fixture.indexer().indexAll(now: { now.addingTimeInterval(86_400) })
        var request = SearchRequest(query: query, limit: limit)
        request.askedAt = now
        return try await fixture.service().search(request)
    }
}

@Test func aTimeNarrowsTheResults() async throws {
    let history = try TimedHistory()
    for days in 1...6 { try history.add("budget review number \(days)", daysAgo: days, hour: 15) }
    try history.add("budget review before breakfast", daysAgo: 1, hour: 7)

    let answer = try await history.search("budget review yesterday afternoon")

    #expect(answer.items.map(\.text) == ["budget review number 1"])
    #expect(answer.note?.hasPrefix("Showing ") == true)
}

@Test func aMemoryThatIsADayOffStillFindsTheWords() async throws {
    let history = try TimedHistory()
    try history.add("passport renewal form", daysAgo: 2, hour: 11)
    try history.add("passport renewal form, an older one", daysAgo: 9, hour: 11)
    try history.add("lunch menu", daysAgo: 1, hour: 12)

    let answer = try await history.search("passport renewal yesterday")

    #expect(answer.items.prefix(2).map(\.text).contains("passport renewal form"))
    #expect(answer.note?.hasPrefix("Nearest to ") == true)
}

@Test func wordsOnScreenThatLookLikeATimeStayFindable() async throws {
    let history = try TimedHistory()
    let weekday = Calendar.current.component(.weekday, from: history.now)
    let name = Calendar(identifier: .gregorian).weekdaySymbols[(weekday + 2) % 7]
    try history.add("the \(name) report is ready", daysAgo: 2, hour: 10)
    try history.add("a report about soup", daysAgo: 3, hour: 10)

    let answer = try await history.search("\(name.lowercased()) report")

    #expect(answer.items.first?.text == "the \(name) report is ready")
}

@Test func onlyATimeShowsWhatHappenedThen() async throws {
    let history = try TimedHistory()
    try history.add("soup recipe", daysAgo: 1, hour: 15)
    try history.add("bike repair", daysAgo: 3, hour: 15)

    let answer = try await history.search("yesterday afternoon")

    #expect(answer.items.map(\.text) == ["soup recipe"])
}

@Test func aTimeWithNothingRecordedFallsBackToTheWords() async throws {
    let history = try TimedHistory()
    try history.add("soup recipe from a friend", daysAgo: 20, hour: 15)

    let answer = try await history.search("tomato soup yesterday")

    #expect(answer.items.map(\.text) == ["soup recipe from a friend"])
    #expect(answer.searchedTime == nil)
}

@Test func aChosenRangeIsNeverReplaced() async throws {
    let history = try TimedHistory()
    try history.add("budget review old", daysAgo: 5, hour: 15)
    try history.add("budget review new", daysAgo: 1, hour: 15)
    try await history.fixture.indexEverything()
    var request = SearchRequest(query: "budget review yesterday")
    request.askedAt = history.now
    request.since = history.now.addingTimeInterval(-6 * 86_400)
    request.until = history.now.addingTimeInterval(-4 * 86_400)

    let answer = try await history.fixture.service().search(request)

    #expect(answer.items.map(\.text) == ["budget review old"])
    #expect(answer.searchedTime == nil)
}
