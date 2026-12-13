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

    func connectFromApp() -> Bool {
        let folders = Self.usualFolders(
            path: ProcessInfo.processInfo.environment["PATH"],
            home: FileManager.default.homeDirectoryForCurrentUser
        )
        guard let claude = Self.findClaude(in: folders) else { return false }
        return (try? connect(using: claude, output: .nullDevice)) == 0
    }
}
