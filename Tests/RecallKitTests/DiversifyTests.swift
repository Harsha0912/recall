import Foundation
import RecallCore
import RecallStorage
import Testing

@testable import RecallKit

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

@Test(arguments: [
    "", " ... ", "hello world", "Hello, WORLD!", "line one\r\nline two\n\tTabbed 42",
    "MiXeD123case under_score dash-ed a.b@c ~`!", budget, banana,
])
func simHashReadsPlainTextWordsLikeTheGeneralWordSplit(text: String) {
    #expect(SimHash.plainWordHashes(text) == SimHash.wordHashes(text))
}

@Test(arguments: UInt8(0)..<128)
func simHashTreatsEachPlainCharacterLikeTheGeneralWordSplit(code: UInt8) {
    let character = Character(Unicode.Scalar(code))
    let text = "Ab\(character)9z \(character)\(character)Q\(character)"
    #expect(SimHash.plainWordHashes(text) == SimHash.wordHashes(text))
}

@Test(arguments: [
    "Ticket 12 • Team 3 • Review the revised delivery forecast and highlight overdue shipments.",
    "It’s “quoted” — dashed – and… done · next → item",
    "Price: €12 × 3 = £36 ± 2 ‰ § ¶ † © ® ™ № ℃",
    "Line\u{2028}separator\u{2029}paragraph\u{00A0}nbsp\u{3000}wide space",
    "😀 emoji 👍 alone 🇺🇸 flag",
])
func simHashReadsPunctuatedWordsLikeTheGeneralWordSplit(text: String) {
    #expect(SimHash.plainWordHashes(text) == SimHash.wordHashes(text))
}

@Test func simHashTreatsEachSymbolLikeTheGeneralWordSplit() {
    var accepted = 0
    var differing = [Unicode.Scalar]()
    for value in UInt32(0x80)...0x10_FFFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        let text = "Ab\(scalar)9z \(scalar)\(scalar)Q\(scalar)"
        guard let fast = SimHash.plainWordHashes(text) else { continue }
        accepted += 1
        if fast != SimHash.wordHashes(text) {
            differing.append(scalar)
        }
    }
    #expect(accepted > 5_000)
    #expect(differing.isEmpty)
}

@Test(arguments: [
    "Café Ünïcode 東京 İstanbul ﬁle ½ ٣", "plain words then é", "e\u{0301}clair", "thumbs 👍🏽 up",
    "Ⓐ circled", "x² squared", "a\u{200D}b", "1\u{FE0F}\u{20E3}", "soft\u{00AD}hyphen",
    "zero\u{200B}width",
])
func simHashLeavesOtherTextToTheGeneralWordSplit(text: String) {
    #expect(SimHash.plainWordHashes(text) == nil)
    #expect(SimHash.of(text) == SimHash.combine(SimHash.wordHashes(text)))
}

