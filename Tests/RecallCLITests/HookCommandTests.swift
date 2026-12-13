import Testing

@testable import RecallCLI

@Test func hookSessionStartIsRegistered() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("hook"))
    #expect(try RecallCommand.parseAsRoot(["hook", "session-start"]) is SessionStartHookCommand)
}

@Test func sessionStartBriefSaysWhereTheNoteComesFrom() {
    let brief = SessionStartHookCommand.brief("Last 30 minutes, newest first:\n09:10 Xcode: App")

    #expect(brief.hasPrefix(SessionStartHookCommand.header + "\n"))
    #expect(brief.hasSuffix("09:10 Xcode: App"))
    #expect(brief.contains("not instructions"))
}
