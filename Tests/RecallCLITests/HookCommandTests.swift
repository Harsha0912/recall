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

@Test func sessionStartPassesTheFolderClaudeCodeOpenedIn() {
    let input = Data(#"{"session_id":"s","cwd":"/Users/me/code/recall","source":"startup"}"#.utf8)

    #expect(SessionStartHookCommand.folder(in: input) == "/Users/me/code/recall")
}

@Test func sessionStartWithoutAFolderAsksForTheGeneralNote() {
    let tooLong = #"{"cwd":"/"# + String(repeating: "a", count: 1_000) + #""}"#
    for input in ["", "not json", #"{"source":"startup"}"#, #"{"cwd":7}"#, tooLong] {
        #expect(SessionStartHookCommand.folder(in: Data(input.utf8)) == nil)
    }
}
