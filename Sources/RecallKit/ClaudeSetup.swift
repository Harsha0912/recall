import Foundation
import RecallCore

public struct ClaudeSetup: Equatable, Sendable {
    public var recall: URL
    public var dataDirectory: URL

    public init(recall: URL, dataDirectory: URL) {
        self.recall = recall
        self.dataDirectory = dataDirectory
    }

    public var arguments: [String] {
        var arguments = ["mcp", "add", "--scope", "user", "recall"]
        if let folder = customFolder {
            arguments += ["-e", "RECALL_DATA_DIR=" + folder]
        }
        return arguments + ["--", recall.path, "mcp"]
    }

    public static let removeArguments = ["mcp", "remove", "--scope", "user", "recall"]

    public var command: String {
        var parts = [
            "claude mcp remove --scope user recall 2>/dev/null;",
            "claude mcp add --scope user recall",
        ]
        if let folder = customFolder {
            parts.append("-e \(Self.quoted("RECALL_DATA_DIR=" + folder))")
        }
        parts.append("-- \(Self.quoted(recall.path)) mcp")
        return parts.joined(separator: " ")
    }

    var customFolder: String? {
        let standard = RecallConfig.defaultDataDirectory.standardizedFileURL.path
        let folder = dataDirectory.standardizedFileURL.path
        return folder == standard ? nil : folder
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}

extension ClaudeSetup {
    public static func findClaude(in folders: [String]) -> URL? {
        folders.map { URL(fileURLWithPath: $0).appendingPathComponent("claude") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    public static func usualFolders(path: String?, home: URL) -> [String] {
        (path ?? "").split(separator: ":").map(String.init)
            + [".local/bin", ".claude/local"].map { home.appendingPathComponent($0).path }
            + ["/opt/homebrew/bin", "/usr/local/bin"]
    }

    public func connect(using claude: URL, output: FileHandle? = nil) throws -> Int32 {
        try Self.replace(
            using: claude,
            remove: Self.removeArguments,
            add: arguments,
            output: output
        )
    }

    static func replace(
        using claude: URL,
        remove removal: [String],
        add addition: [String],
        output: FileHandle?
    ) throws -> Int32 {
        let remove = Process()
        remove.executableURL = claude
        remove.arguments = removal
        remove.environment = environment(for: claude)
        remove.standardError = FileHandle.nullDevice
        remove.standardOutput = FileHandle.nullDevice
        try remove.run()
        remove.waitUntilExit()
        let add = Process()
        add.executableURL = claude
        add.arguments = addition
        add.environment = remove.environment
        if let output {
            add.standardOutput = output
            add.standardError = output
        }
        try add.run()
        add.waitUntilExit()
        return add.terminationStatus
    }

    static func environment(for claude: URL) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ([claude.deletingLastPathComponent().path] + [environment["PATH"]])
            .compactMap { $0 }.joined(separator: ":")
        return environment
    }
}
