import Testing

@testable import RecallCLI

@Test func pinsIsRegisteredAndRejectsALimitBelowOne() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("pins"))
    #expect(try PinsCommand.parse(["--limit", "5"]).limit == 5)
    #expect(throws: (any Error).self) { try PinsCommand.parse(["--limit", "0"]) }
    #expect(throws: (any Error).self) { try PinsCommand.parse(["--limit", "-1"]) }
}
