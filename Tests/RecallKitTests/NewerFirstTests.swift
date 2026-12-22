import Foundation
import RecallCore
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private struct NameHistory {
    static let day = 24.0 * 60
    let fixture: MeaningFixture

    init() throws { fixture = try MeaningFixture() }

    var now: Date { MeaningFixture.start }

    func page(_ mentions: [String], title: String, app: String = "Browser", minutesAgo: Double)
        throws
    {
        let filler = (0..<30).map { "\(title) paragraph \($0) about sheds and hedges" }
        try fixture.addMoment(
            (mentions + filler).joined(separator: "\n"),
            app: app,
            title: title,
            minutes: -minutesAgo
        )
    }

    func ordinaryWeeks() throws {
        for number in (0..<130).reversed() {
            try fixture.addMoment(
                (["Ottilie: note \(number)"] + (0..<12).map { "line \($0) about the fence" })
                    .joined(separator: "\n"),
                app: "Chat",
                title: "Group \(number)",
                minutes: -(2 + Double(number) / 6) * Self.day
            )
        }
        for (number, line) in ["Ottilie.", "Ottilie?", "Yes Ottilie.", "Ottilie solution."]
            .enumerated()
        {
            try fixture.addTranscript(line, minutes: -(4 + Double(number) / 10) * Self.day)
        }
    }

    func pagesFromJustNow() throws {
        let about = ["About Ottilie", "Write to Ottilie", "Ottilie at work"]
        try page(["Ottilie designs gardens"] + about, title: "Garden studio", minutesAgo: 31)
        try page(["Ottilie on the podcast"] + about, title: "Garden podcast", minutesAgo: 36)
    }

    func search(
        _ query: String,
        strength: Double = NewerFirst.forPeople,
        limit: Int = 40,
        mode: SearchMode = .hybrid,
        in database: RecallDatabase? = nil
    ) async throws -> SearchResponse {
        try await fixture.indexEverything()
        var request = SearchRequest(query: query, mode: mode, limit: limit)
        request.newerFirst = strength
        request.askedAt = now
        return try await SearchService(
            database: database ?? fixture.database,
            engine: fixture.engine
        ).search(request)
    }
}

private func title(_ item: SearchItem) -> String? {
    guard case .screen(let moment) = item.source else { return nil }
    return moment.windowTitle
}

@Test func aNameUsedJustNowComesBeforeTinyOldSpokenLines() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.pagesFromJustNow()

    let answer = try await history.search("ottilie")
    let before = try await history.search("ottilie", strength: 0)
    let tiny = { (item: SearchItem) in title(item) == nil }

    #expect(Set(answer.items.prefix(2).map(title)) == ["Garden studio", "Garden podcast"])
    #expect(!answer.items.prefix(5).contains(where: tiny))
    #expect(before.items.prefix(5).contains(where: tiny))
}

@Test func whenOnlyAFewMomentsMatchTheirAgeChangesNothing() async throws {
    let history = try NameHistory()
    try history.page(["Ottilie Ottilie Ottilie"], title: "About her", minutesAgo: 60 * 24 * 20)
    try history.page(["met Ottilie once"], title: "Diary", minutesAgo: 5)

    let answer = try await history.search("ottilie")
    let before = try await history.search("ottilie", strength: 0)

    #expect(answer.items.map(title) == before.items.map(title))
}

@Test func anOlderPageAboutTheNameIsStillOnTheFirstScreen() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.fixture.addMoment(
        "Ottilie Ottilie",
        app: "Browser",
        title: "About Ottilie",
        minutes: -21 * NameHistory.day
    )

    let answer = try await history.search("ottilie")

    #expect(answer.items.prefix(10).contains { title($0) == "About Ottilie" })
}

@Test func aSpokenLineThatSaysSomethingBeatsATinyOne() async throws {
    let history = try NameHistory()
    try history.fixture.addTranscript("Ottilie.", minutes: -100)
    try history.fixture.addTranscript(
        "Ottilie moved the fence before the rain",
        minutes: -110
    )

    let answer = try await history.search("ottilie")

    #expect(answer.items.map(\.text).first == "Ottilie moved the fence before the rain")
    #expect(answer.items.count == 2)
}

