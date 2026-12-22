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
        for number in 0..<130 {
            try fixture.addMoment(
                "Ottilie: note \(number)\nsee you soon",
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

    func search(
        _ query: String,
        strength: Double = NewerFirst.forPeople,
        limit: Int = 40,
        in database: RecallDatabase? = nil
    ) async throws -> SearchResponse {
        try await fixture.indexEverything()
        var request = SearchRequest(query: query, limit: limit)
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
    try history.page(["Ottilie designs gardens"], title: "Garden studio", minutesAgo: 31)
    try history.page(["Ottilie on the podcast"], title: "Garden podcast", minutesAgo: 36)

    let answer = try await history.search("ottilie")
    let before = try await history.search("ottilie", strength: 0)

    #expect(Set(answer.items.prefix(2).map(title)) == ["Garden studio", "Garden podcast"])
    #expect(!before.items.prefix(5).contains { title($0)?.hasPrefix("Garden") == true })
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
            ["Ottilie designs gardens", "Ottilie visit \(minute)"],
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
    try history.page(["Ottilie designs gardens"], title: "Garden studio", minutesAgo: 31)
    try history.page(["Ottilie on the podcast"], title: "Garden podcast", minutesAgo: 36)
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
