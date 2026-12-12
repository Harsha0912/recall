import Testing

@testable import RecallCLI

@Test func badTimesFailWhileParsingSoRunNeverStarts() {
    #expect(throws: (any Error).self) { try SearchCommand.parse(["x", "--since", "abc"]) }
    #expect(throws: (any Error).self) { try SearchCommand.parse(["x", "--until", "abc"]) }
    #expect(throws: (any Error).self) { try TranscriptListCommand.parse(["--since", "abc"]) }
    #expect(throws: (any Error).self) { try DeleteCommand.parse(["--last", "abc"]) }
}

@Test func goodTimesStillParse() throws {
    _ = try SearchCommand.parse(["x", "--since", "2h", "--until", "today"])
    _ = try TranscriptListCommand.parse(["--since", "30m"])
    _ = try DeleteCommand.parse(["--last", "15m"])
}
