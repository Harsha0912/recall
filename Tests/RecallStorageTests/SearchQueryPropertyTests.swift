import Testing

@testable import RecallStorage

private let wordPieces = ["a", "Z", "é", "e\u{301}", "\u{0D4E}", "日本", "١", "\u{E000}"]
private let otherPieces = ["\"", "*", "-", ".", "'", "🎉", "(", ":", "^"]
private let wordScalars = Set(wordPieces.joined().unicodeScalars)

private func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
    items[Int.random(in: 0..<items.count, using: &rng)]
}

private func word(_ rng: inout SeededGenerator) -> (text: String, hasWord: Bool) {
    var text = ""
    var hasWord = false
    for _ in 0..<Int.random(in: 1...5, using: &rng) {
        let isWord = Bool.random(using: &rng)
        text += pick(isWord ? wordPieces : otherPieces, &rng)
        hasWord = hasWord || isWord
    }
    return (text, hasWord)
}

@Test(arguments: 1...200) func searchQueryTermKeepsWordsAndPrefixStar(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let (typed, hasWord) = word(&rng)
    let query = SearchQuery.ftsQuery(from: typed)
    #expect((query != nil) == hasWord, "\(typed.debugDescription)")
    if let query {
        let isPrefix = typed.unicodeScalars.last == "*"
        #expect((query.unicodeScalars.last == "*") == isPrefix, "\(typed.debugDescription)")
    }
}

@Test(arguments: 1...200) func searchQueryIsWellFormed(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let typed = (0..<Int.random(in: 1...4, using: &rng)).map { _ in word(&rng).text }
        .joined(separator: " ")
    guard let query = SearchQuery.ftsQuery(from: typed) else { return }
    let terms = /"[^" *]+(?: [^" *]+)*"\*?(?: "[^" *]+(?: [^" *]+)*"\*?)*/
    #expect(
        query.wholeMatch(of: terms.matchingSemantics(.unicodeScalar)) != nil,
        "\(typed.debugDescription)"
    )
    #expect(
        query.unicodeScalars.allSatisfy {
            "\" *".unicodeScalars.contains($0) || wordScalars.contains($0)
        },
        "\(typed.debugDescription)"
    )
}
