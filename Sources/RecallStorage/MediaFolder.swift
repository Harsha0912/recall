import CryptoKit
import Darwin
import Foundation

public enum MediaKind: String, CaseIterable, Sendable {
    case audio
    case video
}

public struct MediaFolder: Equatable, Sendable {
    public static let folderName = "media"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public static func id(of dataDirectory: URL) -> String {
        let digest = SHA256.hash(data: Data(dataDirectory.standardizedFileURL.path.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public var root: URL {
        dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    public func url(for relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == Substring(Self.folderName), parts.count > 1,
            !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else {
            throw EncryptedFileError.invalidPath(relativePath)
        }
        return dataDirectory.appendingPathComponent(relativePath)
    }

    public func newRelativePath(kind: MediaKind, date: Date, fileExtension: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date)
        let name = "\(UUID().uuidString).\(fileExtension).\(EncryptedFileFormat.fileExtension)"
        return [Self.folderName, kind.rawValue, day, name].joined(separator: "/")
    }

    func createFolders(for fileURL: URL) throws {
        var folder = fileURL.deletingLastPathComponent()
        var missing: [URL] = []
        while folder.path.count > dataDirectory.path.count {
            missing.append(folder)
            folder = folder.deletingLastPathComponent()
        }
        for url in missing.reversed() {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: url.path
            )
        }
    }

    public func delete(_ relativePath: String) throws {
        let url = try url(for: relativePath)
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    public func hasFiles() -> Bool {
        let digests = dataDirectory.appendingPathComponent("digests", isDirectory: true)
        let sealedDigests =
            (try? FileManager.default.contentsOfDirectory(atPath: digests.path)) ?? []
        return sealedDigests.contains { name in
            name.hasSuffix(".md.enc") || Self.isDigestRecovery(name, in: digests)
        }
            || MediaSweep.files(under: root).contains { path in
                !(path as NSString).lastPathComponent.hasPrefix(".")
            }
    }

    private static func isDigestRecovery(_ name: String, in folder: URL) -> Bool {
        guard name.hasPrefix(".recall-digest."), name.hasSuffix(".recovery") else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 5, UUID(uuidString: String(parts[3])) != nil,
            parts[2].wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
        else { return false }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = .gmt
        date.dateFormat = "yyyy-MM-dd"
        guard date.date(from: String(parts[2])) != nil else { return false }
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let descriptor = open(folder.appendingPathComponent(name).path, flags)
        guard descriptor >= 0 else { return errno != ENOENT && errno != ELOOP }
        defer { close(descriptor) }
        var info = stat()
        let size = EncryptedFileFormat.headerSize
        guard fstat(descriptor, &info) == 0 else { return true }
        guard info.st_mode & S_IFMT == S_IFREG,
            info.st_size >= size + EncryptedFileFormat.nonceSize + EncryptedFileFormat.tagSize
        else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        guard let header = try? handle.read(upToCount: size) else { return true }
        return (try? EncryptedFileFormat.chunkSize(fromHeader: header)) != nil
    }
}
