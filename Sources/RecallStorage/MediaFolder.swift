import Foundation

/// The kinds of media file Recall keeps. The raw value is the folder name.
public enum MediaKind: String, CaseIterable, Sendable {
    case audio
    case video
}

/// Where encrypted media files live: `<data folder>/media/<kind>/<yyyy-mm-dd>/`.
///
/// Paths stored in the database are relative to the data folder, such as
/// `media/audio/2026-11-28/5F1C….m4a.enc`, so moving the whole data folder
/// keeps them valid. This type needs no key, so deleting files works even
/// when the media key cannot be read.
public struct MediaFolder: Equatable, Sendable {
    public static let folderName = "media"

    public let dataDirectory: URL

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    /// `<data folder>/media`.
    public var root: URL {
        dataDirectory.appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// The full location of a stored relative path.
    ///
    /// Throws when the path tries to leave the media folder (an absolute
    /// path or a `..` part), so a damaged database row can never make us
    /// read or delete some other file.
    public func url(for relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == Substring(Self.folderName), parts.count > 1,
            !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else {
            throw EncryptedFileError.invalidPath(relativePath)
        }
        return dataDirectory.appendingPathComponent(relativePath)
    }

    /// A new, unused relative path for a file of `kind` that starts at `date`.
    /// The day folder uses local time, the way people think about days.
    public func newRelativePath(kind: MediaKind, date: Date, fileExtension: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date)
        let name = "\(UUID().uuidString).\(fileExtension).\(EncryptedFileFormat.fileExtension)"
        return [Self.folderName, kind.rawValue, day, name].joined(separator: "/")
    }

    /// Makes every folder from `media` down to the file's day folder, each
    /// readable by this user only (0700).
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

    /// Deletes one file. A file that is already gone is not an error.
    public func delete(_ relativePath: String) throws {
        let url = try url(for: relativePath)
        do {
            try FileManager.default.removeItem(at: url)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }

    /// True when at least one file sits anywhere under `media`.
    public func hasFiles() -> Bool {
        guard let walker = FileManager.default.enumerator(atPath: root.path) else { return false }
        while let path = walker.nextObject() as? String {
            var isFolder: ObjCBool = false
            let full = root.appendingPathComponent(path).path
            if FileManager.default.fileExists(atPath: full, isDirectory: &isFolder),
                !isFolder.boolValue
            {
                return true
            }
        }
        return false
    }
}
