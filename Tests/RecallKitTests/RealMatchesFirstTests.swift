import Foundation
import RecallCore
import RecallStorage
import RecallTestSupport
import Testing

@testable import RecallKit

private struct History {
    let fixture: MeaningFixture

    init() throws { fixture = try MeaningFixture() }

    func page(_ lines: [String], title: String, app: String = "Browser", minutesAgo: Double) throws
    {
        try fixture.addMoment(
            lines.joined(separator: "\n"),
            app: app,
            title: title,
            minutes: -minutesAgo
        )
    }

    func search(
        _ query: String,
        limit: Int = 40,
        typing: Bool = true,
        mode: SearchMode = .hybrid,
        realMatchesFirst: Bool = true,
        in database: RecallDatabase? = nil,
        narrowed: (inout SearchRequest) -> Void = { _ in }
    ) async throws -> [SearchItem] {
        if mode != .keyword { try await fixture.indexEverything() }
        var request = SearchRequest(query: query, mode: mode, limit: limit)
        request.matchLastWordPrefix = typing
        request.newerFirst = NewerFirst.forPeople
        request.realMatchesFirst = realMatchesFirst
        request.askedAt = MeaningFixture.start
        narrowed(&request)
        return try await SearchService(
            database: database ?? fixture.database,
            engine: fixture.engine
        ).search(request).items
    }
}

private func title(_ item: SearchItem) -> String? {
    guard case .screen(let moment) = item.source else { return nil }
    return moment.windowTitle
}

private let threeWeeks = 60.0 * 24 * 21

private func hotels(_ history: History, count: Int, spoken: Bool = false) throws {
    for number in 0..<count {
        let line = "Ottilienhof Ottilienhof room \(number)"
        if spoken {
            try history.fixture.addTranscript(line, minutes: -10 - Double(number))
        } else {
            try history.page([line], title: "Hotel \(number)", minutesAgo: 10 + Double(number))
        }
    }
}

private let diary =
    (0..<60).map { "a long page about sheds and hedges, part \($0)" } + ["Ottilie called"]

@Test(arguments: [10, 40])
func aPageWithTheWordItselfIsFoundBehindTooManyLongerWords(limit: Int) async throws {
    let history = try History()
    try history.page(diary, title: "Diary", minutesAgo: threeWeeks)
    try hotels(history, count: limit * 4)

    let found = try await history.search("ottilie", limit: limit, mode: .keyword)
    let before = try await history.search(
        "ottilie",
        limit: limit,
        mode: .keyword,
        realMatchesFirst: false
    )

    #expect(found.first.map(title) == "Diary")
    #expect(found.count == limit)
    #expect(found.dropFirst().allSatisfy { title($0)?.hasPrefix("Hotel") == true })
    #expect(!before.contains { title($0) == "Diary" })
}

@Test(arguments: [(63, ["Short", "Report"]), (64, ["Report", "Short"])])
func theLastWordOnlyLeadsWhenItIsLookedUp(others: Int, expected: [String]) async throws {
    let history = try History()
    let words = (0..<others).map { "planword\($0 + 10)" }
    try history.page([words.joined(separator: " "), "thxes"], title: "Report", minutesAgo: 10)
    try history.page(diary + [words.joined(separator: " "), "thx"], title: "Short", minutesAgo: 20)

    let query = (words + ["thx"]).joined(separator: " ")
    let found = try await history.search(query, mode: .keyword)

    #expect(found.compactMap(title) == expected)
}

@Test func aSpokenLineWithTheWordItselfIsFoundBehindTooManyLongerWords() async throws {
    let history = try History()
    let line = "we should really call Ottilie about the garden and the fence before next week"
    try history.fixture.addTranscript(line, minutes: -threeWeeks)
    try hotels(history, count: 80, spoken: true)

    let found = try await history.search("ottilie", limit: 10, mode: .keyword)
    let before = try await history.search(
        "ottilie",
        limit: 10,
        mode: .keyword,
        realMatchesFirst: false
    )

    #expect(found.first?.text == line)
    #expect(!before.contains { $0.text == line })
}

@Test func lookingForTheWordItselfKeepsTheFilters() async throws {
    let history = try History()
    try history.page(diary, title: "Diary", minutesAgo: threeWeeks)
    try history.page(diary + ["again"], title: "Vault diary", app: "Vault", minutesAgo: 900)
    try hotels(history, count: 80)
    let day = MeaningFixture.start.addingTimeInterval(-86_400)

    let recent = try await history.search("ottilie", limit: 10, mode: .keyword) { $0.since = day }
    let old = try await history.search("ottilie", limit: 10, mode: .keyword) { $0.until = day }
    let app = try await history.search("ottilie", limit: 10, mode: .keyword) { $0.app = "Browser" }
    let hidden = try await history.search(
        "ottilie",
        limit: 10,
        mode: .keyword,
        in: history.fixture.database.hiding(ShareFilter(bundleIDs: ["com.example.vault"]))
    )

    #expect(recent.first.map(title) == "Vault diary")
    #expect(!recent.contains { title($0) == "Diary" })
    #expect(old.map(title) == ["Diary"])
    #expect(app.first.map(title) == "Diary")
    #expect(!app.contains { title($0) == "Vault diary" })
    #expect(hidden.first.map(title) == "Diary")
    #expect(!hidden.contains { title($0) == "Vault diary" })
}

