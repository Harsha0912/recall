import Testing

@testable import RecallKit

@Test func screenExcerptDropsMenuAndToolbarLines() {
    let text = """
        File Edit View History Bookmarks Window Help
        Back
        Reload
        12:45
        --- 42 % ---
        The build failed on line 12 of Parser.swift
        """

    #expect(ScreenExcerpt.lines(text) == ["The build failed on line 12 of Parser.swift"])
}

@Test func screenExcerptDropsLearnedChromeLines() {
    let text = "Inbox for this account\nThe pottery class moved to Friday"

    let lines = ScreenExcerpt.lines(text, chrome: ["Inbox for this account"])

    #expect(lines == ["The pottery class moved to Friday"])
}

@Test func screenExcerptPrefersChangedLines() {
    let old = (1...6).map { "Unchanged log line number \($0)" }
    let new = ["Error: cannot find module 'left-pad'", "npm error code ENOENT found"]
    let previous = old.joined(separator: "\n")
    let current = (old + new).joined(separator: "\n")

    let lines = ScreenExcerpt.lines(current, previous: previous)

    #expect(lines == ["Unchanged log line number 1"] + new)
}

@Test func screenExcerptKeepsAtMostFiveChangedLines() {
    let current = (1...9).map { "Freshly printed line \($0)" }.joined(separator: "\n")

    let lines = ScreenExcerpt.lines(current, previous: "Something older on screen")

    #expect(lines.count == ScreenExcerpt.maxLines)
    #expect(lines.first == "Freshly printed line 1")
}

@Test func screenExcerptKeepsAtMostFiveLinesWithoutPrevious() {
    let current = (1...9).map { "Plain content line \($0)" }.joined(separator: "\n")

    #expect(ScreenExcerpt.lines(current).count == ScreenExcerpt.maxLines)
}

@Test func screenExcerptOfEmptyTextIsEmpty() {
    #expect(ScreenExcerpt.lines("").isEmpty)
    #expect(ScreenExcerpt.lines("\n  \n", previous: "Some earlier text here").isEmpty)
}

@Test func screenExcerptClipsLongLines() {
    let long = String(repeating: "word ", count: 40)

    let lines = ScreenExcerpt.lines(long)

    #expect(lines.count == 1)
    #expect(lines.first?.count == ScreenExcerpt.lineLength)
    #expect(lines.first?.hasSuffix("…") == true)
}

@Test func screenExcerptClipsWholeCharacters() {
    let word = "cafe\u{301}"
    let long = Array(repeating: word, count: 20).joined(separator: " ")

    let lines = ScreenExcerpt.lines(long)

    #expect(lines == [Array(repeating: word, count: 12).joined(separator: " ") + "…"])
}
