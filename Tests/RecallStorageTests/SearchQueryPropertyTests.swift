import Testing

@testable import RecallStorage

private let pieces = [
    "a", "Z", "é", "e\u{301}", "\u{0D4E}", "\u{0D4E}\"", "\u{0D4E}*", "\"", "*", "-", ".", "'",
    "日本", "١", "🎉", "\u{E000}", "(", ":", "^",
]

private func pick<T>(_ items: [T], _ rng: inout SeededGenerator) -> T {
    items[Int.random(in: 0..<items.count, using: &rng)]
}

private func word(_ rng: inout SeededGenerator) -> String {
    (0..<Int.random(in: 1...5, using: &rng)).map { _ in pick(pieces, &rng) }.joined()
}

private func isWordPart(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.properties.generalCategory {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
        .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber,
        .otherNumber, .privateUse:
        true
    default:
        false
    }
}

@Test(arguments: 1...200) func searchQueryTermKeepsWordsAndPrefixStar(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let typed = word(&rng)
    let query = SearchQuery.ftsQuery(from: typed)
    let hasWord = typed.unicodeScalars.contains(where: isWordPart)
    #expect((query != nil) == hasWord, "\(typed.debugDescription)")
    if let query {
        let isPrefix = typed.unicodeScalars.last == "*"
        #expect((query.unicodeScalars.last == "*") == isPrefix, "\(typed.debugDescription)")
    }
}

@Test(arguments: 1...200) func searchQueryIsWellFormed(seed: UInt64) {
    var rng = SeededGenerator(seed: seed &* 0x9E37_79B9_7F4A_7C15)
    let typed = (0..<Int.random(in: 1...4, using: &rng)).map { _ in word(&rng) }
        .joined(separator: " ")
    guard let query = SearchQuery.ftsQuery(from: typed) else { return }
    let terms = /"[^" *]+(?: [^" *]+)*"\*?(?: "[^" *]+(?: [^" *]+)*"\*?)*/
    #expect(
        query.wholeMatch(of: terms.matchingSemantics(.unicodeScalar)) != nil,
        "\(typed.debugDescription)"
    )
    #expect(
        query.unicodeScalars.allSatisfy { "\" *".unicodeScalars.contains($0) || isWordPart($0) },
        "\(typed.debugDescription)"
    )
}
