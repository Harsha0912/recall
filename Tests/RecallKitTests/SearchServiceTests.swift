import Foundation
import RecallCore
import RecallEmbeddings
import RecallKit
import RecallStorage
import Testing

@Test func fusionRewardsItemsNearTheTopOfBothLists() {
    let fused = RankFusion.fuse([["a", "b", "c"], ["d", "b", "e"]])

    #expect(fused.map(\.key) == ["b", "a", "d", "c", "e"])
    #expect(fused[0].score == 2 / (RankFusion.k + 2))
}

@Test func fusionBreaksTiesByFirstAppearance() {
    let fused = RankFusion.fuse([["keyword-top"], ["meaning-top"]])
    #expect(fused.map(\.key) == ["keyword-top", "meaning-top"])
}

@Test func hybridPutsAnItemFoundByBothSearchesFirst() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("dentist appointment on tuesday")
    try fixture.addMoment("tuesday standup notes")
    try fixture.addMoment("dentist bill paid")
    try await fixture.indexEverything()

    let response = try await fixture.service().search(SearchRequest(query: "dentist tuesday"))

    #expect(response.mode == .hybrid)
    #expect(response.note == nil)
    #expect(response.items.first?.text == "dentist appointment on tuesday")
    #expect(response.items.first?.foundBy == [.keyword, .meaning])
    #expect(response.items.first?.snippet.contains("**dentist**") == true)
    #expect(Set(response.items.map(\.text)).count == response.items.count, "no duplicates")
}

@Test func meaningFindsWhatKeywordMisses() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("the dentist moved my appointment")
    try fixture.addMoment("banana bread recipe")
    try await fixture.indexEverything()

    let keyword = try await fixture.service().search(
        SearchRequest(query: "dentist friday", mode: .keyword)
    )
    let hybrid = try await fixture.service().search(SearchRequest(query: "dentist friday"))

    #expect(keyword.items.isEmpty)
    #expect(hybrid.items.first?.text == "the dentist moved my appointment")
    #expect(hybrid.items.first?.foundBy == [.meaning])
}

@Test func kindAppAndSpeakerFiltersPickTheRightRows() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("launch plan draft", app: "Pages")
    try fixture.addMoment("launch plan email", app: "Mail")
    try fixture.addTranscript("the launch plan is ready", speaker: "me")
    try fixture.addTranscript("launch plan looks good", speaker: "speaker 2")
    try await fixture.indexEverything()
    let service = fixture.service()

    let screen = try await service.search(SearchRequest(query: "launch plan", kind: .screen))
    let audio = try await service.search(SearchRequest(query: "launch plan", kind: .audio))
    let mail = try await service.search(SearchRequest(query: "launch plan", app: "mail"))
    let me = try await service.search(SearchRequest(query: "launch plan", speaker: "ME"))

    #expect(Set(screen.items.map(\.text)) == ["launch plan draft", "launch plan email"])
    #expect(Set(audio.items.map(\.text)) == ["the launch plan is ready", "launch plan looks good"])
    #expect(mail.items.map(\.text) == ["launch plan email"])
    #expect(me.items.map(\.text) == ["the launch plan is ready"])
}

@Test func appAndSpeakerTogetherSearchEachOnItsOwnSide() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("launch plan draft", app: "Pages")
    try fixture.addMoment("launch plan email", app: "Mail")
    try fixture.addTranscript("the launch plan is ready", speaker: "me")
    try fixture.addTranscript("launch plan looks good", speaker: "speaker 2")
    try await fixture.indexEverything()
    let service = fixture.service()

    let both = try await service.search(
        SearchRequest(query: "launch plan", app: "mail", speaker: "ME")
    )
    let screenOnly = try await service.search(
        SearchRequest(query: "launch plan", kind: .screen, speaker: "ME")
    )

    #expect(Set(both.items.map(\.text)) == ["launch plan email", "the launch plan is ready"])
    #expect(Set(screenOnly.items.map(\.text)) == ["launch plan draft", "launch plan email"])
}