@Test func moreWordsMakeAgeMatterLess() {
    func gain(_ query: String) -> Double {
        let newer = NewerFirst(
            query: query,
            matches: 200,
            strength: NewerFirst.forPeople,
            now: MeaningFixture.start
        )
        let moment = Moment(
            timestamp: MeaningFixture.start,
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Page",
            text: query,
            source: .accessibility
        )
        let item = SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [.keyword])
        return newer.score(item, matching: 0)
    }

    #expect(gain("ottilie") > 3 * gain("ottilie fence"))
    #expect(gain("ottilie fence") > 2 * gain("ottilie fence rain"))
    #expect(gain("the ottilie") == gain("ottilie"))
}

@Test func thePullFadesOverDaysAndAFutureDateGetsNoMore() {
    let newer = NewerFirst(query: "ottilie", matches: 200, strength: 0.4, now: MeaningFixture.start)
    func gain(daysAgo: Double) -> Double {
        let moment = Moment(
            timestamp: MeaningFixture.start.addingTimeInterval(-daysAgo * 86_400),
            appName: "Notes",
            bundleID: "com.example.notes",
            windowTitle: "Page",
            text: "ottilie",
            source: .accessibility
        )
        return newer.score(
            SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [.keyword]),
            matching: 0
        )
    }

    #expect(gain(daysAgo: 0.04) > gain(daysAgo: 1))
    #expect(gain(daysAgo: 1) > gain(daysAgo: 7))
    #expect(gain(daysAgo: 30) < 0.02)
    #expect(gain(daysAgo: -3) == gain(daysAgo: 0))
}

@Test func nearCopiesOfAPageComeAfterOtherResultsButStay() async throws {
    let history = try NameHistory()
    for minute in 0..<3 {
        try history.page(
            (0..<[9, 5, 2][minute]).map { "Ottilie garden \($0)" },
            title: "Garden studio",
            minutesAgo: 20 + Double(minute) * 90
        )
    }
    try history.page(["a word from Ottilie"], title: "Letters", minutesAgo: 60 * 30)

    let answer = try await history.search("ottilie")

    #expect(answer.items.prefix(2).map(title) == ["Garden studio", "Letters"])
    #expect(answer.items.count(where: { title($0) == "Garden studio" }) == 3)
}

@Test func theNewestMatchesNeverShowAHiddenMoment() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.page(["Ottilie secret"], title: "Private", app: "Vault", minutesAgo: 5)
    let hiding = ShareFilter(bundleIDs: ["com.example.vault"])

    let own = try await history.search("ottilie")
    let shared = try await history.search(
        "ottilie",
        in: history.fixture.database.hiding(hiding)
    )

    #expect(own.items.contains { title($0) == "Private" })
    #expect(!shared.items.contains { title($0) == "Private" })
}

@Test func resultsWithoutEveryWordKeepTheirOrder() async throws {
    let history = try NameHistory()
    for minute in 0..<3 {
        try history.page(
            ["Ottilie designs garden \(minute)"],
            title: "Garden studio",
            minutesAgo: 20 + Double(minute) * 90
        )
    }
    try history.page(["a word from Ottilie"], title: "Letters", minutesAgo: 60 * 30)

    let answer = try await history.search("ottilie designs lighthouses")
    let before = try await history.search("ottilie designs lighthouses", strength: 0)

    #expect(answer.items.allSatisfy { $0.foundBy == [.meaning] })
    #expect(answer.items.map(title) == before.items.map(title))
    #expect(answer.items.prefix(3).allSatisfy { title($0) == "Garden studio" })
}

@Test func theFirstResultsStayPutWhileTheNameIsTyped() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.pagesFromJustNow()
    try await history.fixture.indexEverything()
    var shown: [[String?]] = []

    for typed in ["ott", "otti", "ottil", "ottili", "ottilie"] {
        var request = SearchRequest(query: typed, limit: 40)
        request.matchLastWordPrefix = true
        request.newerFirst = NewerFirst.forPeople
        request.askedAt = history.now
        let answer = try await history.fixture.service().search(request)
        shown.append(answer.items.prefix(2).map(title))
    }

    #expect(shown.allSatisfy { Set($0) == ["Garden studio", "Garden podcast"] })
    #expect(Set(shown).count == 1)
}

