import CryptoKit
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
        let digests = dataDirectory.appendingPathComponent("digests").path
        let sealedDigests = (try? FileManager.default.contentsOfDirectory(atPath: digests)) ?? []
        return sealedDigests.contains { $0.hasSuffix(".md.enc") }
            || MediaSweep.files(under: root).contains { path in
                !(path as NSString).lastPathComponent.hasPrefix(".")
            }
    }
}
