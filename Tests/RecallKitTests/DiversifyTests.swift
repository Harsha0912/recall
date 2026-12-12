import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

private let budget = [
    "The quarterly budget review moved to Thursday because finance needs the revised numbers",
    "from marketing before the board meeting next week, and travel spend must be trimmed.",
].joined(separator: " ")

private let banana = [
    "Banana bread: three ripe bananas, melted butter, sugar, one egg, baking soda",
    "and flour, baked at 350 for an hour.",
].joined(separator: " ")

private func screen(
    _ text: String,
    app: String = "Notes",
    title: String = "Plan",
    url: String? = nil
) -> SearchItem {
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        appName: app,
        bundleID: "com.example.\(app.lowercased())",
        windowTitle: title,
        url: url,
        text: text,
        source: .accessibility
    )
    return SearchItem(source: .screen(moment), snippet: text, score: 0, foundBy: [.keyword])
}

private func audio(_ text: String, id: Int64) -> SearchItem {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let record = TranscriptRecord(
        id: id,
        stream: .mic,
        startedAt: start,
        endedAt: start.addingTimeInterval(5),
        speaker: "me",
        text: text
    )
    return SearchItem(source: .audio(record), snippet: text, score: 0, foundBy: [.keyword])
}

private func texts(_ items: [SearchItem]) -> [String] {
    items.map(\.text)
}

@Test func simHashOfTheSameTextIsTheSameAndStable() throws {
    let first = try #require(SimHash.of(budget))
    let second = try #require(SimHash.of(budget))

    #expect(SimHash.distance(first, second) == 0)
    #expect(SimHash.of("hello world") == UInt64(0x81c1_4000_81b2_1004))
    #expect(SimHash.of("Hello, WORLD!") == SimHash.of("hello world"))
}

@Test func simHashOfAOneWordChangeIsClose() throws {
    let original = try #require(SimHash.of(budget))
    let edited = budget.replacingOccurrences(of: "Thursday", with: "Friday")
    let changed = try #require(SimHash.of(edited))

    #expect((1...8).contains(SimHash.distance(original, changed)))
}

@Test func simHashOfUnrelatedTextIsFar() throws {
    let original = try #require(SimHash.of(budget))
    let other = try #require(SimHash.of(banana))

    #expect(SimHash.distance(original, other) >= 16)
    #expect(SimHash.of(" ... ") == nil)
}

@Test func threeHitsFromOneWindowBecomeTwo() {
    let items = [
        screen("flight to Lisbon leaves at nine"),
        screen("dentist appointment moved to Tuesday"),
        screen("grocery list milk eggs bread"),
    ]

    let kept = Diversify.apply(items)

    let expected = [
        "flight to Lisbon leaves at nine",
        "dentist appointment moved to Tuesday",
    ]
    #expect(texts(kept) == expected)
    #expect(kept.map(\.similar) == [1, 0])
}

@Test func theSameAppAndTitleOnAnotherSiteIsAnotherWindow() {
    let items = [
        screen("flight to Lisbon leaves at nine", app: "Safari", url: "https://a.example/one"),
        screen("dentist appointment moved to Tuesday", app: "Safari", url: "https://a.example/2"),
        screen("grocery list milk eggs bread", app: "Safari", url: "https://b.example/one"),
        screen("quarterly budget review numbers", app: "Safari", url: "https://A.example/3"),
    ]

    let kept = Diversify.apply(items)

    let expected = [
        "flight to Lisbon leaves at nine",
        "dentist appointment moved to Tuesday",
        "grocery list milk eggs bread",
    ]
    #expect(texts(kept) == expected)
}

@Test func nearDuplicatesFromOtherWindowsAreDropped() {
    let items = [
        screen("Build failed: 3 errors in Database.swift", app: "Xcode", title: "Recall"),
        screen("the weather is rainy tonight", app: "Safari", title: "Weather"),
        screen("build FAILED 3 errors in database swift", app: "Terminal", title: "zsh"),
    ]

    let kept = Diversify.apply(items)

    let expected = [
        "Build failed: 3 errors in Database.swift",
        "the weather is rainy tonight",
    ]
    #expect(texts(kept) == expected)
    #expect(kept.map(\.similar) == [1, 0])
}

@Test func audioIsLeftAlone() {
    let items = [
        audio("the flight leaves at nine", id: 1),
        audio("the flight leaves at nine", id: 2),
        audio("the flight leaves at nine", id: 3),
    ]

    let kept = Diversify.apply(items)

    #expect(kept == items)
}

@Test func keptItemsStayInRankOrder() {
    let items = [
        screen("quarterly budget review numbers", app: "Numbers", title: "Budget"),
        audio("the flight leaves at nine", id: 1),
        screen("flight to Lisbon leaves at nine", app: "Safari", title: "Flights"),
        audio("let us talk about the budget", id: 2),
        screen("grocery list milk eggs bread", app: "Notes", title: "Groceries"),
    ]

    let kept = Diversify.apply(items)

    #expect(kept == items)
}
