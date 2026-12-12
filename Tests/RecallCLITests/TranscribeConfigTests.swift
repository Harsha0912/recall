import RecallCore
import Testing

@testable import RecallCLI

private let multilingualConfig = RecallConfig(
    transcriptionTier: .heavy,
    audio: AudioSettings(multilingual: true)
)

@Test func pendingUsesConfigWhenNoFlagIsGiven() throws {
    let command = try TranscribeCommand.parse(["--pending"])

    let speech = command.speechChoice(config: multilingualConfig)

    #expect(speech.tier == .heavy)
    #expect(speech.multilingual)
}

@Test func aFlagOnTheCommandLineWinsOverConfig() throws {
    let command = try TranscribeCommand.parse(["--pending", "--tier", "light", "--no-multilingual"])

    let speech = command.speechChoice(config: multilingualConfig)

    #expect(speech.tier == .light)
    #expect(!speech.multilingual)
}

@Test func withoutAConfigFileTheDefaultsApply() throws {
    let command = try TranscribeCommand.parse(["--pending"])

    let speech = command.speechChoice(config: RecallConfig())

    #expect(speech.tier == .auto)
    #expect(!speech.multilingual)
}
