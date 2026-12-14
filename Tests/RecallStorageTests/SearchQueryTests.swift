import Testing

@testable import RecallStorage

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

@Test func phraseQuotesAllTokensWithoutInterpretingOperatorsOrPrefixes() {
    let input = #"red "OR" blue-green*"#
    #expect(SearchQuery.ftsQuery(from: input, phrase: true) == "text : \"red OR blue green\"")
    #expect(SearchQuery.ftsQuery(from: input) == "\"red\" \"OR\" \"blue green\"*")
    #expect(SearchQuery.ftsQuery(from: "***", phrase: true) == nil)
}
