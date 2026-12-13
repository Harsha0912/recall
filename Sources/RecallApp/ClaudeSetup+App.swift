import Foundation
import RecallKit

extension ClaudeSetup {
    static func forThisApp(dataDirectory: URL) -> ClaudeSetup {
        ClaudeSetup(
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            dataDirectory: dataDirectory
        )
    }

    func connectFromApp() -> Bool {
        let folders = Self.usualFolders(
            path: ProcessInfo.processInfo.environment["PATH"],
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        guard let claude = Self.findClaude(in: folders) else { return false }
        return (try? connect(using: claude, output: .nullDevice)) == 0
    }
}
