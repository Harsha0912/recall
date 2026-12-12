import Testing

@testable import RecallCore

@Test func readsTheQueryFromEachSearchSite() {
    let pages = [
        "https://www.google.com/search?q=swift+actors&client=safari",
        "https://www.bing.com/search?q=swift+actors",
        "https://duckduckgo.com/?q=swift+actors&ia=web",
        "https://search.brave.com/search?q=swift+actors",
        "https://kagi.com/search?q=swift+actors",
        "https://www.ecosia.org/search?q=swift+actors",
        "https://search.yahoo.com/search?p=swift+actors",
        "https://www.perplexity.ai/search?q=swift+actors",
        "https://www.youtube.com/results?search_query=swift+actors",
        "https://github.com/search?q=swift+actors&type=code",
        "https://stackoverflow.com/search?q=swift+actors",
        "https://en.wikipedia.org/w/index.php?search=swift+actors",
    ]
    for page in pages {
        #expect(WebSearch.query(in: page) == "swift actors", "\(page)")
    }
}

@Test func decodesEscapesAndPlusSigns() {
    let escaped = "https://www.google.com/search?q=c%2B%2B+%26+r%C3%A9sum%C3%A9"
    #expect(WebSearch.query(in: escaped) == "c++ & résumé")
    #expect(WebSearch.query(in: "https://duckduckgo.com?q=no+slash") == "no slash")
    #expect(WebSearch.query(in: "https://www.google.com/search?q=100%") == "100%")
    #expect(WebSearch.query(in: "https://www.google.com/search?q=caf%C3%A9+100%") == "café 100%")
}

@Test func collapsesSpacesAndSkipsEmptySearches() {
    #expect(WebSearch.query(in: "https://www.google.com/search?q=+a%20%20b+") == "a b")
    #expect(WebSearch.query(in: "https://www.google.com/search?q=+") == nil)
    #expect(WebSearch.query(in: "https://www.google.com/search?q=") == nil)
    #expect(WebSearch.query(in: "https://www.google.com/search?tbm=isch") == nil)
}

@Test func ignoresPagesThatAreNotSearchResults() {
    #expect(WebSearch.query(in: "https://www.google.com/maps?q=cafe") == nil)
    #expect(WebSearch.query(in: "https://github.com/apple/swift?q=x") == nil)
    #expect(WebSearch.query(in: "https://notgoogle.com/search?q=x") == nil)
    #expect(WebSearch.query(in: "https://example.com/search?q=x") == nil)
    #expect(WebSearch.query(in: "not a url") == nil)
    #expect(WebSearch.query(in: "") == nil)
}

@Test func readsGoogleOnCountryDomains() {
    for host in ["www.google.de", "www.google.co.uk", "www.google.com.au", "www.google.cat"] {
        #expect(WebSearch.query(in: "https://\(host)/search?q=swift") == "swift", "\(host)")
    }
    #expect(WebSearch.query(in: "https://google.evil.com/search?q=swift") == nil)
    #expect(WebSearch.query(in: "https://google.evil/search?q=swift") == nil)
    #expect(WebSearch.query(in: "https://google.co.evil/search?q=swift") == nil)
}

@Test func matchesHostsInAnyCase() {
    #expect(WebSearch.query(in: "https://WWW.GOOGLE.COM/search?q=Mixed+Case") == "Mixed Case")
}
