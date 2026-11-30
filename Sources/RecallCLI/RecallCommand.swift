import ArgumentParser
import RecallCore

/// The `recall` command. Each subcommand lives in its own file.
///
/// It is an `AsyncParsableCommand` so subcommands such as `search` can run
/// async code. Plain `ParsableCommand` subcommands still work under it.
@main
struct RecallCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "recall",
        abstract: "Search what you have seen and heard on this Mac.",
        version: RecallVersion.current,
        subcommands: [
            SearchCommand.self,
            IndexCommand.self,
            CaptureCommand.self,
            StatusCommand.self,
            PauseCommand.self,
            ResumeCommand.self,
            CallModeCommand.self,
            DeleteCommand.self,
            RetentionCommand.self,
            AudioCommand.self,
            TranscribeCommand.self,
            TranscriptCommand.self,
            ConfigCommand.self,
            PermissionsCommand.self,
            LoginItemCommand.self,
            ServerCommand.self,
            UICommand.self,
            MCPCommand.self,
            VisualCommand.self,
            FrameCommand.self,
            VersionCommand.self,
        ]
    )
}

/// `recall version` prints the version number and nothing else, so scripts
/// can read it.
struct VersionCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "version",
        abstract: "Print the Recall version."
    )

    func run() {
        print(RecallVersion.current)
    }
}
