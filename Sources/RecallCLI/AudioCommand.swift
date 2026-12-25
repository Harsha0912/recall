import ArgumentParser

struct AudioCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Record a short audio test, or export a saved clip to listen to.",
        subcommands: [AudioRecordCommand.self, AudioExportCommand.self]
    )
}
