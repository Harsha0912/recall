import CryptoKit
import Darwin
import Foundation

public struct EncryptedFileStore: Sendable {
    public static let defaultChunkSize = 1024 * 1024

    public let folder: MediaFolder
    let key: SymmetricKey
    let chunkSize: Int
    public let playbackFolder: URL

    public init(
        dataDirectory: URL,
        key: Data,
        chunkSize: Int = defaultChunkSize,
        playbackFolder: URL? = nil
    ) throws {
        guard key.count == DatabaseKey.byteCount else {
            throw StorageError.badKeyLength(key.count)
        }
        precondition(chunkSize > 0 && chunkSize <= EncryptedFileFormat.maximumChunkSize)
        self.folder = MediaFolder(dataDirectory: dataDirectory)
        self.key = SymmetricKey(data: key)
        self.chunkSize = chunkSize
        self.playbackFolder = playbackFolder ?? Self.playbackFolder(for: dataDirectory)
    }

    public static func open(
        in dataDirectory: URL,
        keyStore: KeyStore
    ) throws -> EncryptedFileStore {
        let folder = MediaFolder(dataDirectory: dataDirectory)
        if let key = try keyStore.readKey(named: .media) {
            return try EncryptedFileStore(dataDirectory: dataDirectory, key: key)
        }
        let key = try ProcessLock.keyCreation.held(in: dataDirectory) {
            if let key = try keyStore.readKey(named: .media) {
                return key
            }
            if folder.hasFiles() {
                throw EncryptedFileError.keyMissingForExistingMedia(path: folder.root.path)
            }
            return try keyStore.loadOrCreateKey(named: .media)
        }
        return try EncryptedFileStore(dataDirectory: dataDirectory, key: key)
    }

    public func write(
        contentsOf plainURL: URL,
        kind: MediaKind,
        startedAt: Date,
        fileExtension: String
    ) throws -> String {
        let input = try FileHandle(forReadingFrom: plainURL)
        defer { try? input.close() }
        return try write(kind: kind, startedAt: startedAt, fileExtension: fileExtension) {
            try Self.read(upTo: chunkSize, from: input)
        }
    }

    public func write(
        _ data: Data,
        kind: MediaKind,
        startedAt: Date,
        fileExtension: String
    ) throws -> String {
        let relativePath = folder.newRelativePath(
            kind: kind,
            date: startedAt,
            fileExtension: fileExtension
        )
        try write(data, at: relativePath, holdingFor: relativePath)
        return relativePath
    }

    public func delete(_ relativePath: String) throws {
        try folder.delete(relativePath)
    }

    package func encryptedBytes(for plaintext: Int) -> Int64? {
        guard plaintext >= 0 else { return nil }
        let chunks = (max(1, plaintext) - 1) / chunkSize + 1
        let overhead = EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
        let header = EncryptedFileFormat.headerSize
        guard chunks <= (Int.max - header - plaintext) / overhead else { return nil }
        return Int64(header + plaintext + chunks * overhead)
    }

    public func write(_ data: Data, at relativePath: String) throws {
        try write(data, at: relativePath, holdingFor: nil)
    }

    func write(_ data: Data, at relativePath: String, holdingFor row: String?) throws {
        var offset = data.startIndex
        try write(at: relativePath, holdingFor: row) {
            guard offset < data.endIndex else { return nil }
            let end = min(offset + chunkSize, data.endIndex)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }
    }

    private func write(
        kind: MediaKind,
        startedAt: Date,
        fileExtension: String,
        nextPiece: () throws -> Data?
    ) throws -> String {
        let relativePath = folder.newRelativePath(
            kind: kind,
            date: startedAt,
            fileExtension: fileExtension
        )
        try write(at: relativePath, holdingFor: relativePath, nextPiece: nextPiece)
        return relativePath
    }

    private func write(
        at relativePath: String,
        holdingFor row: String?,
        nextPiece: () throws -> Data?
    ) throws {
        let finalURL = try folder.url(for: relativePath)
        try folder.createFolders(for: finalURL)
        let (partialURL, output) = try UnsavedMedia.createLocked(
            in: finalURL.deletingLastPathComponent()
        )
        var lock: Int32 = -1
        defer { if lock >= 0 { Darwin.close(lock) } }
        do {
            let header = EncryptedFileFormat.makeHeader(chunkSize: chunkSize)
            try output.write(contentsOf: header)
            var current = try nextPiece() ?? Data()
            var index: UInt64 = 0
            while true {
                let following = try nextPiece()
                try output.write(
                    contentsOf: try EncryptedFileFormat.seal(
                        current,
                        key: key,
                        header: header,
                        index: index,
                        isFinal: following == nil
                    )
                )
                guard let following else { break }
                current = following
                index += 1
            }
            try output.synchronize()
            lock = fcntl(output.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            try output.close()
            do {
                try NewFile.place(partialURL, at: finalURL, in: folder.dataDirectory)
            } catch let error as POSIXError where error.code == .EEXIST {
                throw CocoaError(.fileWriteFileExists)
            }
            if let row, lock >= 0 {
                UnsavedMedia.hold(row, descriptor: lock)
                lock = -1
            }
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: partialURL)
            throw error
        }
    }

    static func createPrivateFile(at url: URL) throws -> FileHandle {
        let descriptor = Darwin.open(
            url.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
            mode_t(0o600)
        )
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    static func read(upTo count: Int, from handle: FileHandle) throws -> Data? {
        try read(upTo: count) { try handle.read(upToCount: $0) }
    }

    static func read(upTo count: Int, next: (Int) throws -> Data?) throws -> Data? {
        var result = Data()
        while result.count < count {
            let more = try autoreleasepool { try next(count - result.count) }
            guard let more, !more.isEmpty else { break }
            if result.isEmpty, more.count == count { return more }
            result.append(more)
        }
        return result.isEmpty ? nil : result
    }
}
