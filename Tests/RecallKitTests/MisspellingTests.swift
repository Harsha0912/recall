import Testing

@testable import RecallKit

private func cost(of fixed: String, for typed: String) -> Double? {
    Misspelling.fixes(for: typed).first { $0.word == fixed }?.cost
}

@Test(arguments: [
    ("migraton", "migration"), ("recieve", "receive"), ("meetting", "meeting"),
    ("budgwt", "budget"), ("definately", "definitely"), ("nudget", "budget"),
    ("invoic", "invoice"), ("invoicee", "invoice"),
])
func oneWrongLetterIsAlwaysReachable(typed: String, meant: String) {
    #expect(cost(of: meant, for: typed) != nil)
}

@Test func easySlipsCostLessThanUnlikelyOnes() throws {
    let swapped = try #require(cost(of: "receive", for: "recieve"))
    let doubled = try #require(cost(of: "meeting", for: "meetting"))
    let nextKey = try #require(cost(of: "budget", for: "budgwt"))
    let farKey = try #require(cost(of: "budget", for: "budgxt"))
    let first = try #require(cost(of: "budget", for: "vudget"))

    #expect(swapped == 0)
    #expect(doubled == 0)
    #expect(nextKey < farKey)
    #expect(nextKey < first)
}

@Test func aShortWordKeepsItsFirstLetter() {
    #expect(cost(of: "road", for: "raod") != nil)
    #expect(cost(of: "load", for: "road") == nil)
}

@Test func aWordIsNeverItsOwnFix() {
    #expect(cost(of: "meeting", for: "meeting") == nil)
}

@Test func splitsKeepBothHalvesLongEnough() {
    #expect(Misspelling.splits(of: "budgetplan").contains("budget-plan"))
    #expect(Misspelling.splits(of: "abcdef") == ["abc-def"])
    #expect(Misspelling.splits(of: "abcde").isEmpty)
}
