import Testing

@testable import RecallStorage

// U+0D4E MALAYALAM LETTER DOT REPH is a letter that Unicode glues to the character after
// it, so "\u{0D4E}\"" is a single Character whose first scalar is a letter.
private let rephAndQuote = "\u{0D4E}\""

@Test func searchQueryDropsAQuoteGluedToALetter() {
    #expect(SearchQuery.ftsQuery(from: rephAndQuote) == "\"\u{0D4E}\"")
    #expect(SearchQuery.ftsQuery(from: rephAndQuote + "*") == "\"\u{0D4E}\"*")
    #expect(SearchQuery.ftsQuery(from: "\u{0D4E}*") == "\"\u{0D4E}\"*")
}

@Test func searchFindsAWordWithCombiningAccents() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("re\u{0301}sume\u{0301} notes"))

    #expect(try store.search("re\u{0301}sume\u{0301}").count == 1)
}

// U+F8FF is Apple's logo, a private-use character. The index keeps it inside the word, so
// "\u{F8FF}Pay" is stored as one token.
@Test func searchFindsAWordWithAPrivateUseCharacter() throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("Checkout with \u{F8FF}Pay today"))

    #expect(try store.search("\u{F8FF}Pay").count == 1)
}

@Test(arguments: [rephAndQuote, "a \(rephAndQuote) b", rephAndQuote + "*"])
func searchWithAQuoteGluedToALetterDoesNotThrow(query: String) throws {
    let store = try TempDatabase().open()
    try store.insert(makeMoment("hello"))

    _ = try store.search(query)
}
