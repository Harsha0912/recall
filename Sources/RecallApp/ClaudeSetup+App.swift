import Foundation
import RecallKit

extension ClaudeSetup {
    static func forThisApp(
        dataDirectory: URL,
        marked: Bool = VerificationLaunch.marked,
        executable: () -> URL = {
            Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall")
        }
    ) -> ClaudeSetup? {
        guard !marked else { return nil }
        return ClaudeSetup(recall: executable(), dataDirectory: dataDirectory)
    }

    func connectFromApp(
        replacing reviewed: ClaudeEntry?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ClaudeConnection {
        let folders = Self.usualFolders(
            path: environment["PATH"],
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        guard let claude = Self.findClaude(in: folders) else { return .failed(127) }
        return connect(
            using: claude,
            environment: environment,
            output: .nullDevice,
            mayReplace: { $0 == reviewed }
        )
    }
}

extension ClaudeConnection {
    var welcomeNote: String {
        switch self {
        case .added:
            return "Added to Claude Code. Start a new session. No answer checked yet."
        case .alreadyConnected:
            return "Claude Code already has this entry. No answer checked yet."
        case .different(let entry):
            return "Claude Code already has a different Recall entry. Nothing was changed. "
                + "\(entry.summary) Replace it only if you no longer need it."
        case .unreadable:
            return "Recall couldn’t read Claude Code’s settings, so nothing was changed."
        case .failed:
            return "Setup couldn’t finish. For a new entry only, select the command "
                + "below, then Control-click and choose Copy for Terminal."
        case .restored(_, let copy):
            guard let copy else {
                return "The entry couldn’t be replaced, so your old one is still there."
            }
            return "Claude Code’s Recall entry isn’t the one Recall asked for. "
                + "Your old one is saved in \(copy.path)."
        case .lost(_, let copy):
            return "Recall couldn’t confirm that Claude Code still has a Recall entry. "
                + "If it’s missing, put your old one back in Terminal with: "
                + ClaudeConnection.restoreCommand(name: ClaudeSetup.serverName, copy: copy)
        }
    }
}
