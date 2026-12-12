import Foundation
import RecallCore

struct ClaudeSetup: Equatable {
    var recall: URL
    var dataDirectory: URL

    static func forThisApp(dataDirectory: URL) -> ClaudeSetup {
        ClaudeSetup(
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            dataDirectory: dataDirectory
        )
    }

    var command: String {
        var parts = ["claude mcp add --scope user recall"]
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
