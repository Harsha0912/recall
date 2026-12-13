import ArgumentParser
import Foundation
import RecallKit

struct ConnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Add Recall to Claude Code by running `claude mcp add` for you."
    )

    @OptionGroup var data: DataOptions

    func run() throws {
        guard let recall = Self.recall(beside: Bundle.main.executableURL) else {
            print("Could not find this recall's own path.")
            throw ExitCode.failure
        }
        let setup = ClaudeSetup(recall: recall, dataDirectory: data.directory)
        if !Self.isInsideApp(recall) {
            print("Note: \(recall.path) is not the recall inside Recall.app, so Claude may get")
            print("a Keychain prompt. Run Recall.app's own recall to connect that one instead.")
        }
        let path = ProcessInfo.processInfo.environment["PATH"]
        guard let claude = Self.findClaude(path: path) else {
            print("Claude Code's `claude` command is not on your PATH. Install Claude Code,")
            print("or run this yourself:")
            print(setup.command)
            throw ExitCode.failure
        }
        print("Running: \(setup.command)")
        fflush(stdout)
        let status = try setup.connect(using: claude)
        guard status == 0 else {
            print("`claude mcp add` failed. Its message above says why.")
            throw ExitCode(status)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let settings = ClaudeSetup.settingsFile(home: home)
        do {
            try setup.installHook(in: settings)
            print("Added a SessionStart hook to \(settings.path), so each new session starts")
            print("with a short note of what you were doing.")
        } catch {
            print("Could not add the SessionStart hook to \(settings.path): \(error)")
            print("The MCP tools still work.")
        }
        print("Done. Start a new Claude Code session and ask it what you worked on today.")
        print("Then `recall status --claude` shows whether it asked Recall.")
    }

    static func findClaude(path: String?) -> URL? {
        ClaudeSetup.findClaude(in: (path ?? "").split(separator: ":").map(String.init))
    }

    static func recall(beside executable: URL?) -> URL? {
        executable.map {
            $0.resolvingSymlinksInPath()
                .deletingLastPathComponent()
                .appendingPathComponent("recall")
        }
    }

    static func isInsideApp(_ recall: URL) -> Bool {
        recall.path.hasSuffix(".app/Contents/MacOS/recall")
    }
}
