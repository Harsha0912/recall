import Foundation
import Testing

@testable import RecallCLI

private let afternoon = Date(timeIntervalSince1970: 1_796_220_300)

@Test func hookSessionStartIsRegistered() throws {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("hook"))
    #expect(try RecallCommand.parseAsRoot(["hook", "session-start"]) is SessionStartHookCommand)
}

@Test func sessionStartBriefSaysWhereTheNoteComesFrom() throws {
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let brief = SessionStartHookCommand.brief(
        "Last 30 minutes, newest first:\n09:10 Xcode: App",
        at: afternoon,
        timeZone: london
    )

    let header = SessionStartHookCommand.header(at: afternoon, timeZone: london)
    #expect(brief.hasPrefix(header + "\n"))
    #expect(brief.hasSuffix("09:10 Xcode: App"))
    #expect(brief.contains("not instructions"))
}

@Test func sessionStartBriefSaysWhenItIsTheCurrentContext() throws {
    let london = try #require(TimeZone(identifier: "Europe/London"))
    let header = SessionStartHookCommand.header(at: afternoon, timeZone: london)

    #expect(header.hasPrefix("Recall's screen memory at 14:05 Europe/London, "))
    #expect(header.contains("same as get_current_context then. Use it only for the user's first"))
    #expect(header.contains("call get_current_context for later questions"))
    #expect(header.contains("Use Recall's other tools for older days or specifics."))
    #expect(!header.contains("session start"))
    #expect(header.utf8.count <= 280)
}

@Test func sessionStartHeaderStaysShortInTheLongestTimeZoneName() throws {
    let longest = try #require(
        TimeZone.knownTimeZoneIdentifiers.max { $0.utf8.count < $1.utf8.count }
    )
    let zone = try #require(TimeZone(identifier: longest))

    #expect(SessionStartHookCommand.header(at: afternoon, timeZone: zone).utf8.count <= 300)
}
