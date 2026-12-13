import Darwin
import Foundation

struct ProfileFile {
    private static let maximumBytes = 4_194_304
    let url: URL

    init(url: URL) {
        if url.path.hasPrefix("/var/") || url.path.hasPrefix("/tmp/") {
            self.url = URL(fileURLWithPath: "/private" + url.path)
        } else {
            self.url = url
        }
    }

    func read() throws -> Data? {
        try read(relativeTo: AT_FDCWD, path: url.path)
    }

    private func read(relativeTo directory: Int32, path: String) throws -> Data? {
        let fd = openat(directory, path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw AISetupError.unsafe
        }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_nlink == 1, info.st_uid == geteuid(), info.st_size <= Self.maximumBytes
        else { throw AISetupError.unsafe }
        return try file.readToEnd() ?? Data()
    }

    func replace(_ previous: Data?, with data: Data?) throws {
        let folder = url.deletingLastPathComponent()
        guard try read() == previous else { throw AISetupError.changed }
        if let data {
            guard data.count <= Self.maximumBytes else { throw AISetupError.unsafe }
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else if previous == nil {
            return
        }
        let parent = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw AISetupError.unsafe }
        defer { close(parent) }
        let name = url.lastPathComponent
        guard let data else {
            guard try read(relativeTo: parent, path: name) == previous,
                unlinkat(parent, name, 0) == 0
            else { throw AISetupError.changed }
            return
        }
        let temp = ".recall-\(UUID().uuidString)"
        let fd = openat(
            parent,
            temp,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,
            0o600
        )
        guard fd >= 0 else { throw AISetupError.unsafe }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { unlinkat(parent, temp, 0) }
        try file.write(contentsOf: data)
        try file.close()
        let flags = UInt32(RENAME_NOFOLLOW_ANY) | (previous == nil ? UInt32(RENAME_EXCL) : 0)
        guard try read(relativeTo: parent, path: name) == previous,
            renameatx_np(parent, temp, parent, name, flags) == 0
        else { throw AISetupError.changed }
    }
}
