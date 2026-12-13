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
        let remove = Process()
        remove.executableURL = claude
        remove.arguments = ClaudeSetup.removeArguments
        remove.standardError = FileHandle.nullDevice
        remove.standardOutput = FileHandle.nullDevice
        try remove.run()
        remove.waitUntilExit()
        let process = Process()
        process.executableURL = claude
        process.arguments = setup.arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            print("`claude mcp add` failed. Its message above says why.")
            throw ExitCode(process.terminationStatus)
        }
        print("Done. Start a new Claude Code session and ask it what you worked on today.")
        print("Then `recall status --claude` shows whether it asked Recall.")
    }

    static func findClaude(path: String?) -> URL? {
        (path ?? "").split(separator: ":")
            .map { URL(fileURLWithPath: String($0)).appendingPathComponent("claude") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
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
