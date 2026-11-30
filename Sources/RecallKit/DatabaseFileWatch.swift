import Foundation
import RecallStorage

/// Notices when `recall.db` is deleted or replaced while the app has it
/// open, for example when you delete the data folder to wipe it.
///
/// SQLite keeps writing to a deleted file, so every insert still works and
/// the menu would keep saying "recording" while everything is lost at quit.
/// The app checks this every few seconds and stops with an error instead.
/// It compares the file's device and inode numbers with those at open.
public struct DatabaseFileWatch: Sendable {
    private let path: String
    private let identity: FileIdentity

    /// Nil when there is no database file to watch.
    public init?(dataDirectory: URL) {
        path = dataDirectory.appendingPathComponent(RecallDatabase.fileName).path
        guard let identity = FileIdentity(path: path) else { return nil }
        self.identity = identity
    }

    /// False once the file is gone or another file took its place.
    public func isStillThere() -> Bool {
        FileIdentity(path: path) == identity
    }
}

/// The device and inode numbers of a file: the same pair means the same file.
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
