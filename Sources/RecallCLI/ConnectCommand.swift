import ArgumentParser
import Foundation
import RecallKit

struct ConnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "connect",
        abstract: "Add Recall as an MCP server for Claude Code or Codex."
            + " With --visual, set up screen images for Claude Code, T3 Code or Codex."
    )

    enum Client: String, ExpressibleByArgument {
        case claude, codex, t3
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

    @Flag(
        help: ArgumentHelp(
            "Set up Recall's screen image relay for Claude Code, T3 Code or Codex instead. "
                + "Choose full image access in Recall to share eligible images without a prompt. "
                + "Codex setup is user-wide and includes text history without image review."
        )
    )
    var visual = false

    @Flag(
        help: ArgumentHelp(
            "With --visual, remove the screen image setup and refuse its sessions. "
                + "For Codex, this removes the matching recall-visual entry and its tool settings."
        )
    )
    var revoke = false

    @OptionGroup var data: DataOptions

    func validate() throws {
        if promptHook, visual {
            throw ValidationError("--prompt-hook does not apply to --visual.")
        }
        if promptHook, client != .claude {
            throw ValidationError("--prompt-hook works only with --client claude.")
        }
        if client == .t3, !visual {
            throw ValidationError("--client t3 works only with --visual.")
        }
        if revoke, !visual {
            throw ValidationError("--revoke works only with --visual.")
        }
    }

    var visualKind: VisualClientKind? {
        guard visual else { return nil }
        switch client {
        case .claude: return .claudeCode
        case .t3: return .t3
        case .codex: return .codex
        }
    }

    func run() throws {
        guard let recall = Self.recall(beside: Bundle.main.executableURL) else {
            print("Could not find this recall's own path.")
            throw ExitCode.failure
        }
        if let kind = visualKind {
            try runVisual(kind, recall: recall)
            return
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

    func runVisual(
        _ kind: VisualClientKind,
        recall: URL,
        relay: Bool = Self.relayAvailable,
        path: String? = ProcessInfo.processInfo.environment["PATH"],
        signedForImages: () -> Bool = { (try? PeerPolicy.recall()) != nil }
    ) throws {
        let store = VisualRegistrations(dataDirectory: data.directory)
        let codex = CodexSetup(recall: recall, dataDirectory: data.directory)
        if revoke {
            let removed = try store.revoke(kind)
            print(Self.revokeNote(kind, removed: removed != nil))
            switch kind {
            case .t3:
                break
            case .claudeCode:
                let claude = Self.findClaude(path: path)
                if claude.flatMap({ try? VisualLaunch.disconnectClaude(using: $0) }) != 0 {
                    print(Self.claudeLeftover)
                }
            case .codex:
                print(Self.codexCleanupNote(codex.disconnectVisual(removed, path: path)))
            }
            return
        }
        guard relay else {
            print(Self.unavailableNote)
            throw ExitCode.failure
        }
        guard signedForImages() else {
            print(Self.unsignedNote)
            throw ExitCode.failure
        }
        if !Self.isInsideApp(recall) {
            print("Note: \(recall.path) is not the recall inside Recall.app. Recall refuses")
            print("screen image sessions from any other copy.")
        }
        func registeredLaunch() throws -> VisualLaunch {
            VisualLaunch(
                recall: recall,
                dataDirectory: data.directory,
                registration: try store.register(kind, now: Date())
            )
        }
        switch kind {
        case .t3:
            let entry = try registeredLaunch().t3Entry
            print("Add this MCP server in T3 Code, scoped to one project:")
            print(entry)
        case .claudeCode:
            let launch = try registeredLaunch()
            guard let claude = Self.findClaude(path: path) else {
                print("Claude Code's `claude` command is not on your PATH. Run this yourself:")
                print(launch.claudeCommand)
                throw ExitCode.failure
            }
            print("Running: \(launch.claudeCommand)")
            fflush(stdout)
            let status = try launch.connectClaude(using: claude)
            guard status == 0 else {
                print("`claude mcp add` failed. Its message above says why.")
                throw ExitCode(status)
            }
        case .codex:
            try codex.connectVisual(path: path, now: Date())
        }
        print(Self.visualNote(kind))
    }

    static let unsignedNote =
        "This copy can share text, but its signature does not support screen images. "
        + "For images, build Recall with an Apple Development identity and run the command "
        + "inside that app. No setup was changed."

    static let unavailableNote =
        "Screen images aren't available in this copy of Recall yet, so nothing was set up. "
        + "Your other AI app settings are unchanged."

    static func visualNote(_ kind: VisualClientKind) -> String {
        let note =
            "Screen images stay off until you turn them on in Recall. Connect \(kind.displayName), "
            + "then choose Allow Full Access in its row of Recall's AI Apps settings to share "
            + "recorded screens without prompts. "
            + "Otherwise, you review each image request in Recall."
        switch kind {
        case .claudeCode, .t3:
            return note
        case .codex:
            return "Start a new Codex session to use it. " + note + " "
                + VisualLaunch.codexTextAccess
        }
    }

    static func revokeNote(_ kind: VisualClientKind, removed: Bool) -> String {
        guard removed else { return "No screen image setup for \(kind.displayName) was found." }
        switch kind {
        case .t3:
            return
                "Removed. Recall now refuses T3 Code screen image sessions, including open sessions. Also remove the \(VisualLaunch.serverName) server from T3 Code's MCP settings."
        case .claudeCode:
            return
                "Removed. Recall now refuses Claude Code screen image sessions, including open sessions."
        case .codex:
            return
                "Removed. Recall now refuses Codex screen image sessions, including open sessions."
        }
    }

    static func codexCleanupNote(_ cleanup: CodexSetup.VisualCleanup) -> String {
        let name = VisualLaunch.serverName
        switch cleanup {
        case .removed:
            return "Removed \(name) from Codex."
        case .notListed:
            return "Codex lists no \(name) server."
        case .leftAlone:
            return "Recall couldn’t confirm removal from Codex. Check `codex mcp get \(name)`. "
                + "Only if it belongs to this setup, run `codex mcp remove \(name)`."
        }
    }

    static var relayAvailable: Bool {
        RecallCommand.configuration.subcommands.contains {
            $0.configuration.commandName == VisualLaunch.subcommand.first
        }
    }

    static let claudeLeftover =
        "If Claude Code still lists \(VisualLaunch.serverName), run: "
        + "claude mcp remove --scope user \(VisualLaunch.serverName)"

    static func promptHookNote(_ added: Bool) -> String {
        if added {
            return "Added a UserPromptSubmit hook that adds up to 3 screen hits to a prompt "
                + "that clearly asks about something you saw. Run `recall connect` without "
                + "--prompt-hook to remove it."
        }
        return "The Recall prompt hook is off. Add --prompt-hook to turn it on."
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
