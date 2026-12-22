import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test func dataDirectoryFlagBeatsEnvironment() {
    let url = DataDirectory.resolve(flag: "/tmp/a", environment: ["RECALL_DATA_DIR": "/tmp/b"])
    #expect(url.path == "/tmp/a")
}

@Test func dataDirectoryFallsBackToEnvironmentThenHome() {
    #expect(DataDirectory.resolve(environment: ["RECALL_DATA_DIR": "/tmp/b"]).path == "/tmp/b")
    #expect(DataDirectory.resolve(environment: [:]) == RecallConfig.defaultDataDirectory)
}

@Test func dataDirectoryBlankFlagFallsBackToEnvironment() {
    let environment = ["RECALL_DATA_DIR": "/tmp/b"]
    #expect(DataDirectory.resolve(flag: "", environment: environment).path == "/tmp/b")
    #expect(DataDirectory.resolve(flag: "  ", environment: environment).path == "/tmp/b")
    #expect(DataDirectory.resolve(flag: "", environment: [:]) == RecallConfig.defaultDataDirectory)
}

@Test func dataDirectoryExpandsTilde() {
    let url = DataDirectory.resolve(flag: "~/RecallTest", environment: [:])
    #expect(!url.path.contains("~"))
    #expect(url.path.hasSuffix("/RecallTest"))
}

private var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}

@Test func sinceParserReadsRelativeTimes() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(SinceParser.date(from: "30m", now: now) == now.addingTimeInterval(-1_800))
    #expect(SinceParser.date(from: "2h", now: now) == now.addingTimeInterval(-7_200))
    #expect(SinceParser.date(from: "3d", now: now) == now.addingTimeInterval(-259_200))
    #expect(SinceParser.date(from: "3d ago", now: now) == now.addingTimeInterval(-259_200))
}

@Test func sinceParserReadsDayNamesAndDates() {
    let calendar = utcCalendar
    let now = Date(timeIntervalSince1970: 86_400 * 10 + 3_600)
    let midnight = Date(timeIntervalSince1970: 86_400 * 10)

    #expect(SinceParser.date(from: "today", now: now, calendar: calendar) == midnight)
    #expect(
        SinceParser.date(from: "Yesterday", now: now, calendar: calendar)
            == midnight.addingTimeInterval(-86_400)
    )
    #expect(
        SinceParser.date(from: "1970-01-11", now: now, calendar: calendar) == midnight
    )
}

@Test(arguments: [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura])
func sinceParserReadsDatesAsGregorianOnAnyCalendar(identifier: Calendar.Identifier) {
    var calendar = Calendar(identifier: identifier)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    let midnight = Date(timeIntervalSince1970: 86_400 * 10)

    #expect(SinceParser.date(from: "1970-01-11", calendar: calendar) == midnight)
    #expect(SinceParser.date(from: "2026-02-31", calendar: calendar) == nil)
}

@Test func sinceParserReadsAClockTimeAsItsLatestOccurrence() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    let now = Date(timeIntervalSince1970: 864_000 + 10 * 3_600)

    #expect(SinceParser.date(from: "09:15", now: now, calendar: calendar) == now - 2_700)
    #expect(SinceParser.date(from: "9:15", now: now, calendar: calendar) == now - 2_700)
    #expect(SinceParser.date(from: "23:00", now: now, calendar: calendar) == now - 39_600)
    #expect(SinceParser.date(from: "24:00", now: now, calendar: calendar) == nil)
    #expect(SinceParser.date(from: "9:60", now: now, calendar: calendar) == nil)
    #expect(SinceParser.date(from: "915", now: now, calendar: calendar) == nil)
}

@Test func sinceParserRejectsNonsense() {
    #expect(SinceParser.date(from: "soon") == nil)
    #expect(SinceParser.date(from: "5x") == nil)
    #expect(SinceParser.date(from: "-2h") == nil)
}

@Test(arguments: ["infh", "1e400h", "0x10h", "nand", "+2h", "1.2.3h", "h"])
func sinceParserRejectsNumbersThatAreNotPlainDecimals(text: String) {
    #expect(SinceParser.date(from: text) == nil)
}

@Test func sinceParserRejectsAmountsTooBigForADouble() {
    #expect(SinceParser.date(from: String(repeating: "9", count: 400) + "h") == nil)
}

@Test func sinceParserReadsDecimalAmounts() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(SinceParser.date(from: "1.5h", now: now) == now.addingTimeInterval(-5_400))
}

@Test(arguments: ["2026-02-31", "2026-13-01", "2026-00-10", "2026-2-3", "26-11-28", "2026-11-28x"])
func sinceParserRejectsImpossibleDates(text: String) {
    #expect(SinceParser.date(from: text, calendar: utcCalendar) == nil)
}

@Test(arguments: ["+026-11-28", "2026-+1-05", "2026-11-+5", "2026-+1-+5"])
func sinceParserRejectsSignedDateParts(text: String) {
    #expect(SinceParser.date(from: text, calendar: utcCalendar) == nil)
}

