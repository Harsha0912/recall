import Foundation

public func temporaryFolder(_ prefix: String = "recall-tests") -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
}
