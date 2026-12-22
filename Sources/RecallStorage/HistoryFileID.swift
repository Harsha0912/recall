import Darwin

package struct HistoryFileID: Equatable, Sendable {
    private let device: Int32
    private let inode: UInt64

    package init?(path: String) {
        self.init(path, in: AT_FDCWD)
    }

    package init?(_ name: String, in directory: Int32) {
        var info = stat()
        guard fstatat(directory, name, &info, 0) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}
