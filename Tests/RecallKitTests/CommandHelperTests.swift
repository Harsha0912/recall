import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

// MARK: - DataDirectory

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

// MARK: - SinceParser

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
}

@Test func sinceParserReadsDayNamesAndDates() {
    let calendar = utcCalendar
    let now = Date(timeIntervalSince1970: 86_400 * 10 + 3_600)  // day 10, 01:00 UTC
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

// MARK: - SearchResultFormatter

private func hit(url: String?) -> SearchHit {
    SearchHit(
        moment: Moment(
            timestamp: Date(timeIntervalSince1970: 0),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "Docs",
            url: url,
            text: "full text",
            source: .accessibility
        ),
        snippet: "the **budget**\nfor May"
    )
}

@Test func textOutputShowsTimeAppTitleURLAndSnippet() {
    let utc = TimeZone(identifier: "UTC") ?? .current
    let output = SearchResultFormatter.text([hit(url: "https://a.com/x")], timeZone: utc)
    #expect(
        output == """
            1970-01-01 00:00:00  Safari  |  Docs
              https://a.com/x
              the **budget** for May
            """
    )
}

@Test func textOutputSkipsMissingURLAndSaysWhenEmpty() {
    let utc = TimeZone(identifier: "UTC") ?? .current
    #expect(!SearchResultFormatter.text([hit(url: nil)], timeZone: utc).contains("http"))
    #expect(SearchResultFormatter.text([]) == "No matches.")
}

@Test func jsonOutputIsAnEmptyArrayWhenNothingMatches() throws {
    #expect(try SearchResultFormatter.json([]) == "[]")
}

@Test func jsonOutputHasOneObjectPerHit() throws {
    let json = try SearchResultFormatter.json([hit(url: "https://a.com/x")])
    let rows = try #require(
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
    )
    #expect(rows.count == 1)
    #expect(rows.first?["app"] as? String == "Safari")
    #expect(rows.first?["url"] as? String == "https://a.com/x")
    #expect(rows.first?["timestamp"] as? String == "1970-01-01T00:00:00Z")
}

@Test func sinceParserRejectsAmountsWhoseSecondsOverflow() {
    #expect(SinceParser.date(from: String(repeating: "9", count: 308) + "d") == nil)
}
