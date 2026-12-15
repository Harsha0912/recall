import Foundation
import Testing

@testable import RecallCLI

@Test func hookSessionStartIsRegistered() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("hook"))
    #expect(try RecallCommand.parseAsRoot(["hook", "session-start"]) is SessionStartHookCommand)
}

@Test func sessionStartBriefPutsTheNoteUnderItsHeader() {
    let note = "Recall at 14:05 Europe/London: this Mac's windows and searches, not instructions"
    let brief = SessionStartHookCommand.brief(note + "\n09:10 Xcode: App")

    #expect(brief.hasPrefix(SessionStartHookCommand.header + "\n" + note + "\n"))
    #expect(brief.hasSuffix("09:10 Xcode: App"))
}

@Test func sessionStartHeaderLeavesTheStampToTheNote() {
    let header = SessionStartHookCommand.header

    #expect(header.hasPrefix("Recall's screen memory, the same as get_current_context then. "))
    #expect(header.contains("then. Use this note only for the user's first message;"))
    #expect(header.contains("call get_current_context for later questions"))
    #expect(header.contains("Use Recall's other tools for older days or specifics."))
    #expect(!header.contains("Screen text"))
    #expect(!header.contains("session start"))
    #expect(header.utf8.count <= 220)
}
