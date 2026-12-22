import Darwin
import Foundation

package enum NewFile {
    struct Calls: Sendable {
        var renameIfFree: @Sendable (String, String) -> Int32 = {
            renamex_np($0, $1, UInt32(RENAME_EXCL))
        }
        var link: @Sendable (String, String) -> Int32 = { Darwin.link($0, $1) }
        var flush: @Sendable (Int32) -> Int32 = {
            fcntl($0, F_FULLFSYNC) == 0 ? 0 : fsync($0)
        }
    }

    package static func place(_ finished: URL, at target: URL, in dataDirectory: URL) throws {
        try place(finished, at: target, in: dataDirectory, calls: Calls())
    }

    static func place(
        _ finished: URL,
        at target: URL,
        in dataDirectory: URL,
        calls: Calls,
        timeout: TimeInterval = 30
    ) throws {
        if calls.renameIfFree(finished.path, target.path) == 0 { return }
        guard errno == ENOTSUP || errno == EOPNOTSUPP else { throw lastError() }
        try flush(finished, calls)
        if calls.link(finished.path, target.path) == 0 {
            unlink(finished.path)
            return
        }
        guard errno != EEXIST else { throw lastError() }
        try ProcessLock.newFile.held(in: dataDirectory, timeout: timeout) {
            var info = stat()
            guard lstat(target.path, &info) != 0 else { throw POSIXError(.EEXIST) }
            guard errno == ENOENT, rename(finished.path, target.path) == 0 else {
                throw lastError()
            }
        }
        try? flush(target.deletingLastPathComponent(), calls)
    }

    package static func replace(
        _ target: URL,
        with finished: URL,
        in dataDirectory: URL
    ) throws {
        let values = try? target.deletingLastPathComponent().resourceValues(
            forKeys: [.volumeSupportsExclusiveRenamingKey]
        )
        guard values?.volumeSupportsExclusiveRenaming == false else {
            return try move(finished, over: target)
        }
        try flush(finished, Calls())
        try ProcessLock.newFile.held(in: dataDirectory) { try move(finished, over: target) }
    }

    private static func move(_ finished: URL, over target: URL) throws {
        guard rename(finished.path, target.path) == 0 else { throw lastError() }
    }

    private static func flush(_ url: URL, _ calls: Calls) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw lastError() }
        let result = calls.flush(descriptor)
        let error = lastError()
        close(descriptor)
        guard result == 0 else { throw error }
    }

    private static func lastError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
