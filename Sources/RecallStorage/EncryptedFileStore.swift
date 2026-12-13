import CryptoKit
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
            let receipts = dataDirectory.appendingPathComponent("drive-receipts")
            if folder.hasFiles() || FileManager.default.fileExists(atPath: receipts.path) {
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
        try write(data, at: relativePath)
        return relativePath
    }

    public func delete(_ relativePath: String) throws {
        try folder.delete(relativePath)
    }

    public func write(_ data: Data, at relativePath: String) throws {
        var offset = data.startIndex
        try write(at: relativePath) {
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
        try write(at: relativePath, nextPiece: nextPiece)
        return relativePath
    }

    private func write(at relativePath: String, nextPiece: () throws -> Data?) throws {
        let finalURL = try folder.url(for: relativePath)
        try folder.createFolders(for: finalURL)
        let partialURL = finalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(finalURL.lastPathComponent).partial")
        let output = try Self.createPrivateFile(at: partialURL)
        do {
            defer { try? output.close() }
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
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            throw error
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
    }

    static func createPrivateFile(at url: URL) throws -> FileHandle {
        guard
            FileManager.default.createFile(
                atPath: url.path,
                contents: nil,
                attributes: [.posixPermissions: 0o600]
            )
        else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return try FileHandle(forWritingTo: url)
    }

    static func read(upTo count: Int, from handle: FileHandle) throws -> Data? {
        var result = Data()
        while result.count < count {
            guard let more = try handle.read(upToCount: count - result.count), !more.isEmpty else {
                break
            }
            result.append(more)
        }
        return result.isEmpty ? nil : result
    }
}
