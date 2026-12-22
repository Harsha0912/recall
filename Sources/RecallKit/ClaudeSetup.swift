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

    public static let serverName = "recall"

    public var command: String {
        var parts = ["claude mcp add --scope user \(Self.serverName)"]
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

    package static func quoted(_ text: String) -> String {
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

    public func connect(
        using claude: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        output: FileHandle? = nil,
        mayReplace: (ClaudeEntry) -> Bool = { _ in false }
    ) -> ClaudeConnection {
        ClaudeEntryChange(
            name: Self.serverName,
            claude: claude,
            environment: environment,
            output: output
        ).connect(adding: arguments, matches: matches, mayReplace: mayReplace)
    }

    func matches(_ entry: ClaudeEntry) -> Bool {
        var variables = entry.variables
        let folder = variables.removeValue(forKey: "RECALL_DATA_DIR")
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let standard = RecallConfig.defaultDataDirectory.standardizedFileURL.path
        return entry.runs(recall.path, ["mcp"]) && variables.isEmpty
            && (folder == standard ? nil : folder) == customFolder
    }

    static func environment(
        for claude: URL,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        var environment = base
        environment["PATH"] = ([claude.deletingLastPathComponent().path] + [environment["PATH"]])
            .compactMap { $0 }.joined(separator: ":")
        return environment
    }
}