@Test func aChosenTimeStillLimitsTheResults() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.page(["Ottilie designs gardens"], title: "Garden studio", minutesAgo: 31)
    try await history.fixture.indexEverything()
    var request = SearchRequest(query: "ottilie", limit: 40)
    request.newerFirst = NewerFirst.forPeople
    request.askedAt = history.now
    request.since = history.now.addingTimeInterval(-10 * 86_400)
    request.until = history.now.addingTimeInterval(-6 * 86_400)

    let answer = try await history.fixture.service().search(request)

    #expect(!answer.items.isEmpty)
    #expect(answer.items.allSatisfy { $0.time >= request.since! && $0.time < request.until! })
}

@Test(arguments: [10, 40]) func aChangedLineWithTheNameKeepsItsPlace(limit: Int) async throws {
    let history = try NameHistory()
    let sidebar = (0..<40).map { "channel \($0)" }
    for (number, said) in ["approved", "rejected"].enumerated() {
        try history.fixture.addMoment(
            (sidebar + ["Ottilie \(said) the budget"]).joined(separator: "\n"),
            app: "Chat",
            title: "Team",
            minutes: -30 - Double(number)
        )
    }
    for number in 0..<80 {
        try history.fixture.addMoment(
            "channel \(number) budget",
            title: "Other \(number)",
            minutes: -100 - Double(number)
        )
    }

    let answer = try await history.search("ottilie", limit: limit)

    #expect(answer.items.prefix(2).allSatisfy { $0.text.contains("Ottilie") })
}

@Test func nearCopiesStayBeforeResultsWithoutTheWord() async throws {
    let history = try NameHistory()
    for minute in 0..<3 {
        try history.page(
            (0..<[9, 5, 2][minute]).map { "Ottilie garden \($0)" },
            title: "Garden studio",
            minutesAgo: 20 + Double(minute) * 90
        )
    }
    for number in 0..<60 { try history.fixture.addMoment("garden \(number)", title: "\(number)") }

    let answer = try await history.search("ottilie", limit: 10)

    #expect(answer.items.prefix(3).allSatisfy { title($0) == "Garden studio" })
}

@Test(arguments: ["ottilie", "the ottilie"])
func aNewLineAboutTheNameKeepsItsPlaceAmongManyOldOnes(query: String) async throws {
    let history = try NameHistory()
    let old = (0..<8).map { "Ottilie: message \($0) about the garden" }
    try history.page(old + old, title: "Team", app: "Chat", minutesAgo: 30)
    try history.page(
        old + ["Ottilie: the budget is rejected"],
        title: "Team",
        app: "Chat",
        minutesAgo: 40
    )
    for number in 0..<30 {
        try history.page(
            ["Ottilie: the note \(number)"],
            title: "Other \(number)",
            minutesAgo: 60 * 24 * Double(3 + number)
        )
    }

    let answer = try await history.search(query, limit: 10)

    #expect(answer.items.contains { $0.text.contains("budget is rejected") })
}

@Test(arguments: [SearchMode.hybrid, .keyword])
func theBestOldMatchSurvivesManyRecentMentions(mode: SearchMode) async throws {
    let history = try NameHistory()
    try history.fixture.addMoment(
        "Ottilie Ottilie",
        app: "Browser",
        title: "Ottilie",
        minutes: -21 * NameHistory.day
    )
    for number in 0..<110 {
        try history.page(
            ["a note that Ottilie sent \(number)"],
            title: "Note \(number)",
            minutesAgo: 60 + Double(number)
        )
    }

    let answer = try await history.search("ottilie", mode: mode)

    #expect(answer.items.prefix(20).contains { title($0) == "Ottilie" })
}

