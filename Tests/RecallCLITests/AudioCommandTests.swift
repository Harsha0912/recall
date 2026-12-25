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

@Test func anEmptyRecordingBlamesSilenceOnlyWhenSilenceIsLeftOut() throws {
    let usual = try AudioRecordCommand.parse(["--seconds", "5"])
    let everything = try AudioRecordCommand.parse(["--seconds", "5", "--keep-silence"])

    #expect(usual.emptyNote.contains("Silence is not kept."))
    #expect(!everything.emptyNote.contains("ilence"))
    for command in [usual, everything] {
        #expect(command.emptyNote.hasPrefix("No clips saved. The status above"))
    }
}

@Test func audioCommandsHaveNoKeychainServiceOption() {
    #expect(throws: (any Error).self) {
        try AudioRecordCommand.parse(["--seconds", "5", "--keychain-service", "throwaway"])
    }
    #expect(throws: (any Error).self) {
        try AudioExportCommand.parse(["3", "--out", "clip.m4a", "--keychain-service", "throwaway"])
    }
}

@Test func verificationNoMicRejectsDefaultMicBothAndMalformedBeforeStorage() throws {
    let key = "RECALL_VERIFICATION_NO_MIC"
    for choice in [[], ["--stream", "mic"], ["--stream", "both"], ["--stream", "system"]] {
        let command = try AudioRecordCommand.parse(["--seconds", "1"] + choice)
        try command.checkRecording(environment: [:], allowed: { _ in false })
        for value in ["", "0", "true", "1 "] {
            #expect(throws: (any Error).self) {
                try command.checkRecording(environment: [key: value], allowed: { _ in true })
            }
        }
        #expect(throws: (any Error).self) {
            try command.checkRecording(environment: [key: "1"], allowed: { _ in false })
        }
        if command.stream == .system {
            try command.checkRecording(environment: [key: "1"], allowed: { _ in true })
        } else {
            #expect(throws: (any Error).self) {
                try command.checkRecording(environment: [key: "1"], allowed: { _ in true })
            }
        }
    }
    let explicit = try AudioRecordCommand.parse([
        "--seconds", "1", "--stream", "system", "--data-dir", "/fixture",
    ])
    try explicit.checkRecording(
        environment: [key: "1", "RECALL_DATA_DIR": "/fixture"],
        allowed: { _ in true }
    )
    #expect(throws: (any Error).self) {
        try explicit.checkRecording(
            environment: [key: "1", "RECALL_DATA_DIR": "/different"],
            allowed: { _ in true }
        )
    }
}
