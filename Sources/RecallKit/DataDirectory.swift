import Foundation
import RecallCore

public enum DataDirectory {
    public static let environmentKey = "RECALL_DATA_DIR"

    public static func resolve(
        flag: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let chosen = flag ?? environment[environmentKey]
        guard let chosen, !chosen.isEmpty else {
            return RecallConfig.defaultDataDirectory
        }
        let expanded = NSString(string: chosen).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }
}
