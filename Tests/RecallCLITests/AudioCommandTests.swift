import Testing

@testable import RecallCLI

@Test func audioRecordAndExportAreRegistered() {
    let names = RecallCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }
    let audio = AudioCommand.configuration.subcommands.compactMap {
        $0.configuration.commandName
    }

    #expect(names.contains("audio"))
    #expect(audio == ["record", "export"])
}

@Test func recordParsesItsStreamsAndChecksTheLength() throws {
    let both = try AudioRecordCommand.parse(["--seconds", "5", "--stream", "both"])

    #expect(both.stream.streams == [.mic, .system])
    #expect(throws: (any Error).self) {
        try AudioRecordCommand.parse(["--seconds", "0"])
    }
}
