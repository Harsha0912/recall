import RecallKit
import Testing

@testable import RecallCLI

@Test func searchAndIndexCommandsAreRegistered() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(names.contains("search"))
    #expect(names.contains("index"))
    let indexNames = IndexCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(indexNames == ["status", "run", "retry-failed", "worker"])
}

@Test func searchReadsEveryOption() throws {
    let command = try SearchCommand.parse([
        "flight", "to", "new", "york", "--mode", "meaning", "--kind", "screen",
        "--app", "Safari", "--since", "2h", "--until", "today", "--limit", "5", "--json",
    ])

    #expect(command.words == ["flight", "to", "new", "york"])
    #expect(command.mode == .meaning)
    #expect(command.kind == .screen)
    #expect(command.limit == 5)
    #expect(command.json)
    #expect(throws: (any Error).self) { try SearchCommand.parse(["x", "--mode", "fuzzy"]) }
    #expect(throws: (any Error).self) { try SearchCommand.parse(["x", "--limit", "0"]) }
}
