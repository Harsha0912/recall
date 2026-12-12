import Foundation
import RecallKit

extension ClaudeSetup {
    static func forThisApp(dataDirectory: URL) -> ClaudeSetup {
        ClaudeSetup(
            recall: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/recall"),
            dataDirectory: dataDirectory
        )
    }
}
