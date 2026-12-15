import ArgumentParser
import Foundation
import RecallKit

struct ConnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Add Recall as an MCP server for Claude Code or Codex."
    )

    enum Client: String, ExpressibleByArgument {
        case claude, codex
    }

    @Option(help: "Assistant to connect. Its model may receive private Recall results.")
    var client: Client = .claude

    @Flag(
        help: ArgumentHelp(
            "Also add a Claude Code UserPromptSubmit hook that adds up to 3 screen hits to "
                + "a prompt that clearly asks about something you saw. Off unless given."
        )
    )
    var promptHook = false

    @OptionGroup var data: DataOptions

    func validate() throws {
        if promptHook, client != .claude {
            throw ValidationError("--prompt-hook works only with --client claude.")
        }
    }

    func run() throws {
        guard let recall = Self.recall(beside: Bundle.main.executableURL) else {
            print("Could not find this recall's own path.")
            throw ExitCode.failure
        }
        if !Self.isInsideApp(recall) {
            let assistant = client == .claude ? "Claude" : "Codex"
            print(
                "Note: \(recall.path) is not the recall inside Recall.app, so \(assistant) may get"
            )
            print("a Keychain prompt. Run Recall.app's own recall to connect that one instead.")
        }
        let path = ProcessInfo.processInfo.environment["PATH"]
        if client == .codex {
            let setup = CodexSetup(recall: recall, dataDirectory: data.directory)
            try setup.connect(path: path)
            print("Recall is configured. Start a new Codex session to use it.")
            return
        }
        let setup = ClaudeSetup(recall: recall, dataDirectory: data.directory)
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
        let settings = ClaudeSetup.settingsFile(
            home: home,
            environment: ProcessInfo.processInfo.environment
        )
        do {
            try setup.installHook(in: settings, promptHook: promptHook)
            print("Added a SessionStart hook to \(settings.path), so each new session starts")
            print("with a short note of what you were doing.")
            print(Self.promptHookNote(promptHook))
        } catch {
            print("Could not add the hooks to \(settings.path): \(error)")
            print("The MCP tools still work.")
        }
        print("Done. Start a new Claude Code session and ask it what you worked on today.")
        print("Then `recall status --claude` shows whether it asked Recall.")
    }

    static func promptHookNote(_ added: Bool) -> String {
        if added {
            return "Added a UserPromptSubmit hook that adds up to 3 screen hits to a prompt "
                + "that clearly asks about something you saw. Run `recall connect` without "
                + "--prompt-hook to remove it."
        }
        return "No prompt hook: any Recall UserPromptSubmit hook was removed. "
            + "Add --prompt-hook to turn it on."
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
