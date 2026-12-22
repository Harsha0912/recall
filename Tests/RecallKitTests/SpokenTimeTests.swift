import Foundation
import Testing

@testable import RecallKit

private let zone = TimeZone(identifier: "America/Chicago")!

private func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
        from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute)
    )!
}

private let tuesday = date(12, 22, 14, 20)

private func read(_ query: String) -> SpokenTime? {
    SpokenTime(in: query, now: tuesday, zone: zone)
}

private struct Sample: Sendable, CustomTestStringConvertible {
    let query: String
    let since: Date
    let until: Date
    let rest: String
    var testDescription: String { query }

    init(_ query: String, _ since: Date, _ until: Date, _ rest: String) {
        self.query = query
        self.since = since
        self.until = until
        self.rest = rest
    }
}

@Test(arguments: [
    Sample("budget email yesterday afternoon", date(12, 21, 12), date(12, 21, 18), "budget email"),
    Sample("Yesterday’s standup", date(12, 21), date(12, 22), "standup"),
    Sample("last Tuesday invoice", date(12, 15), date(12, 16), "invoice"),
    Sample("Monday morning call", date(12, 21, 5), date(12, 21, 12), "call"),
    Sample("email around 3 yesterday", date(12, 21, 14), date(12, 21, 16), "email"),
    Sample("recipe yesterday evening around 8", date(12, 21, 19), date(12, 21, 21), "recipe"),
    Sample("garden from two days ago", date(12, 20), date(12, 21), "garden"),
    Sample("a couple of days ago recipe", date(12, 20), date(12, 21), "recipe"),
    Sample("a few days ago recipe", date(12, 16), date(12, 21), "recipe"),
    Sample("the day before yesterday lunch", date(12, 20), date(12, 21), "lunch"),
    Sample("what did we decide last month", date(11, 1), date(12, 1), "what did we decide"),
    Sample("last night's movie", date(12, 21, 17), date(12, 22, 6), "movie"),
    Sample("notes from this morning", date(12, 22), date(12, 22, 12), "notes"),
    Sample("dec 5 invoice", date(12, 5), date(12, 6), "invoice"),
    Sample("5th of December invoice", date(12, 5), date(12, 6), "invoice"),
    Sample("trip in November", date(11, 1), date(12, 1), "trip"),
    Sample("lunch on Friday", date(12, 18), date(12, 19), "lunch"),
])
private func aSpokenTimeBecomesARange(sample: Sample) throws {
    let time = try #require(read(sample.query))

    #expect(time.since == sample.since)
    #expect(time.until == sample.until)
    #expect(time.rest == sample.rest)
}

@Test func todayEndsNow() throws {
    let time = try #require(read("songs today"))

    #expect(time.since == date(12, 22))
    #expect(time.until == tuesday)
}

@Test func aBareClockMeansTheLastTimeItWasThatLate() throws {
    let earlier = try #require(read("email around 1"))
    let later = try #require(read("email around 3"))

    #expect(earlier.contains(date(12, 22, 13)))
    #expect(later.contains(date(12, 21, 15)))
}

@Test(arguments: [
    "may I see it", "at 3 people", "version 3.2 release", "budget 2026", "march plan",
    "top 10 songs", "in the morning", "second draft", "3 invoices", "", "the weekly report",
])
func ordinaryWordsAreNotTimes(query: String) {
    #expect(read(query) == nil)
}

@Test(arguments: ["Friday report", "3 PM standup", "dec 5 invoice"])
func aTimeThatCouldBeOnScreenIsMarked(query: String) {
    #expect(read(query)?.couldBeText == true)
}

@Test(arguments: [
    "report on Friday", "standup yesterday", "invoice last Tuesday", "Friday morning",
])
func aTimeSomeoneRemembersIsNotText(query: String) {
    #expect(read(query)?.couldBeText == false)
}

@Test func aQuestionAboutOnlyATimeHasNoSubject() {
    #expect(read("yesterday afternoon")?.hasSubject == false)
    #expect(read("what was that yesterday")?.hasSubject == false)
    #expect(read("budget yesterday")?.hasSubject == true)
}
