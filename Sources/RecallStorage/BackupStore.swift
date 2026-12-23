import CryptoKit
import Darwin
import Foundation

public struct BackupFile: Hashable, Sendable {
    public var name: String
    public var bytes: Int64

    public init(name: String, bytes: Int64) {
        self.name = name
        self.bytes = bytes
    }
}

public protocol BackupStore: Sendable {
    func list() async throws -> [BackupFile]
    func put(_ file: URL, as name: String) async throws
    func get(_ name: String, to destination: URL) async throws
    func delete(_ name: String) async throws
    func requireReachable() async throws
    func requireRoom(for bytes: Int64) async throws
}

extension BackupStore {
    public func requireReachable() async throws {}
    public func requireRoom(for bytes: Int64) async throws {}
}

public struct FolderBackupStore: BackupStore {
    let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public func list() async throws -> [BackupFile] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.subpathsOfDirectory(atPath: folder.path).compactMap { name in
            let path = folder.appendingPathComponent(name).path
            let found: [FileAttributeKey: Any]
            do {
                found = try FileManager.default.attributesOfItem(atPath: path)
            } catch CocoaError.fileReadNoSuchFile {
                return nil
            }
            guard found[.type] as? FileAttributeType == .typeRegular else { return nil }
            return BackupFile(name: name, bytes: (found[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    public func put(_ file: URL, as name: String) async throws {
        let target = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let partial = target.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        try FileManager.default.copyItem(at: file, to: partial)
        try DurableFile.sync(partial)
        guard try DurableFile.digest(of: partial) == DurableFile.digest(of: file) else {
            throw POSIXError(.EIO)
        }
        guard rename(partial.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try DurableFile.sync(target.deletingLastPathComponent())
    }

    public func get(_ name: String, to destination: URL) async throws {
        try FileManager.default.copyItem(
            at: folder.appendingPathComponent(name),
            to: destination
        )
    }

    public func delete(_ name: String) async throws {
        let file = folder.appendingPathComponent(name)
        guard unlink(file.path) != 0 else {
            return try DurableFile.sync(file.deletingLastPathComponent())
        }
        let code = errno
        guard code == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        try await requireReachable()
    }

    public func requireReachable() async throws {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            throw POSIXError(.ENOENT)
        }
    }
}

package enum DurableFile {
    static func digest(of url: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while let piece = try EncryptedFileStore.read(upTo: 1 << 20, from: input) {
            hash.update(data: piece)
        }
        return Data(hash.finalize())
    }

    package static func sync(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