@Test func aWholeSentenceSomeoneSearchesForIsNotTiny() async throws {
    let history = try NameHistory()
    let sentence = "Call the plumber tomorrow."
    try history.fixture.addTranscript(sentence, minutes: -100)
    try history.fixture.addTranscript("call the plumber or not, maybe tomorrow", minutes: -90)

    let answer = try await history.search("call the plumber tomorrow")

    #expect(answer.items.first?.text == sentence)
}

@Test(arguments: [
    ("ottilie", "Ottilie solution.", 0.6, true),
    ("ottilie", "Ottilie moved the fence before the rain", 0.6, false),
    ("ottilie solution", "Ottilie solution.", 0.6, false),
    ("how was the doctor", "How was the doctor?", 0.6, false),
    ("ottilie", "Ottilie solution.", 0, false),
    ("オティリー", "オティリーは昨日の午後に庭の新しい設計図を見せてくれました", 0.6, false),
])
func onlyAnEmptyLineAboutOneWordCountsHalf(
    query: String,
    line: String,
    strength: Double,
    halved: Bool
) {
    let newer = NewerFirst(
        query: query,
        matches: 3,
        strength: strength,
        now: MeaningFixture.start
    )
    let record = TranscriptRecord(
        stream: .mic,
        startedAt: MeaningFixture.start,
        endedAt: MeaningFixture.start.addingTimeInterval(2),
        speaker: "me",
        text: line
    )
    let item = SearchItem(source: .audio(record), snippet: "", score: 0, foundBy: [.keyword])
    let full = 2 / (RankFusion.k + 1)

    #expect(abs(newer.score(item, matching: full) - (halved ? 0.5 : 1)) < 0.0001)
}

@Test func withoutThePullNothingChanges() async throws {
    let history = try NameHistory()
    try history.fixture.addTranscript("Ottilie.", minutes: -100)
    for minute in 0..<3 {
        try history.page(
            (0..<9).map { "Ottilie garden \($0)" } + ["Ottilie visit \(minute)"],
            title: "Garden studio",
            minutesAgo: 20 + Double(minute) * 90
        )
    }
    try history.page(["a word from Ottilie"], title: "Letters", minutesAgo: 60 * 30)

    let answer = try await history.search("ottilie", strength: 0)

    #expect(answer.items.first?.text == "Ottilie.")
    #expect(answer.items.last.map(title) != "Garden studio")
}

@Test func aNewLineSpelledWithAnAccentKeepsItsPlace() async throws {
    let history = try NameHistory()
    let old = (0..<4).map { "Zoë: message \($0)" }
    try history.page(old + old, title: "Zoë", app: "Chat", minutesAgo: 30)
    try history.page(
        old + ["Zoë: the budget is rejected"],
        title: "Zoë",
        app: "Chat",
        minutesAgo: 40
    )
    for number in 0..<20 {
        try history.page(
            ["Zoe: note \(number)"],
            title: "Other \(number)",
            minutesAgo: 60 * 24 * Double(3 + number)
        )
    }

    let answer = try await history.search("zoe", limit: 10)

    #expect(answer.items.contains { $0.text.contains("budget is rejected") })
}

@Test(arguments: [10, 40]) func aBusyChatCannotHideAnotherRecentPage(limit: Int) async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.page(["a word from Ottilie"], title: "Letters", minutesAgo: 60)
    for minute in 0..<45 {
        try history.fixture.addMoment(
            (["Ottilie: hello"] + (0..<12).map { "message \(minute * 12 + $0)" })
                .joined(separator: "\n"),
            app: "Chat",
            title: "Team",
            minutes: -50 + Double(minute)
        )
    }
    let database = history.fixture.database
    let main = try database.moments.search("ottilie", limit: 120)

    let found = try database.moments.bestAndNewest("ottilie", best: 120, newest: limit)

    let all = found.best + found.newest
    #expect(found.best == main)
    #expect(!found.best.contains { $0.moment.windowTitle == "Letters" })
    #expect(found.newest.contains { $0.moment.windowTitle == "Letters" })
    #expect(Set(all.map(\.moment.id)).count == all.count)
    #expect(all.allSatisfy { $0.snippet.contains("**Ottilie**") })
}

