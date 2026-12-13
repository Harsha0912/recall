import Testing

@testable import RecallKit

@Test func answerLinesPickTheLineWithMostQueryWordsAndItsNeighbours() {
    let text = """
        Bookings
        Hotel Arts Barcelona
        €212 per night, 3 nights
        Free cancellation
        Sign in
        """

    #expect(
        AnswerLines.excerpt(of: text, for: "hotel barcelona price")
            == "Bookings / Hotel Arts Barcelona / €212 per night, 3 nights"
    )
    #expect(
        AnswerLines.excerpt(of: text, for: "cancellation")
            == "€212 per night, 3 nights / Free cancellation / Sign in"
    )
}

@Test func answerLinesTakeTheFirstOfEqualLinesAndKeepTheEdges() {
    let text = "alpha one\nalpha two\nalpha three"

    #expect(AnswerLines.excerpt(of: text, for: "alpha") == "alpha one / alpha two")
}

@Test func answerLinesAreNilWhenNoLineMatches() {
    #expect(AnswerLines.excerpt(of: "Inbox\nDrafts", for: "hotel") == nil)
    #expect(AnswerLines.excerpt(of: "Inbox", for: "a") == nil)
    #expect(AnswerLines.excerpt(of: "", for: "hotel") == nil)
}

@Test func answerLinesMatchWholeWordsOnly() {
    #expect(AnswerLines.excerpt(of: "Sign in\nWindow", for: "do") == nil)
    #expect(AnswerLines.excerpt(of: "Sign in\nWindow", for: "in") == "Sign in / Window")
}

@Test func answerLinesDropNeighboursOrGiveUpWhenTooLong() {
    let long = String(repeating: "x", count: 240)
    let tooLong = String(repeating: "y ", count: 200) + "hotel"

    #expect(AnswerLines.excerpt(of: "\(long)\nhotel arts", for: "hotel") == "hotel arts")
    #expect(AnswerLines.excerpt(of: tooLong, for: "hotel") == nil)
}
