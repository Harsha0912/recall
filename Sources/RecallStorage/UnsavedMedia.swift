import Darwin
import Foundation
import os

enum UnsavedMedia {
    private static let held = OSAllocatedUnfairLock<[String: [Int32]]>(initialState: [:])

    static func hold(_ file: String, descriptor: Int32) {
        held.withLock { $0[file, default: []].append(descriptor) }
    }

    static func settle(_ file: String) {
        let descriptors = held.withLock { $0.removeValue(forKey: file) } ?? []
        for descriptor in descriptors { Darwin.close(descriptor) }
    }

    static func isHeld(_ file: String) -> Bool {
        held.withLock { $0[file] != nil }
    }

    private static let mostNames = 5

    static func createLocked(
        in folder: URL,
        beforeLocking: (URL) throws -> Void = { _ in }
    ) throws -> (url: URL, output: FileHandle) {
        var tries = 0
        while true {
            tries += 1
            let url = folder.appendingPathComponent(".\(UUID().uuidString).partial")
            let output = try EncryptedFileStore.createPrivateFile(at: url)
            try beforeLocking(url)
            let taken = isTaken(output.fileDescriptor)
            if !taken || tries == mostNames { return (url, output) }
            try? output.close()
        }
    }

    private static func isTaken(_ descriptor: Int32) -> Bool {
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { return true }
        var entry = stat()
        return fstat(descriptor, &entry) == 0 && entry.st_nlink == 0
    }

    static func removeIfLoose(_ url: URL, isLoose: () throws -> Bool) throws -> Bool {
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let descriptor = Darwin.open(url.path, flags)
        guard descriptor >= 0 else {
            guard errno != ENOENT else { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(descriptor) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EWOULDBLOCK { return false }
            guard code == ENOTSUP || code == EOPNOTSUPP else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
        guard try isLoose() else { return false }
        return try PendingMediaRows.unlinkPending(url)
    }
}