@Test func theNewestSpokenLinesAreLookedAtToo() async throws {
    let history = try NameHistory()
    for number in 0..<130 {
        try history.fixture.addTranscript(
            "Ottilie said \(number)",
            minutes: -(3 + Double(number) / 10) * NameHistory.day
        )
    }
    let recent =
        "just now we talked for a long while about the garden, the fence, the rain and "
        + "the drawings that Ottilie promised to bring along with her tomorrow"
    try history.fixture.addTranscript(recent, minutes: -20)

    let answer = try await history.search("ottilie")

    #expect(answer.items.prefix(20).contains { $0.text == recent })
}

@Test(arguments: ["ottilie", "ott*", "ottilie fence", "ot* fe*", "nothing", "", "the \"ottilie"])
func theBestMatchesAreTheSameAsBefore(query: String) throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.pagesFromJustNow()
    let database = history.fixture.database
    let since = history.now.addingTimeInterval(-12 * 86_400)

    for limit in [3, 60, 500] {
        #expect(
            try database.moments.bestAndNewest(query, best: limit, newest: 10).best
                == database.moments.search(query, limit: limit)
        )
        #expect(
            try database.moments.bestAndNewest(
                query,
                best: limit,
                newest: 10,
                app: "chat",
                since: since,
                until: history.now,
                mentioning: ["group 1", "studio"]
            ).best
                == database.moments.search(
                    query,
                    limit: limit,
                    app: "chat",
                    since: since,
                    until: history.now,
                    mentioning: ["group 1", "studio"]
                )
        )
        #expect(
            try database.transcripts.bestAndNewest(query, best: limit, newest: 10, speaker: "ME")
                .best == database.transcripts.search(query, limit: limit, speaker: "ME")
        )
    }
}

private struct Narrowed {
    var app: String?
    var minutesAgo: Double?
    var untilMinutesAgo: Double?
    var words: [String] = []
    var speaker: String?

    func date(_ minutes: Double?, before now: Date) -> Date? {
        minutes.map { now.addingTimeInterval(-$0 * 60) }
    }

    static let each = [
        Narrowed(),
        Narrowed(app: "chat"),
        Narrowed(app: "Recall"),
        Narrowed(minutesAgo: 30),
        Narrowed(untilMinutesAgo: 30),
        Narrowed(words: ["group 1", "team"]),
        Narrowed(speaker: "ME"),
        Narrowed(
            app: "chat",
            minutesAgo: 60 * 24 * 12,
            untilMinutesAgo: 10,
            words: ["group 1", "team"],
            speaker: "ME"
        ),
    ]
}

@Test(
    arguments: [
        ("ottilie", false), ("ott*", false), ("ottilie fence", false), ("ot* fence", false),
        ("zoe", false), ("the \"ottilie", false), ("nothing", false),
        ("ottilie said", true), ("zoe and", true),
    ]
)
func readingInOnePassOrTwoFindsTheSame(query: String, phrase: Bool) throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.pagesFromJustNow()
    try history.page(["Ottilie secret"], title: "Private", app: "Vault", minutesAgo: 5)
    for number in 0..<45 {
        try history.page(
            ["Zo\u{EB} and Ottilie: hello \(number)"],
            title: number % 9 == 0 ? "Letters" : "Team",
            app: "Chat",
            minutesAgo: 50 - Double(number)
        )
        try history.fixture.addTranscript(
            "Ottilie said \(number) about the fence",
            speaker: number % 2 == 0 ? "me" : "speaker 2",
            minutes: -40 + Double(number) / 2
        )
    }
    let whole = history.fixture.database
    try whole.moments.insert(
        Moment(
            timestamp: history.now.addingTimeInterval(-60),
            appName: "Recall",
            bundleID: OwnApp.bundleID,
            windowTitle: "Search",
            text: "Ottilie and the fence in an earlier search",
            source: .accessibility
        )
    )
    let hiding = whole.hiding(ShareFilter(bundleIDs: ["com.example.vault"]))

    for database in [whole, hiding] {
        for (best, newest) in [(3, 2), (20, 10), (120, 40)] {
            for narrowed in Narrowed.each {
                let since = narrowed.date(narrowed.minutesAgo, before: history.now)
                let until = narrowed.date(narrowed.untilMinutesAgo, before: history.now)
                let pages = try [true, false].map { inOnePass in
                    try database.moments.bestAndNewest(
                        query,
                        best: best,
                        newest: newest,
                        app: narrowed.app,
                        since: since,
                        until: until,
                        mentioning: narrowed.words,
                        phrase: phrase,
                        inOnePass: inOnePass
                    )
                }
                let lines = try [true, false].map { inOnePass in
                    try database.transcripts.bestAndNewest(
                        query,
                        best: best,
                        newest: newest,
                        since: since,
                        until: until,
                        speaker: narrowed.speaker,
                        phrase: phrase,
                        inOnePass: inOnePass
                    )
                }

                #expect(pages[0].best == pages[1].best)
                #expect(pages[0].newest == pages[1].newest)
                #expect(lines[0].best == lines[1].best)
                #expect(lines[0].newest == lines[1].newest)
            }
        }
    }
    let found = try whole.moments.bestAndNewest("ottilie", best: 20, newest: 10, inOnePass: false)
    #expect(!found.newest.isEmpty)
    #expect(!found.newest.contains { $0.moment.bundleID == OwnApp.bundleID })
}

