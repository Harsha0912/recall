import Testing

@testable import RecallCLI

@Test func digestIsACommandThatTakesADayAndForce() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    #expect(names.contains("digest"))

    let command = try DigestCommand.parse(["--day", "2026-12-11", "--force"])
    #expect(command.day == "2026-12-11")
    #expect(command.force)
    #expect(try DigestCommand.parse([]).day == nil)
}

@Test(arguments: ["yesterday", "2026-02-30", "../../etc"])
func digestRefusesADayThatIsNotADay(day: String) {
    #expect(throws: (any Error).self) { try DigestCommand.parse(["--day", day]) }
}