@Test func sinceParserAcceptsLeapDay() {
    #expect(SinceParser.date(from: "2028-02-29", calendar: utcCalendar) != nil)
}

private func response(url: String?) -> SearchResponse {
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 0),
        appName: "Safari",
        bundleID: "com.apple.Safari",
        windowTitle: "Docs",
        url: url,
        text: "full text",
        source: .accessibility
    )
    let item = SearchItem(
        source: .screen(moment),
        snippet: "the **budget**\nfor May",
        score: 1,
        foundBy: [.keyword]
    )
    return SearchResponse(items: [item], mode: .keyword)
}

@Test func textOutputShowsTimeAppTitleURLAndSnippet() {
    let utc = TimeZone(identifier: "UTC") ?? .current
    let output = SearchItemFormatter.text(response(url: "https://a.com/x"), timeZone: utc)
    #expect(
        output == """
            1970-01-01 00:00:00  screen  Safari  |  Docs
              https://a.com/x
              the **budget** for May
            """
    )
}

@Test func textOutputSkipsMissingURL() {
    let utc = TimeZone(identifier: "UTC") ?? .current
    #expect(!SearchItemFormatter.text(response(url: nil), timeZone: utc).contains("http"))
}

@Test func jsonOutputIsAnEmptyArrayWhenNothingMatches() throws {
    #expect(try SearchItemFormatter.json(SearchResponse(items: [], mode: .keyword)) == "[]")
}

@Test func jsonOutputHasOneObjectPerHit() throws {
    let json = try SearchItemFormatter.json(response(url: "https://a.com/x"))
    let rows = try #require(
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
    )
    #expect(rows.count == 1)
    #expect(rows.first?["app"] as? String == "Safari")
    #expect(rows.first?["url"] as? String == "https://a.com/x")
    #expect(rows.first?["time"] as? String == "1970-01-01T00:00:00Z")
}

@Test func sinceParserRejectsAmountsWhoseSecondsOverflow() {
    #expect(SinceParser.date(from: String(repeating: "9", count: 308) + "d") == nil)
}

@Test func sinceParserReadsATimeOfDayWithOrWithoutSeconds() {
    let tenAM = Date(timeIntervalSince1970: 86_400 * 10 + 36_000)

    #expect(SinceParser.date(from: "1970-01-11 10:00", calendar: utcCalendar) == tenAM)
    #expect(
        SinceParser.date(from: "1970-01-11 10:00:05", calendar: utcCalendar)
            == tenAM.addingTimeInterval(5)
    )
}

@Test(arguments: [
    "1970-01-11 24:00", "1970-01-11 10:60", "1970-01-11 10:00:60", "1970-01-11 1:00",
    "1970-01-11 10", "1970-01-11  10:00", "1970-01-11 10:00 x", "1970-01-11 +1:00",
])
func sinceParserRejectsImpossibleTimes(text: String) {
    #expect(SinceParser.date(from: text, calendar: utcCalendar) == nil)
}

@Test func aTimePrintedByRecallReadsBackAsTheSameTime() {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = utcCalendar.timeZone
    formatter.dateFormat = SinceParser.displayFormat
    let printed = Date(timeIntervalSince1970: 1_795_000_123)

    let text = formatter.string(from: printed)

    #expect(SinceParser.date(from: text, calendar: utcCalendar) == printed)
}

@Test func aDayWhoseMidnightIsSkippedByDaylightSavingStillReads() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Santiago"))

    let date = try #require(SinceParser.date(from: "2026-09-06", calendar: calendar))

    #expect(calendar.dateComponents([.year, .month, .day], from: date).day == 6)
}

@Test func sinceParserReadsAClockTimeOnANamedDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(
            calendar.date(
                from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute)
            )
        )
    }
    let now = try at(5, 9)
    let firstOfMonth = try at(1, 9)
    let afterClocksChange = try at(9, 9)
    let expected = [
        ("yesterday 10:00", now, try at(4, 10)),
        ("Yesterday 9:05", now, try at(4, 9, 5)),
        ("today 08:30", now, try at(5, 8, 30)),
        ("yesterday 10:00", firstOfMonth, try at(1, 10).addingTimeInterval(-86_400)),
        ("yesterday 03:30", afterClocksChange, try at(8, 3, 30)),
    ]
    func read(_ text: String, now: Date) -> Date? {
        SinceParser.date(from: text, now: now, calendar: calendar)
    }
    for (text, now, date) in expected {
        #expect(read(text, now: now) == date, "\(text)")
    }
    for text in [
        "yesterday 24:00", "yesterday 9:60", "yesterday 10", "yesterday  10:00",
        "yesterday 10:00pm", "yesterday 10:00 ago",
        "tomorrow 10:00", "10:00 yesterday", "yesterday today", "monday 10:00",
    ] {
        #expect(read(text, now: now) == nil, "\(text)")
    }
    #expect(read("yesterday 02:30", now: afterClocksChange) == nil)
}