@Test(arguments: ["ottilie", "ottilie*"])
func theNewestListLeavesOutAHiddenSite(query: String) async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    for (site, minute) in [("bank.example", 5.0), ("garden.example", 6.0)] {
        try history.fixture.database.moments.insert(
            Moment(
                timestamp: history.now.addingTimeInterval(-minute * 60),
                appName: "Browser",
                bundleID: "com.example.browser",
                windowTitle: site,
                url: "https://\(site)/ottilie",
                text: String(repeating: "a long page about sheds and hedges\n", count: 30)
                    + "a word from Ottilie",
                source: .accessibility
            )
        )
    }
    let shared = history.fixture.database.hiding(ShareFilter(hosts: ["bank.example"]))

    let own = try history.fixture.database.moments.bestAndNewest(query, best: 60, newest: 10)
    let found = try shared.moments.bestAndNewest(query, best: 60, newest: 10)
    let titles = (found.best + found.newest).map(\.moment.windowTitle)

    #expect(own.newest.contains { $0.moment.windowTitle == "bank.example" })
    #expect(titles.contains("garden.example"))
    #expect(!titles.contains("bank.example"))
}

private func match(_ text: String, spoken: Bool = false, daysAgo: Double, score: Double = 0.18)
    -> SearchItem
{
    let time = MeaningFixture.start.addingTimeInterval(-daysAgo * 86_400)
    let source: SearchItem.Source =
        spoken
        ? .audio(
            TranscriptRecord(
                stream: .mic,
                startedAt: time,
                endedAt: time.addingTimeInterval(4),
                speaker: "me",
                text: text
            )
        )
        : .screen(
            Moment(
                timestamp: time,
                appName: "Notes",
                bundleID: "com.example.notes",
                windowTitle: "Page",
                text: text,
                source: .accessibility
            )
        )
    return SearchItem(source: source, snippet: "", score: score, foundBy: [.keyword])
}

private func ordered(
    _ items: [SearchItem],
    query: String = "ottilie fence",
    strength: Double = NewerFirst.forPeople
) -> [String] {
    NewerFirst(query: query, matches: 200, strength: strength, now: MeaningFixture.start)
        .ordered(items).map(\.text)
}

@Test(arguments: [NewerFirst.forPeople, NewerFirst.forApps])
func anOldPageStaysBeforeANewerSpokenLineThatMatchesJustAsWell(strength: Double) {
    let items = [
        match("page", daysAgo: 20),
        match("a line said today", spoken: true, daysAgo: 0.1),
        match("recent page", daysAgo: 0.1, score: 0.175),
    ]

    #expect(
        ordered(items, strength: strength) == ["page", "a line said today", "recent page"]
    )
}

