import Foundation
import RecallKit
import Testing

@Test(arguments: [
    (#"where did I see "connection reset by peer"?"#, ["connection", "reset", "peer"]),
    ("find \u{201C}quarterly hiring plan\u{201D} again", ["quarterly", "hiring", "plan"]),
    ("find 'quarterly hiring plan' again", ["quarterly", "hiring", "plan"]),
    ("\u{2018}it\u{2019}s a trap\u{2019} was the title", ["trap"]),
    (#""conexión rechazada por el servidor""#, ["conexión", "rechazada", "por", "servidor"]),
])
func recallCueTakesTheWordsOfAQuotedPhrase(prompt: String, terms: [String]) {
    #expect(RecallCue.terms(in: prompt) == terms)
}

@Test(arguments: [
    #"fix the "x" variable"#,
    #"rename "userId" to "accountId""#,
    #"set the button label to "Save changes""#,
    #"print("hello world again") does not run"#,
    #"set title = "Recent searches here""#,
    #"open "src/app.swift and more" now"#,
    #"the "foo_bar baz qux" helper"#,
    #"what was "a b c" about"#,
    "I'm sure Bob's plan isn't done",
    "an \"unclosed quote that never ends",
])
func recallCueIgnoresQuotesThatLookLikeCodeOrShortLabels(prompt: String) {
    #expect(RecallCue.terms(in: prompt) == nil)
}

@Test func recallCueKeepsAtMostSixTermsFromQuotes() {
    let prompt = #""one two three four five six seven eight""#

    #expect(RecallCue.terms(in: prompt) == ["one", "two", "three", "four", "five", "six"])
}

@Test(arguments: [
    ("what were yesterday's standup notes", ["standup", "notes"]),
    ("what was that Swift concurrency article I was reading?", ["swift", "concurrency", "article"]),
    ("can you find the pricing page I saw last week", ["pricing", "page"]),
    ("the `ECONNRESET` error I saw earlier today", ["econnreset", "error"]),
    ("I saw the 404 page on Stripe", ["404", "page", "stripe"]),
    ("what was that sourdough video I was watching", ["sourdough", "video"]),
])
func recallCueTakesContentWordsNextToARecallPhrase(prompt: String, terms: [String]) {
    #expect(RecallCue.terms(in: prompt) == terms)
}

@Test(arguments: [
    "run the earlier test again",
    "as I said earlier, use the cache",
    "what did I do yesterday?",
    "yesterday",
    "fix the bug you introduced yesterday",
    "you were right yesterday about the cache",
    "the error I saw yesterday in this session",
    "I mentioned the flaky test last week",
    "add a test for the parser",
    "what is the capital of France?",
    "Yesterday I saw an article about Swift concurrency, actors, isolation, Sendable, tasks",
])
func recallCueStaysQuietWithoutAClearRecallRequest(prompt: String) {
    #expect(RecallCue.terms(in: prompt) == nil)
}

@Test(arguments: [
    "",
    "   \n\t",
    "\u{00BF}D\u{00F3}nde vi el error de conexi\u{00F3}n ayer?",
    "\u{6628}\u{65E5}\u{898B}\u{305F}\u{30A8}\u{30E9}\u{30FC}",
    "```\nlet x = 1\n```\nthe error I saw yesterday",
])
func recallCueStaysQuietForEmptyForeignAndCodePrompts(prompt: String) {
    #expect(RecallCue.terms(in: prompt) == nil)
}

@Test func recallCueStaysQuietForVeryLongPrompts() {
    let filler = String(repeating: "word ", count: RecallCue.maximumPromptLength / 5)
    let long = filler + "the error I saw yesterday"
    let short = "the build error I saw yesterday"

    #expect(long.count > RecallCue.maximumPromptLength)
    #expect(RecallCue.terms(in: long) == nil)
    #expect(RecallCue.terms(in: short) == ["build", "error"])
}
