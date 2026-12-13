import Foundation
import RecallStorage

func openManyDatabasesAtOnce(in folder: URL, count: Int) {
    DispatchQueue.concurrentPerform(iterations: count) { index in
        do {
            let own = folder.appendingPathComponent("\(getpid())-\(index)")
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            _ = try RecallDatabase(
                databaseURL: own.appendingPathComponent(RecallDatabase.fileName),
                keyStore: InMemoryKeyStore()
            )
        } catch {
            print("error: \(error)")
            exit(1)
        }
    }
}
