import Foundation
import RecallKit
import Testing

@testable import RecallCLI

@Test func theClaudeLineSaysWhenNothingHasConnected() {
    #expect(ClaudeStatusLine.text(for: nil).contains("never connected"))
}

@Test func theClaudeLineNamesTheClientAndWhetherItAsked() {
    let connected = Date(timeIntervalSince1970: 1_800_000_000)
    let waiting = ClaudeStatus(client: "claude-code", connectedAt: connected)
    let asked = ClaudeStatus(
        client: "claude-code",
        connectedAt: connected,
        lastCallAt: connected.addingTimeInterval(60)
    )

    #expect(ClaudeStatusLine.text(for: waiting).contains("claude-code connected"))
    #expect(ClaudeStatusLine.text(for: waiting).hasSuffix("has not asked yet"))
    #expect(ClaudeStatusLine.text(for: asked).contains("last asked"))
}

@Test func statusTakesTheClaudeFlag() throws {
    #expect(try StatusCommand.parse(["--claude"]).claude)
    #expect(try !StatusCommand.parse([]).claude)
}