@Test func aTiedPageNeverPassesAPageThatMatchesBetter() {
    let items = [
        match("best page", daysAgo: 1, score: 2.0 / 11),
        match("old page", daysAgo: 20, score: 2.0 / 12),
        match("a line said today", spoken: true, daysAgo: 0.02, score: 2.0 / 12),
    ]

    #expect(ordered(items) == ["a line said today", "best page", "old page"])
}

@Test(arguments: [2.0 / 11, 2.0 / 12])
func aTiedPageNeverPassesALineThatWasAheadOfIt(score: Double) {
    let items = [
        match("a line said yesterday", spoken: true, daysAgo: 1, score: score),
        match("old page", daysAgo: 20, score: 2.0 / 12),
        match("a line said today", spoken: true, daysAgo: 0.02, score: 2.0 / 12),
    ]

    #expect(ordered(items) == ["a line said today", "a line said yesterday", "old page"])
}

private struct FixedRandom: RandomNumberGenerator {
    private var state: UInt64 = 22

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

@Test func keepingTiedPagesFirstOnlyRestoresTheOldOrder() {
    var random = FixedRandom()
    for _ in 0..<200 {
        let items = (0..<30).map { index in
            match(
                "\(index)",
                spoken: Bool.random(using: &random),
                daysAgo: Double.random(in: 0...20, using: &random),
                score: Double(Int.random(in: 0...6, using: &random)) / 40
            )
        }.sorted { $0.score > $1.score }
        let newer = NewerFirst(
            query: "ottilie fence",
            matches: 200,
            strength: NewerFirst.forPeople,
            now: MeaningFixture.start
        )
        let old = items.map(\.text)
        let totals = items.map { newer.score($0, matching: $0.score) }
        let shown = newer.ordered(items).map { old.firstIndex(of: $0.text)! }

        #expect(shown.sorted() == Array(items.indices))
        for (place, first) in shown.enumerated() {
            for second in shown[(place + 1)...] where totals[first] < totals[second] {
                #expect(first < second)
            }
        }
    }
}

@Test func aTiedPageMovesUpOnceTheBetterPageHasItsPlace() {
    let items = [
        match("best page", daysAgo: 0.01, score: 2.0 / 11),
        match("old page", daysAgo: 20, score: 2.0 / 12),
        match("a line said today", spoken: true, daysAgo: 0.02, score: 2.0 / 12),
        match("weaker page", daysAgo: 0.02, score: 2.0 / 13),
    ]

    #expect(
        ordered(items) == ["best page", "old page", "a line said today", "weaker page"]
    )
}

@Test func forOneNameTheNewerSpokenLineComesFirst() {
    let items = [
        match("page", daysAgo: 20),
        match("a line said today", spoken: true, daysAgo: 0.1),
    ]

    #expect(ordered(items, query: "ottilie") == ["a line said today", "page"])
    #expect(ordered(items, query: "the ottilie") == ["a line said today", "page"])
}

@Test func tiedPagesStayInTheirNewOrderBeforeTheLine() {
    let items = [
        match("old page", daysAgo: 20),
        match("newer page", daysAgo: 1),
        match("a line said today", spoken: true, daysAgo: 0.1),
        match("another line", spoken: true, daysAgo: 0.05),
    ]

    #expect(
        ordered(items) == ["newer page", "old page", "another line", "a line said today"]
    )
}

@Test func aSpokenLineThatWasAheadAnywayStaysAhead() {
    let items = [
        match("a line said today", spoken: true, daysAgo: 0.1),
        match("equal page", daysAgo: 20),
        match("weaker page", daysAgo: 20, score: 0.17),
    ]

    #expect(ordered(items) == ["a line said today", "equal page", "weaker page"])
}

@Test func matchesFoundOnlyForBeingNewAreNotTies() {
    let items = [
        match("page", daysAgo: 3, score: 0),
        match("a line said today", spoken: true, daysAgo: 0.1, score: 0),
    ]

    #expect(ordered(items) == ["a line said today", "page"])
}

