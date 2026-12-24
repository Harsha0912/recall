import ArgumentParser
import Testing

@testable import RecallCLI

@Test func aMistypedCommandNamesTheCloseOne() throws {
    let pause = try #require(CommandHint.message(for: ["pasue"]))
    #expect(pause.contains("There is no recall pasue command."))
    #expect(pause.contains("  recall pause  "))
    #expect(!pause.contains("  recall resume  "))
    let audio = try #require(CommandHint.message(for: ["audio", "exprot"]))
    #expect(audio.contains("  recall audio export  "))
}

@Test func aCommandFromAnotherPlaceSaysWhereItLives() throws {
    let export = try #require(CommandHint.message(for: ["export", "--last", "2h"]))
    #expect(export.contains("  recall audio export  "))
    #expect(export.contains(AudioExportCommand.configuration.abstract))
}

@Test func anUnknownCommandPointsToHelpWithoutGuessing() throws {
    for word in ["quarterly", "xy", String(repeating: "pause", count: 50)] {
        let hint = try #require(CommandHint.message(for: [word]))
        #expect(!hint.contains("Did you mean"))
        #expect(hint.contains("recall --help"))
        #expect(hint.count < 140)
    }
    let odd = try #require(CommandHint.message(for: ["a\u{1B}[31mb"]))
    #expect(!odd.contains("\u{1B}"))
}

@Test func commandsThatWorkGetNoHint() {
    let working: [[String]] = [
        [], ["--help"], ["--version"], ["help", "pasue"], ["pause"], ["search", "pasue"],
        ["transcript", "anything"], ["audio"], ["audio", "export", "x"], ["server", "on"],
        ["update", "run"],
    ]
    for arguments in working {
        #expect(CommandHint.message(for: arguments) == nil, "\(arguments)")
    }
    for command in RecallCommand.configuration.subcommands {
        let name = command.configuration.commandName ?? ""
        #expect(!name.isEmpty)
        #expect(CommandHint.message(for: [name]) == nil, "\(name)")
    }
}

@Test func theRetentionHelpNamesVideoAudioAndText() {
    let help = RecallCommand.helpMessage(for: RetentionCommand.self)
    for kind in ["video", "audio", "text"] {
        #expect(help.contains(kind), "\(kind)")
    }
}

@Test func hiddenCommandsAreNeverSuggested() throws {
    let hint = try #require(CommandHint.message(for: ["updat"]))
    #expect(!hint.contains("  recall update  "))
}

@Test func distanceCountsASwapAsOneMistake() {
    #expect(CommandHint.distance("pasue", "pause") == 1)
    #expect(CommandHint.distance("pause", "pause") == 0)
    #expect(CommandHint.distance("", "ui") == 2)
}

@Test func helpAndVersionStillWorkAfterAnUnknownWord() {
    for arguments in [
        ["export", "--help"], ["server", "start", "--help"], ["foo", "--version"], ["foo", "-h"],
    ] {
        #expect(CommandHint.message(for: arguments) != nil)
        #expect(CommandHint.afterFailing(arguments) == nil, "\(arguments)")
    }
    #expect(CommandHint.afterFailing(["pasue"])?.contains("recall pause") == true)
    #expect(CommandHint.afterFailing(["pause"]) == nil)
}

@Test func everyCommandHasANameForItsHint() {
    func check(_ command: any ParsableCommand.Type) {
        #expect(command.configuration.commandName?.isEmpty == false, "\(command)")
        for child in command.configuration.subcommands { check(child) }
    }
    check(RecallCommand.self)
}
