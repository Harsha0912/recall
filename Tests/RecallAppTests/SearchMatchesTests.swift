import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@testable import RecallApp

private func found(_ query: String, in text: String, phrase: Bool = false) -> [String] {
    var request = SearchRequest(query: query)
    request.phrase = phrase
    return SearchMatches(of: request, in: text).words.map { String(text[$0]) }
}

private func stops(_ query: String, in text: String) -> [String] {
    SearchMatches(of: SearchRequest(query: query), in: text).stops.map {
        String(text[$0.lowerBound...].prefix(16))
    }
}

@Test func matchesFollowTheWordRulesOfKeywordSearch() {
    #expect(
        found("cafe menu", in: "The Café MENU, not cafeteria menus") == ["Café", "MENU", "menus"]
    )
    #expect(found("plan ", in: "plan planning") == ["plan"])
    #expect(found("plan", in: "plan planning replan") == ["plan", "planning"])
    #expect(found("rel* notes ", in: "release notes") == ["release", "notes"])
    #expect(
        found("github.com", in: "github com and github.com/a, github") == [
            "github com", "github.com",
        ]
    )
    #expect(found("the plan", in: "the big plan, the plan", phrase: true) == ["the plan"])
    #expect(found("नमस", in: "नमस्ते") == ["नमस्ते"])
    #expect(found("❤️ love", in: "✌️ peace, love") == ["love"])
    #expect(found("", in: "anything").isEmpty)
    #expect(found("...", in: "a ... b").isEmpty)
}

@Test func jumpsPreferThePassageHoldingTheMostSearchedWords() {
    let gap = Array(repeating: "filler", count: 20).joined(separator: " ")
    let text = "the menu \(gap) deadline alone \(gap) the deadline first \(gap) the deadline second"
    #expect(stops("the deadline", in: text) == ["the deadline fir", "the deadline sec"])
    #expect(stops("missing", in: text).isEmpty)
    #expect(stops("menu", in: text) == ["menu filler fill"])
}

@Test func markedTextKeepsEveryCharacter() {
    let text = "One **two** 👩‍👩‍👧 three\n\nTwo e\u{301}nd"
    let matches = SearchMatches(of: SearchRequest(query: "two"), in: text)
    let view = MatchedText(text: text, matches: matches, current: 0)
    #expect(String(view.marked().characters) == text)
    #expect(matches.words.count == 2)
}

@MainActor @Test func anOpenedResultGroupsItsTextAndVisitsTheMainPartFirst() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let menu = "Inbox\nBudget\nDrafts\nSent\nArchive\nJunk\nTrash\nNew Message\nFlagged"
    try fixture.screen(
        0,
        text: menu + "\nWe agreed the spring budget on Friday so the signs can dry."
    )
    let request = SearchRequest(query: "budget", limit: 40)
    let item = try #require(try await fixture.search.results(request).items.first)
    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context, request: request)
    defer { model.stop() }
    let layout = try #require(model.captured)
    #expect(layout == CapturedText(item.text))
    #expect(model.matches.stops.map { String(item.text[$0]) } == ["budget", "Budget"])
}

@MainActor @Test func matchesStepThroughAndClearWithTheOpenedResult() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    let gap = Array(repeating: "filler", count: 20).joined(separator: " ")
    try fixture.screen(0, text: "budget first \(gap) budget second")
    let request = SearchRequest(query: "budget", limit: 40)
    let item = try #require(try await fixture.search.results(request).items.first)
    let model = MomentDetailModel()
    #expect(!model.showNextMatch())
    await model.load(item: item, context: fixture.context, request: request)
    #expect(model.matches.stops.count == 2)
    #expect(model.match == nil)
    var seen: [Int?] = []
    for _ in 0..<3 {
        #expect(model.showNextMatch())
        seen.append(model.match)
    }
    #expect(seen == [0, 1, 0])
    #expect(model.matchJumps == 3)
    model.stop()
    #expect(model.matches == SearchMatches())
    #expect(!model.showNextMatch())
}

@MainActor @Test func resultsWithoutAKeywordMatchHaveNothingToJumpTo() async throws {
    let fixture = try PanelSearchFixture()
    defer { fixture.clean() }
    try fixture.screen(0, text: "budget review")
    let latest = SearchRequest(query: "", limit: 40)
    let item = try #require(try await fixture.search.results(latest).items.first)
    let model = MomentDetailModel()
    await model.load(item: item, context: fixture.context, request: SearchRequest(query: "budget"))
    #expect(model.canShowDetails)
    #expect(!model.canShowMatch)
    var allowed = true
    var typed = item
    typed.foundBy = [.keyword]
    await model.load(
        item: typed,
        context: fixture.context,
        request: SearchRequest(query: "budget"),
        canAccess: { allowed }
    )
    #expect(model.canShowMatch)
    allowed = false
    #expect(!model.showNextMatch())
    #expect(model.match == nil)
}
