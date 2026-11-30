import Foundation
import RecallKit
import RecallStorage

/// The database `recall transcribe --chunk-seconds` saves into.
///
/// With `--save` it is the real database in the data folder. Without it, it
/// is a new database in a temporary folder with a key that only lives in
/// memory, so trying the chunked path touches neither your recordings nor
/// the Keychain. `remove()` deletes that temporary folder.
struct ScratchDatabase {
    let database: RecallDatabase
    private let temporaryFolder: URL?

    init(saveTo dataDirectory: URL?) throws {
        if let dataDirectory {
            database = try RecallDatabase.open(in: dataDirectory)
            temporaryFolder = nil
        } else {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("recall-transcribe-\(UUID().uuidString)")
            database = try RecallDatabase.open(in: folder, keyStore: InMemoryKeyStore())
            temporaryFolder = folder
        }
    }

    func remove() {
        if let temporaryFolder {
            try? FileManager.default.removeItem(at: temporaryFolder)
        }
    }
}
