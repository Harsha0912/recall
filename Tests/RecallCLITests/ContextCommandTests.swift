import Testing

@testable import RecallCLI

@Test func contextIsRegisteredAndReadsItsSpan() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("context"))
    #expect(try ContextCommand.parse(["--last", "20m"]).last == "20m")
    #expect(try ContextCommand.parse([]).last == "30m")
}

@Test(arguments: ["abc", "0m", "25h", "20"])
func contextRejectsSpansItCannotRead(text: String) {
    #expect(throws: (any Error).self) { try ContextCommand.parse(["--last", text]) }
}

@Test func contextSaysItsLimitWhenAskedForTooMuch() throws {
    for text in ["3d", "25h"] {
        #expect {
            try ContextCommand.parse(["--last", text])
        } throws: { error in
            let message = ContextCommand.message(for: error)
            return message.contains("--last \(text) is too long") && message.contains("24h")
        }
    }
    _ = try ContextCommand.parse(["--last", "24h"])
    _ = try ContextCommand.parse(["--last", "1d"])
}
