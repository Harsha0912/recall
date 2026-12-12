import ArgumentParser
import Foundation
import RecallKit

struct DataOptions: ParsableArguments {
    @Option(
        help: ArgumentHelp(
            "Folder that holds the database. Defaults to RECALL_DATA_DIR, then "
                + "~/Library/Application Support/Recall, or ~/Recall if it already holds "
                + "a history.",
            valueName: "path"
        )
    )
    var dataDir: String?

    var directory: URL {
        DataDirectory.resolve(flag: dataDir)
    }
}
