import Foundation

extension EncryptedFileStore {
    /// Decrypts a whole media file into memory. Fine for short audio; use
    /// `forEachChunk` or `decryptToTemporaryFile` for long video.
    public func read(_ relativePath: String) throws -> Data {
        var plaintext = Data()
        try forEachChunk(of: relativePath) { plaintext.append($0) }
        return plaintext
    }

    /// Decrypts a media file one chunk at a time and hands each plaintext
    /// chunk to `body`, in order. Only one chunk is in memory at a time.
    ///
    /// Throws, possibly after some chunks were handed out, when the file is
    /// damaged, cut short or encrypted with another key. Treat everything
    /// already handed out as untrusted when that happens.
    public func forEachChunk(of relativePath: String, _ body: (Data) throws -> Void) throws {
        let url = try folder.url(for: relativePath)
        let fileSize = try Self.size(of: url)
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        let headerSize = EncryptedFileFormat.headerSize
        let header = try Self.read(upTo: headerSize, from: input) ?? Data()
        let plainChunkSize = try EncryptedFileFormat.chunkSize(fromHeader: header)
        let overhead = EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
        var offset = headerSize
        var index: UInt64 = 0
        repeat {
            guard let record = try Self.read(upTo: plainChunkSize + overhead, from: input),
                record.count >= overhead
            else {
                throw EncryptedFileError.truncated
            }
            offset += record.count
            let plaintext = try EncryptedFileFormat.open(
                record,
                key: key,
                header: header,
                index: index,
                isFinal: offset == fileSize
            )
            try body(plaintext)
            index += 1
        } while offset < fileSize
    }

    /// Decrypts a media file into a new temporary file for playback, for
    /// example to hand to AVPlayer, which needs a plain file.
    ///
    /// The file is 0600 in a 0700 folder under the system temp folder and
    /// keeps the original extension (such as `.mov`). The caller must delete
    /// it when playback ends, because it holds the plain media.
    ///
    /// A crash can leave such a file behind; `MediaSweep` removes old ones.
    public func decryptToTemporaryFile(_ relativePath: String) throws -> URL {
        let folderURL = playbackFolder
        try FileManager.default.createDirectory(
            at: folderURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // An older folder may have looser permissions, so tighten it each time.
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: folderURL.path
        )
        let plainExtension = Self.plainExtension(of: relativePath)
        let outputURL = folderURL.appendingPathComponent("\(UUID().uuidString).\(plainExtension)")
        let output = try Self.createPrivateFile(at: outputURL)
        do {
            defer { try? output.close() }
            try forEachChunk(of: relativePath) { try output.write(contentsOf: $0) }
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    /// Where plain playback copies go: `recall-playback` in the temp folder.
    public static var defaultPlaybackFolder: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-playback", isDirectory: true)
    }

    /// `media/audio/2026-11-28/ID.m4a.enc` gives `m4a`.
    static func plainExtension(of relativePath: String) -> String {
        let name = URL(fileURLWithPath: relativePath).deletingPathExtension()
        return name.pathExtension.isEmpty ? "bin" : name.pathExtension
    }

    static func size(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
