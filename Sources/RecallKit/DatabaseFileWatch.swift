import Foundation
import RecallStorage

public struct DatabaseFileWatch: Sendable {
    private let path: String
    private let identity: FileIdentity

    public init?(dataDirectory: URL) {
        path = dataDirectory.appendingPathComponent(RecallDatabase.fileName).path
        guard let identity = FileIdentity(path: path) else { return nil }
        self.identity = identity
    }

    public func isStillThere() -> Bool {
        FileIdentity(path: path) == identity
    }
}

private struct FileIdentity: Equatable, Sendable {
    var device: UInt64
    var inode: UInt64

    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = UInt64(info.st_dev)
        inode = UInt64(info.st_ino)
    }
}
