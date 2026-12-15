import Foundation

package enum DriveTransfer: Error, CustomStringConvertible {
    case busy
    case unavailable

    package var description: String {
        switch self {
        case .busy: "A Google Drive transfer is still running. Try again when it finishes."
        case .unavailable: "Recall could not coordinate Google Drive transfers."
        }
    }

    package static func begin(in directory: URL) throws -> FileHandle {
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw Self.unavailable
        }
        let path = directory.appendingPathComponent("google-drive-transfer.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw Self.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = stat()
        var entry = stat()
        guard fstat(fd, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
            opened.st_nlink == 1, opened.st_uid == geteuid()
        else { throw Self.unavailable }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw errno == EWOULDBLOCK ? Self.busy : Self.unavailable
        }
        guard lstat(path, &entry) == 0, entry.st_dev == opened.st_dev,
            entry.st_ino == opened.st_ino
        else { throw Self.unavailable }
        return handle
    }
}