@Test func searchingANameAndAWordKeepsTheOldPageFirst() async throws {
    let history = try NameHistory()
    try history.ordinaryWeeks()
    try history.fixture.addMoment(
        "Ottilie fence",
        app: "Browser",
        title: "Ottilie fence",
        minutes: -21 * NameHistory.day
    )
    try history.fixture.addTranscript("Ottilie fence Ottilie", minutes: -60)

    let answer = try await history.search("ottilie fence")
    let before = try await history.search("ottilie fence", strength: 0)

    #expect(before.items.first.map(title) == "Ottilie fence")
    #expect(answer.items.first.map(title) == "Ottilie fence")
    #expect(answer.items.prefix(2).map(\.text).last == "Ottilie fence Ottilie")
}

private func placeOfTheOldPage(amongNew line: (Int) -> String) async throws -> Int? {
    let history = try NameHistory()
    for number in 0..<60 {
        try history.page([line(number)], title: "Note \(number)", minutesAgo: 20 + Double(number))
        if number % 2 == 0 {
            try history.fixture.addTranscript(line(number), minutes: -15 - Double(number))
        }
    }
    try history.fixture.addMoment(
        "Ottilie\nOttilie designs gardens",
        app: "Browser",
        title: "About Ottilie",
        minutes: -23 * NameHistory.day
    )
    try await history.fixture.indexEverything()
    var request = SearchRequest(query: "ottilie", limit: 40)
    request.matchLastWordPrefix = true
    request.newerFirst = NewerFirst.forPeople
    request.askedAt = history.now
    return try await history.fixture.service().search(request).items
        .firstIndex { title($0) == "About Ottilie" }
}

@Test(arguments: ["Ottilia", "Cottilier", "Cottilie"])
func anOldPageStaysFirstAmongNewOnesThatAreOnlySimilar(similar: String) async throws {
    let place = try await placeOfTheOldPage { "we met \(similar) about the shed, part \($0)" }

    #expect(place == 0)
}

@Test func anOldPageStaysFirstAmongNewOnesWithALongerWord() async throws {
    let place = try await placeOfTheOldPage { "the Ottilienhof hotel by the lake, room \($0)" }

    #expect(place == 0)
}

@Test func newMomentsWithTheWordItselfMayPassAnOldPageButItStaysInTheList() async throws {
    let place = try await placeOfTheOldPage { "please ask Ottilie about the shed, part \($0)" }

    #expect(try #require(place) < 30)
}

@Test func whileNoResultHasTheWholeWordTheNewestStillCount() {
    let items = [
        match("Ottilienhof last month", daysAgo: 30, score: 2.0 / 11),
        match("Ottilienhof today", daysAgo: 0.1, score: 2.0 / 12),
        match("Ottilie last week", daysAgo: 7, score: 2.0 / 13),
    ]
    func titles(_ query: String, _ items: [SearchItem]) -> [String] {
        NewerFirst(
            query: query,
            matches: 200,
            strength: NewerFirst.forPeople,
            now: MeaningFixture.start,
            lastWordUnfinished: true
        ).ordered(items).map(\.text)
    }

    #expect(titles("ottil", items).first == "Ottilienhof today")
    #expect(
        titles("ottilie", items)
            == ["Ottilienhof last month", "Ottilienhof today", "Ottilie last week"]
    )
    #expect(titles("ottilie", Array(items.prefix(2))).first == "Ottilienhof today")
}

@Test(arguments: [
    ("Ottilie", true), ("met ottilie, then", true), ("Ottilienhof", false), ("cottilie", false),
    ("Ottilie\u{301}n", false), ("OTTILI\u{C9} here", true), ("\u{E9}ottilie", false),
    ("Ottilie_2", true), ("ottilien ottilie", true), ("ottili", false), ("", false),
    ("one\ntwo \u{E9}\nOttili\u{E9}\nthree", true), ("\u{2022}\u{D6}ttilie\u{2026}", true),
    ("caf\u{E9} Ottilienh\u{F6}fe", false),
])
func theWholeWordIsFound(text: String, found: Bool) {
    #expect(TextBytes.hasWord("ottilie", in: text) == found)
}
