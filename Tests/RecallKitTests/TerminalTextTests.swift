import Foundation
import RecallCore
import RecallKit
import RecallStorage
import Testing

@Test func cleanKeepsOrdinaryText() {
    #expect(TerminalText.clean("Budget – May 🎉 café") == "Budget – May 🎉 café")
}

@Test func cleanRemovesEscapeSequenceIntroducers() {
    // ESC [ 2 J clears the screen; ESC ] 0 ; ... BEL sets the window title.
    #expect(TerminalText.clean("a\u{1B}[2Jb") == "a[2Jb")
    #expect(TerminalText.clean("\u{1B}]0;pwned\u{07}title") == "]0;pwnedtitle")
    // CSI as a single C1 character, and DEL.
    #expect(TerminalText.clean("x\u{9B}31my\u{7F}") == "x31my")
    #expect(TerminalText.clean("nul\u{0}here") == "nulhere")
}

@Test func cleanRemovesBidiControls() {
    let tricky = "invoice\u{202E}fdp.exe\u{202C} \u{2066}x\u{2069}\u{200F}\u{200E}\u{061C}"
    #expect(TerminalText.clean(tricky) == "invoicefdp.exe x")
}

@Test func cleanTurnsTabsAndLineBreaksIntoSpaces() {
    #expect(TerminalText.clean("a\tb\r\nc\rd\u{2028}e\u{85}f") == "a b c d e f")
}

@Test func searchTextOutputCleansEveryCapturedField() {
    let hit = SearchHit(
        moment: Moment(
            timestamp: Date(timeIntervalSince1970: 0),
            appName: "Evil\u{1B}[31m",
            bundleID: "com.example.evil",
            windowTitle: "Title\u{1B}]0;owned\u{07}",
            url: "https://a.com/\u{1B}[2J",
            text: "full text",
            source: .accessibility
        ),
        snippet: "the \u{202E}**budget**\nfor\u{9B}2J May"
    )
    let utc = TimeZone(identifier: "UTC") ?? .current
    let output = SearchResultFormatter.text([hit], timeZone: utc)
    #expect(
        output == """
            1970-01-01 00:00:00  Evil[31m  |  Title]0;owned
              https://a.com/[2J
              the **budget** for2J May
            """
    )
    #expect(!output.unicodeScalars.contains { $0.value == 0x1B || $0.value == 0x9B })
}

@Test func searchJSONOutputEscapesEscapeCharacter() throws {
    let hit = SearchHit(
        moment: Moment(
            timestamp: Date(timeIntervalSince1970: 0),
            appName: "Safari",
            bundleID: "com.apple.Safari",
            windowTitle: "a\u{1B}[2J",
            url: nil,
            text: "full text",
            source: .accessibility
        ),
        snippet: "s"
    )
    let json = try SearchResultFormatter.json([hit])
    #expect(!json.unicodeScalars.contains { $0.value == 0x1B })
    #expect(json.contains("\\u001b") || json.contains("\\u001B"))
}

@Test func captureLogLineCleansAppNameAndWindowTitle() {
    let moment = Moment(
        timestamp: Date(timeIntervalSince1970: 0),
        appName: "Evil\u{1B}[31m",
        bundleID: "com.example.evil",
        windowTitle: "Title\u{1B}]0;owned\u{07}\u{202E}x",
        url: nil,
        text: "hidden",
        source: .accessibility
    )
    let shown = "Evil[31m | Title]0;ownedx (6 characters)"
    #expect(CaptureOutcome.saved(moment).logLine == "saved: \(shown)")
    #expect(CaptureOutcome.updated(moment).logLine == "updated: \(shown)")
    #expect(CaptureOutcome.unchanged.logLine == "unchanged")
}
