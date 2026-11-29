import ArgumentParser
import Foundation
import RecallKit

/// The `--data-dir` option, shared by every command that reads the database.
struct DataOptions: ParsableArguments {
    @Option(
        help: ArgumentHelp(
            "Folder that holds the database. Defaults to RECALL_DATA_DIR, then ~/Recall.",
            valueName: "path"
        )
    )
    var dataDir: String?

    var directory: URL {
        DataDirectory.resolve(flag: dataDir)
    }
}
