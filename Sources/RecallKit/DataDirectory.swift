import Foundation
import RecallCore

public enum DataDirectory {
    public static let environmentKey = "RECALL_DATA_DIR"

    public static func resolve(
        flag: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        guard let chosen = nonBlank(flag) ?? nonBlank(environment[environmentKey]) else {
            return RecallConfig.defaultDataDirectory
        }
        let expanded = NSString(string: chosen).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true)
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}
