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
        realMatchesFirst: Bool = true
    ) async throws -> [SearchItem] {
        try await fixture.indexEverything()
        var request = SearchRequest(query: query, limit: limit)
        request.matchLastWordPrefix = typing
        request.newerFirst = NewerFirst.forPeople
        request.realMatchesFirst = realMatchesFirst
        request.askedAt = MeaningFixture.start
        return try await fixture.service().search(request).items
    }
}

private func title(_ item: SearchItem) -> String? {
    guard case .screen(let moment) = item.source else { return nil }
    return moment.windowTitle
}

private let threeWeeks = 60.0 * 24 * 21

@Test(arguments: [10, 40])
func aPageWithTheWordItselfComesBeforeAllLongerWords(limit: Int) async throws {
    let history = try History()
    for number in 0..<(limit * 4) {
        try history.page(
            ["Ottilienhof Ottilienhof", "room \(number)"],
            title: "Hotel \(number)",
            minutesAgo: 10 + Double(number)
        )
    }
    let long = (0..<60).map { "a long page about sheds and hedges, part \($0)" }
    try history.page(long + ["Ottilie called"], title: "Diary", minutesAgo: threeWeeks)

    let found = try await history.search("ottilie", limit: limit)

    #expect(found.first.map(title) == "Diary")
    #expect(found.count == limit)
    #expect(found.dropFirst().allSatisfy { title($0)?.hasPrefix("Hotel") == true })
}

@Test func aSpokenLineWithTheWordItselfComesFirstToo() async throws {
    let history = try History()
    for number in 0..<40 {
        try history.fixture.addTranscript(
            "the Ottilienhof hotel has room \(number) for us",
            minutes: -10 - Double(number)
        )
    }
    let line = "we should call Ottilie about the garden soon"
    try history.fixture.addTranscript(line, minutes: -threeWeeks)

    let found = try await history.search("garden ottilie", limit: 10)
    let alone = try await history.search("ottilie", limit: 10)

    #expect(found.first?.text == line)
    #expect(alone.first?.text == line)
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
    try history.page(["a note about garden tools"], title: "Letters", minutesAgo: 400)
    try history.page(["a receipt for paint"], title: "Receipt", minutesAgo: 500)

    let found = try await history.search("garden lighthouses", typing: false)
    let chats = found.enumerated().filter { title($0.element) == "Garden chat" }

    #expect(found.allSatisfy { $0.foundBy == [.meaning] })
    #expect(found.count == 5)
    #expect(chats.count == 3)
    #expect(chats.first?.element.text.contains("and three more") == true)
    #expect(chats.dropFirst().map(\.offset) == [3, 4])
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
    try history.page(["a receipt for paint"], title: "Receipt", minutesAgo: 500)

    let found = try await history.search("garden lighthouses", typing: false)
    let before = try await history.search(
        "garden lighthouses",
        typing: false,
        realMatchesFirst: false
    )

    #expect(found.map(\.text) == before.map(\.text))
}
