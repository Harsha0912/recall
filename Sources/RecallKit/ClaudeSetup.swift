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

    private var customFolder: String? {
        let standard = RecallConfig.defaultDataDirectory.standardizedFileURL.path
        let folder = dataDirectory.standardizedFileURL.path
        return folder == standard ? nil : folder
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
