import Foundation
import RecallKit
import RecallStorage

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
