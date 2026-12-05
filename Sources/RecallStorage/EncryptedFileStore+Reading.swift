import Foundation

extension EncryptedFileStore {
    public func read(_ relativePath: String) throws -> Data {
        var plaintext = Data()
        try forEachChunk(of: relativePath) { plaintext.append($0) }
        return plaintext
    }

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

    public func decryptToTemporaryFile(_ relativePath: String) throws -> URL {
        let folderURL = playbackFolder
        try FileManager.default.createDirectory(
            at: folderURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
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

    public static func playbackFolder(for dataDirectory: URL) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("recall-playback", isDirectory: true)
            .appendingPathComponent(MediaFolder.id(of: dataDirectory), isDirectory: true)
    }

    static func plainExtension(of relativePath: String) -> String {
        let name = URL(fileURLWithPath: relativePath).deletingPathExtension()
        return name.pathExtension.isEmpty ? "bin" : name.pathExtension
    }

    static func size(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
