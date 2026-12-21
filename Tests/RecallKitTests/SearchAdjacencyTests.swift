import Foundation
import RecallCore
import RecallStorage
@testable import RecallKit
import Testing

@Test func adjacentWordsRankBeforeReversedAndSeparatedMatches() async throws {
    let f = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let phrase = "The amber harbor map is on the table"
    let reversed = "harbor amber"
    let separated = "amber old harbor"
    try f.addTranscript(reversed, minutes: 4)
    try f.addTranscript(separated, minutes: 3)
    try f.addTranscript(phrase, minutes: 1)
    try f.addTranscript("amber harbor", minutes: 8)
    let request = SearchRequest(
        query: "Amber harbor",
        until: MeaningFixture.start.addingTimeInterval(300),
        limit: 2
    )
    let result = try await f.service(useFake: false).search(request)
    #expect(result.items.map(\.text) == [phrase, reversed])
    #expect(result.mode == .keyword)
}

@Test func adjacentWordsRespectWholeTokensAndNativePrefixes() async throws {
    let f = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    try f.addMoment("café cartridge", minutes: 4)
    try f.addMoment("car café", minutes: 3)
    let exact = "A CAFÉ, car and bicycle guide"
    try f.addMoment(exact, minutes: 1)
    var request = SearchRequest(query: "cafe car", mode: .keyword)
    request.matchLastWordPrefix = true
    let result = try await f.service().search(request)
    #expect(result.items.map(\.text) == [exact, "café cartridge", "car café"])
}

@Test func adjacentWordsPreserveCorroboratedScreenOverKeywordOnlyAudio() {
    let time = MeaningFixture.start
    let screen = SearchItem.Source.screen(
        Moment(
            timestamp: time,
            appName: "Notes",
            bundleID: "test.notes",
            windowTitle: "Draft",
            text: "harbor amber",
            source: .accessibility
        )
    )
    let audio = ["harbor old amber", "harbor bright amber", "amber harbor"].enumerated().map {
        index,
        text in
        (
            SearchItem.Source.audio(
                TranscriptRecord(
                    id: Int64(index + 1),
                    stream: .system,
                    startedAt: time,
                    endedAt: time.addingTimeInterval(1),
                    text: text
                )
            ), text
        )
    }
    var lists = ResultLists()
    lists.add([(screen, "harbor amber")], foundBy: .keyword, query: "amber harbor")
    lists.add(audio, foundBy: .keyword, query: "amber harbor")
    lists.add([(screen, "harbor amber")], foundBy: .meaning)
    let top = lists.fused(limit: 1)
    #expect(top.first?.source == screen)
    #expect(top.first?.score == 2 / (RankFusion.k + 1))
    let scores = lists.fused(limit: 4).map(\.score)
    #expect(scores == scores.sorted(by: >))
}

@Test func adjacentWordsKeepSameSourceAgreementAndStableTies() {
    let time = MeaningFixture.start
    let hits = ["harbor amber", "amber harbor west", "amber harbor east"].enumerated().map {
        index,
        text in
        (
            SearchItem.Source.audio(
                TranscriptRecord(
                    id: Int64(index + 1),
                    stream: .system,
                    startedAt: time,
                    endedAt: time.addingTimeInterval(1),
                    text: text
                )
            ), text
        )
    }
    var lists = ResultLists()
    lists.add(hits, foundBy: .keyword, query: "amber harbor")
    lists.add([hits[0]], foundBy: .meaning)
    let result = lists.fused(limit: 3)
    #expect(result.map(\.text) == hits.map { $0.1 })
    #expect(result.first?.foundBy == [.keyword, .meaning])
}

@Test func adjacentWordsSkipSyntaxGapsAndIncompleteTokens() throws {
    for query in ["amber harbor*", "amber +harbor", "amber", "\"amber harbor\""] {
        #expect(AdjacentWords(query) == nil)
    }
    let phrase = try #require(AdjacentWords("amber har"))
    #expect(!phrase.matches("**amber** **harbor**"))
    #expect(!phrase.matches("**amber**…**har**"))
    #expect(!phrase.matches("amber\nhar"))
}

@Test func adjacentWordsPreferTheMatchingAnswerLine() throws {
    let text =
        "cafe along the edge of the harbor\nfirst floor\nsecond floor\nCafé Harbor open today"
    let excerpt = try #require(AnswerLines.excerpt(of: text, for: "cafe harbor"))
    #expect(excerpt.contains("Café Harbor"))
    #expect(excerpt.count <= AnswerLines.maxCharacters)
}

@Test(arguments: [false, true], [5.0, 10.0])
func withdrawalKeepsTheLatestRepeatedObservation(prefix: Bool, interval: Double) async throws {
    let f = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let title = "Atlas release"
    let blocked = "Atlas release blocked"
    let approved = "Atlas release approved"
    try f.addMoment(blocked, title: title)
    try f.addMoment(approved, title: title, minutes: interval)
    let latest = try f.addMoment(blocked, title: title, minutes: interval * 2)
    let service = f.service(useFake: false)
    var request = SearchRequest(query: "atlas release", mode: .keyword)
    request.matchLastWordPrefix = prefix
    let items = try await service.search(request).items
    let sameVisit = interval == 5
    #expect(items.map(\.text) == (sameVisit ? [blocked, approved] : [blocked, approved, blocked]))
    #expect(items.first?.similar == (sameVisit ? 1 : 0))
    #expect(items.first?.time == latest.timestamp)
    request.since = MeaningFixture.start.addingTimeInterval(60)
    #expect(try await service.search(request).items.map(\.text) == [blocked, approved])
    request.since = nil
    request.phrase = true
    #expect(try await service.search(request).items.first?.time == latest.timestamp)
}

@Test func repeatedScreenTextOnlyUsesVisibleVersionsOfTheSameWindow() async throws {
    let f = try MeaningFixture()
    defer { try? FileManager.default.removeItem(at: f.folder) }
    let original = "Bridge repair draft"
    let revision = "Bridge repair scheduled for the north approach after the summer festival"
    let title = "Bridge repair"
    try f.addMoment(original, title: title)
    try f.addMoment(revision, title: "Bridge repair updates", minutes: 1)
    let hidden = try f.addMoment(revision, title: title, minutes: 2)
    try f.addMoment(original, title: title, minutes: 3)
    let interval = AppHideInterval(
        bundleID: hidden.bundleID,
        start: hidden.timestamp,
        end: hidden.timestamp.addingTimeInterval(1)
    )
    let shared = f.database.hiding(ShareFilter(intervals: [interval]))
    let service = SearchService(database: shared, engine: nil)
    let items = try await service.search(SearchRequest(query: "bridge repair")).items
    #expect(items.map(\.text) == [original, revision])
    #expect(items.last?.time == MeaningFixture.start.addingTimeInterval(60))
}
