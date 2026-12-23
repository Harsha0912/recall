import Darwin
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
        Self.removeAbandonedPlayback(in: folderURL)
        let plainExtension = Self.plainExtension(of: relativePath)
        let outputURL = folderURL.appendingPathComponent(
            "\(getpid())_\(UUID().uuidString).\(plainExtension)"
        )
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

    @discardableResult
    package static func removeAbandonedPlayback(in folder: URL) -> MediaSweepReport {
        var report = MediaSweepReport()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where isAbandonedPlayback(name) {
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                info.st_uid == geteuid(), info.st_nlink == 1
            else { continue }
            if unlink(url.path) == 0 {
                report.removed += 1
            } else if errno != ENOENT {
                report.errors.append("\(name): \(POSIXErrorCode(rawValue: errno) ?? .EIO)")
            }
        }
        return report
    }

    static func isAbandonedPlayback(_ name: String) -> Bool {
        let parts = name.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let owner = pid_t(parts[0]), owner > 0, String(owner) == parts[0]
        else {
            return false
        }
        let copy = parts[1].split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard copy.count == 2, !copy[1].isEmpty, UUID(uuidString: String(copy[0])) != nil else {
            return false
        }
        return kill(owner, 0) != 0 && errno == ESRCH
    }

    static func plainExtension(of relativePath: String) -> String {
        let name = URL(fileURLWithPath: relativePath).deletingPathExtension()
        return name.pathExtension.isEmpty ? "bin" : name.pathExtension
    }

    package static func size(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}