@Test func sinceAndUntilApplyToBothSearches() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("invoice from march", minutes: 0)
    try fixture.addMoment("invoice from april", minutes: 60)
    try fixture.addTranscript("invoice talk", minutes: 120)
    try await fixture.indexEverything()
    let halfHour = MeaningFixture.start.addingTimeInterval(30 * 60)

    for mode in SearchMode.allCases {
        let early = try await fixture.service().search(
            SearchRequest(query: "invoice", mode: mode, until: halfHour)
        )
        let late = try await fixture.service().search(
            SearchRequest(query: "invoice", mode: mode, since: halfHour)
        )
        #expect(early.items.map(\.text) == ["invoice from march"], "\(mode)")
        #expect(Set(late.items.map(\.text)) == ["invoice from april", "invoice talk"], "\(mode)")
    }
}

@Test func withoutAModelHybridFallsBackToKeywordWithANote() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("budget review")
    let service = fixture.service(useFake: false)

    let response = try await service.search(SearchRequest(query: "budget"))

    #expect(response.mode == .keyword)
    #expect(response.note == "Keyword search only. No model in tests.")
    #expect(response.items.map(\.text) == ["budget review"])
    await #expect(throws: SearchError.meaningUnavailable("No model in tests.")) {
        try await service.search(SearchRequest(query: "budget", mode: .meaning))
    }
}

@Test func anEmptyIndexSaysSo() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("budget review")

    let response = try await fixture.service().search(SearchRequest(query: "budget"))

    #expect(response.items.map(\.text) == ["budget review"])
    #expect(response.note?.contains("recall index run") == true)
}

@Test func limitCapsTheFusedList() async throws {
    let fixture = try MeaningFixture()
    for number in 1...10 {
        try fixture.addMoment(
            "report number \(number)",
            title: "Report \(number)",
            minutes: Double(number)
        )
    }
    try await fixture.indexEverything()

    let response = try await fixture.service().search(SearchRequest(query: "report", limit: 3))

    #expect(response.items.count == 3)
}

@Test func nearDuplicateScreenTextIsShownOnce() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("quarterly report for the board", title: "Reports", minutes: 1)
    try fixture.addMoment("quarterly report for the board", app: "Mail", title: "Inbox")
    try fixture.addMoment("report on the dentist visit", title: "Notes", minutes: 2)

    let response = try await fixture.service(useFake: false).search(
        SearchRequest(query: "report", mode: .keyword)
    )

    #expect(response.items.count == 2)
    #expect(response.items.map(\.similar).reduce(0, +) == 1)
    #expect(SearchItemFormatter.text(response).contains("+ 1 similar screen match"))
    let json = try SearchItemFormatter.json(response)
    let rows = try #require(
        try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
    )
    #expect(rows.compactMap { $0["similar"] as? Int }.sorted() == [0, 1])
}

@Test func formatterShowsKindTimeAndSource() async throws {
    let fixture = try MeaningFixture()
    try fixture.addMoment("budget review", app: "Numbers", title: "Q3")
    try fixture.addTranscript("the budget is fine", speaker: "me")
    try await fixture.indexEverything()
    let response = try await fixture.service().search(SearchRequest(query: "budget"))
    let utc = try #require(TimeZone(identifier: "UTC"))

    let text = SearchItemFormatter.text(response, timeZone: utc)
    let json = try SearchItemFormatter.json(response)

    #expect(text.contains("2027-01-15 08:00:00  screen  Numbers  |  Q3"))
    #expect(text.contains("2027-01-15 08:00:00  audio   me (mic)"))
    #expect(json.contains("\"kind\" : \"audio\""))
    #expect(json.contains("\"foundBy\" : ["))
    #expect(SearchItemFormatter.text(SearchResponse(items: [], mode: .keyword)) == "No matches.")
}