@Test func lookingForTheSpokenWordItselfKeepsTheSpeakerAndTheEnd() async throws {
    let history = try History()
    let mine = "I should call Ottilie about the garden and the fence before next week"
    let theirs = "you should call Ottilie about the shed and the hedge before next month"
    let later = "I did call Ottilie about the garden and the fence a moment ago"
    try history.fixture.addTranscript(mine, minutes: -threeWeeks)
    try history.fixture.addTranscript(theirs, speaker: "you", minutes: -threeWeeks - 60)
    try history.fixture.addTranscript(later, minutes: -1)
    try hotels(history, count: 80, spoken: true)

    let found = try await history.search("ottilie", limit: 10, mode: .keyword) {
        $0.speaker = "me"
        $0.until = MeaningFixture.start.addingTimeInterval(-300)
    }

    #expect(found.first?.text == mine)
    #expect(!found.contains { $0.text == theirs || $0.text == later })
}

@Test func whileTheWordIsUnfinishedLongerWordsStillCome() async throws {
    let history = try History()
    for number in 0..<20 {
        try history.page(
            ["the Ottilienhof hotel, room \(number)"],
            title: "Hotel \(number)",
            minutesAgo: 10 + Double(number)
        )
    }

    for typed in ["ot", "ottil", "ottilie", "ottilienh"] {
        let found = try await history.search(typed)
        let before = try await history.search(typed, realMatchesFirst: false)

        #expect(found.count == 20)
        #expect(found.map(title) == before.map(title))
    }
}

@Test func nearIdenticalWindowsFoundByMeaningAreShownOnceAndStayReachable() async throws {
    let history = try History()
    let chat = (0..<40).map { "message \($0) about the garden shed" }
    for (minutes, last) in [(300.0, "one"), (200, "two"), (100, "three")] {
        try history.page(
            chat + ["and \(last) more"],
            title: "Garden chat",
            app: "Chat",
            minutesAgo: minutes
        )
    }
    try history.page(["a note about the fence"], title: "Letters", minutesAgo: 400)
    try history.page(["a receipt for paint"], title: "Receipt", minutesAgo: 500)

    let found = try await history.search("paint lighthouses", typing: false)
    let before = try await history.search(
        "paint lighthouses",
        typing: false,
        realMatchesFirst: false
    )
    let chats = { (items: [SearchItem]) in
        items.enumerated().filter { title($0.element) == "Garden chat" }
    }

    #expect(found.allSatisfy { $0.foundBy == [.meaning] })
    #expect(Set(found.map(\.text)) == Set(before.map(\.text)))
    #expect(found.count == 5)
    #expect(chats(found).first?.element.text.contains("and three more") == true)
    #expect(chats(found).dropFirst().map(\.offset) == [3, 4])
    #expect(chats(before).map(\.offset) != chats(found).map(\.offset))
}

private func scrolling(_ chat: [String], by lines: Int, captures: Int) -> [SearchItem] {
    foundByMeaning((0..<captures).map { Array(chat[($0 * lines)..<($0 * lines + 40)]) })
}

private func foundByMeaning(_ pages: [[String]]) -> [SearchItem] {
    pages.enumerated().map { capture, lines in
        let moment = Moment(
            timestamp: MeaningFixture.start.addingTimeInterval(Double(capture) * 60),
            appName: "Chat",
            bundleID: "com.example.chat",
            windowTitle: "Garden chat",
            text: lines.joined(separator: "\n"),
            source: .accessibility
        )
        return SearchItem(source: .screen(moment), snippet: "", score: 0, foundBy: [.meaning])
    }
}

private func joined(_ items: [SearchItem], query: String) -> [Int?] {
    Diversify.repeatsLast(
        items,
        query: query,
        limit: 40,
        nearCopies: true,
        joiningSimilar: true
    ).map { shown in items.firstIndex { $0.text == shown.text } }
}

@Test func aChatThatScrollsOnIsComparedWithTheWindowThatMatchesBest() {
    let chat = (0..<48).map { "message \($0) about the garden shed" }

    #expect(
        joined(scrolling(chat, by: 2, captures: 5), query: "lighthouses") == [1, 3, 4, 0, 2]
    )
}

@Test func theWindowWithASearchedWordStaysWhenTheNewerOneLostIt() {
    var chat = (0..<44).map { "message \($0) about the garden shed" }
    chat[1] = "Paint number five it is"
    let question = "what paint did we choose"

    #expect(joined(scrolling(chat, by: 1, captures: 3), query: question) == [0, 2, 1])
    #expect(joined(scrolling(chat, by: 2, captures: 2), query: question) == [0, 1])
    chat[1] = "message 1 about the garden shed"
    #expect(joined(scrolling(chat, by: 2, captures: 2), query: question) == [1, 0])
    let same = Array(chat[0..<40])
    let pages = [same, same + ["Paint number six it is"], same + ["Good night"]]
    #expect(joined(foundByMeaning(pages), query: question) == [1, 0, 2])
}

@Test func windowsThatDifferMoreAreNotJoined() async throws {
    let history = try History()
    for (minutes, topic) in [(300.0, "shed"), (200, "fence")] {
        let same = (0..<16).map { "message \($0) about the garden" }
        try history.page(
            same + (0..<4).map { "\(topic) detail \($0)" },
            title: "Garden chat",
            app: "Chat",
            minutesAgo: minutes
        )
    }
    try history.page(["a receipt for bread"], title: "Receipt", minutesAgo: 500)

    let found = try await history.search("paint lighthouses", typing: false)
    let before = try await history.search(
        "paint lighthouses",
        typing: false,
        realMatchesFirst: false
    )

    #expect(found.map(\.text) == before.map(\.text))
}
