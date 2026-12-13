import RecallKit
import Testing

struct ChromeCase: Sendable, CustomTestStringConvertible {
    var name: String
    var texts: [String]
    var expected: Set<String>
    var testDescription: String { name }
}

let chromeCases = [
    ChromeCase(
        name: "a short line in every text is chrome",
        texts: ["Inbox\nhello", "Inbox\nworld", "  Inbox  \nagain"],
        expected: ["Inbox"]
    ),
    ChromeCase(
        name: "a line in three of five texts meets the bar",
        texts: ["File\na", "File\nb", "File\nc", "d", "e"],
        expected: ["File"]
    ),
    ChromeCase(
        name: "a line in two of five texts does not",
        texts: ["File\na", "File\nb", "c", "d", "e"],
        expected: []
    ),
    ChromeCase(
        name: "a line repeated within one text counts once",
        texts: ["Edit\nEdit\nEdit", "a", "b"],
        expected: []
    ),
    ChromeCase(
        name: "long lines are never chrome",
        texts: Array(repeating: String(repeating: "x", count: 40), count: 3),
        expected: []
    ),
    ChromeCase(name: "no texts", texts: [], expected: []),
]

@Test(arguments: chromeCases)
func chromeIsShortLinesInMostTexts(_ chromeCase: ChromeCase) {
    #expect(ChromeLines.detect(chromeCase.texts) == chromeCase.expected)
}

@Test func stripRemovesChromeLines() {
    let text = "Inbox\n  Search  \nthe real content\nInbox"
    #expect(ChromeLines.strip(text, chrome: ["Inbox", "Search"]) == "the real content")
}
