import Foundation
import RecallCore

/// Works out which folder holds the database.
///
/// Tests and experiments set `RECALL_DATA_DIR` or pass `--data-dir`, so they
/// never write into the real `~/Recall`.
public enum DataDirectory {
    public static let environmentKey = "RECALL_DATA_DIR"

    /// The `--data-dir` flag wins, then `RECALL_DATA_DIR`, then `~/Recall`.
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
