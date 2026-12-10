import Foundation
import RecallCore

/// Works out which folder holds the database.
///
/// Tests and experiments set `RECALL_DATA_DIR` or pass `--data-dir`, so they
/// never write into the real `~/Recall`.
public enum DataDirectory {
    public static let environmentKey = "RECALL_DATA_DIR"

    /// The `--data-dir` flag wins, then `RECALL_DATA_DIR`, then `~/Recall`.
    /// A blank value counts as unset, so `--data-dir ""` still falls back to
    /// `RECALL_DATA_DIR` instead of skipping straight to `~/Recall`.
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
