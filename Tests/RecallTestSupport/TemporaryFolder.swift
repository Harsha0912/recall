import Foundation
import RecallTestFolders

public func temporaryFolder(_ prefix: String = "recall-tests") -> URL {
    TestRunFolder.url.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
}
