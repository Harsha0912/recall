import CryptoKit
import Foundation

/// Writes and reads encrypted audio and video files under `<data folder>/media`.
///
/// Files are encrypted with AES-GCM in fixed-size chunks (see
/// `EncryptedFileFormat`), with the media key, which is separate from the
/// database key. Files are 0600 and folders 0700. Store the relative path
/// that `write` returns in the database, for example in `AudioSegment.file`.
///
///     let files = try EncryptedFileStore.open(in: dataDirectory, keyStore: keyStore)
///     let path = try files.write(contentsOf: recordingURL, kind: .audio, startedAt: start,
///                                fileExtension: "m4a")
public struct EncryptedFileStore: Sendable {
    /// One mebibyte. Big enough that the 28 bytes of nonce and tag per chunk
    /// do not matter, small enough to keep memory use flat.
    public static let defaultChunkSize = 1024 * 1024

    public let folder: MediaFolder
    let key: SymmetricKey
    let chunkSize: Int
    public let playbackFolder: URL

    /// `key` must be 32 bytes. Tests pass a small `chunkSize` to get many chunks.
    public init(
        dataDirectory: URL,
        key: Data,
        chunkSize: Int = defaultChunkSize,
        playbackFolder: URL = defaultPlaybackFolder
    ) throws {
        guard key.count == DatabaseKey.byteCount else {
            throw StorageError.badKeyLength(key.count)
        }
        precondition(chunkSize > 0 && chunkSize <= EncryptedFileFormat.maximumChunkSize)
        self.folder = MediaFolder(dataDirectory: dataDirectory)
        self.key = SymmetricKey(data: key)
        self.chunkSize = chunkSize
        self.playbackFolder = playbackFolder
    }

    /// The store for `dataDirectory` with the media key from `keyStore`.
    ///
    /// Makes the media key on first use. If media files already exist but
    /// the key is gone, throws `keyMissingForExistingMedia` instead, for the
    /// same reason as the database key: a new key cannot open old files.
    /// Making the key happens under `ProcessLock.keyCreation`, like the database key.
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

    /// Encrypts the plain file at `plainURL` into a new media file, reading
    /// it one chunk at a time. Returns the new file's relative path. The
    /// plain file is left alone; delete it yourself once this returns.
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

    /// Encrypts `data` into a new media file. Returns its relative path.
    public func write(
        _ data: Data,
        kind: MediaKind,
        startedAt: Date,
        fileExtension: String
    ) throws -> String {
        var offset = data.startIndex
        return try write(kind: kind, startedAt: startedAt, fileExtension: fileExtension) {
            guard offset < data.endIndex else { return nil }
            let end = min(offset + chunkSize, data.endIndex)
            defer { offset = end }
            return data.subdata(in: offset..<end)
        }
    }

    /// Deletes one media file. A file that is already gone is not an error.
    public func delete(_ relativePath: String) throws {
        try folder.delete(relativePath)
    }

    /// Writes chunks from `nextPiece` until it returns nil.
    ///
    /// It writes to a hidden `.partial` file first and renames it at the
    /// end, so a crash never leaves a half-written file at the final path.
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
        let finalURL = try folder.url(for: relativePath)
        try folder.createFolders(for: finalURL)
        let partialURL = finalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(finalURL.lastPathComponent).partial")
        let output = try Self.createPrivateFile(at: partialURL)
        do {
            defer { try? output.close() }
            let header = EncryptedFileFormat.makeHeader(chunkSize: chunkSize)
            try output.write(contentsOf: header)
            // Read one piece ahead, so we know which piece is the last.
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
        } catch {
            try? FileManager.default.removeItem(at: partialURL)
            throw error
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return relativePath
    }

    /// Creates an empty file that only this user can read (0600), and opens it.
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

    /// Reads up to `count` bytes. Returns nil at the end of the file.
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