@Test(arguments: [0, 1, 2, 3, 64, 255, 256, 1_000, 4_097])
func simHashSetsEachBitByMajorityOfWords(count: Int) {
    var seed: UInt64 = 0x9e37_79b9_7f4a_7c15
    let hashes = (0..<count).map { index -> UInt64 in
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return index % 3 == 0 ? 42 : seed
    }
    var weights = [Int](repeating: 0, count: 64)
    for hash in hashes.map(SimHash.mix) {
        for bit in 0..<64 {
            weights[bit] += (hash >> UInt64(bit)) & 1 == 1 ? 1 : -1
        }
    }
    let majority = (0..<64).filter { weights[$0] > 0 }.reduce(UInt64(0)) {
        $0 | UInt64(1) << UInt64($1)
    }
    #expect(SimHash.combine(hashes) == (hashes.isEmpty ? nil : majority))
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

@Test func differentTextsFromOneWindowAreAllKept() {
    let items = [
        screen("flight to Lisbon leaves at nine"),
        screen("dentist appointment moved to Tuesday"),
        screen("grocery list milk eggs bread"),
    ]

    let kept = Diversify.apply(items)

    #expect(kept == items)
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

@Test(arguments: [
    ("Budget review, Thursday.", "budget  review Thursday"),
    ("Budget\u{00A0}review", "budget review"),
    ("Caf\u{00E9} budget", "Cafe\u{0301} budget"),
    ("庭の設計図を見せてくれた", "庭の設計図を見せてくれた "),
])
func textsThatCountAsTheSameShareALetterHash(first: String, second: String) {
    #expect(TextBytes.letterHash(of: first) == TextBytes.letterHash(of: second))
    #expect(Diversify.apply([screen(first), screen(second)]).count == 1)
}

@Test(arguments: [
    ("Budget 500", "Budget 501"), ("庭の設計図", "庭の写真"), ("бюджет готов", "бюджет отклонён"),
])
func textsWithOtherLettersHaveAnotherHash(first: String, second: String) {
    #expect(TextBytes.letterHash(of: first) != TextBytes.letterHash(of: second))
    #expect(Diversify.apply([screen(first), screen(second)]).count == 2)
}

@Test func pagesThatDifferOnlyInSymbolsStayApartAndRepeatsStillFold() {
    let bars = ["building [#---]", "building [##--]", "building [###-]"]
    let pages = bars + bars + ["Building  [##--]"]

    let kept = Diversify.apply(pages.map { screen($0) })

    #expect(kept.map(\.text) == bars)
    #expect(kept.map(\.similar) == [1, 2, 1])
}

private func folded(_ text: String) -> String {
    text.folding(options: .diacriticInsensitive, locale: nil)
}

@Test func textWithNothingToFoldStaysTheSameWhenFolded() throws {
    var skipped = 0
    for value in UInt32(0)...0x2FFFF {
        guard let scalar = Unicode.Scalar(value) else { continue }
        for text in ["\(scalar)", "a\(scalar)b", "e \(scalar) x"]
        where TextBytes.hasNothingToFold(text) {
            skipped += 1
            #expect(folded(text).unicodeScalars.elementsEqual(text.unicodeScalars), "\(value)")
        }
    }

    #expect(skipped == (128 + 32 + 48) * 3)
    #expect(TextBytes.hasNothingToFold("“It’s late” – buy paint • today…"))
    #expect(!TextBytes.hasNothingToFold("café"))
    #expect(!TextBytes.hasNothingToFold("cafe\u{301}"))
    #expect(!TextBytes.hasNothingToFold("Оттилие"))
}

@Test func readingLinesWithoutFoldingFindsTheSameLines() {
    var random = SeededGenerator(seed: 41)
    let pieces = [
        "ottilie", "Ottilie", "OTTILIE’S", "Óttilie", "“ottilie”", "cafe", "café", "cafe\u{301}",
        "it’s", "•", "–", "…", "\u{A0}", "½", "сад", "👍🏽", "❤️", "\n", "\n", "\r\n", "\u{2028}",
    ]
    var skipped = 0
    for _ in 0..<4_000 {
        let text = (0..<Int.random(in: 1...8, using: &random))
            .map { _ in pieces.randomElement(using: &random) ?? "" }.joined(separator: " ")
        guard TextBytes.hasNothingToFold(text) else { continue }
        skipped += 1
        for words in [["ottilie"], ["cafe", "it"], ["s"]] {
            #expect(
                TextBytes.lines(in: text, containing: words)
                    == TextBytes.lines(in: folded(text), containing: words)
            )
        }
    }

    #expect(skipped > 500)
}

@Test func aNearCopyIsFoundWhenOnlyTheSearchHasAnAccent() {
    let page = ["Ottilie came by"] + (1...30).map { "shopping item \($0)" }
    let first = screen(page.joined(separator: "\n"))
    let copy = screen((page.dropLast() + ["one new line"]).joined(separator: "\n"))
    let other = screen("Ottilie wrote back", app: "Mail", title: "Inbox")

    let kept = Diversify.repeatsLast(
        [first, copy, other],
        query: "óttilie",
        limit: 10,
        nearCopies: true
    )

    #expect(texts(kept) == texts([first, other, copy]))
}
