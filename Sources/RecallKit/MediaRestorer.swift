import Foundation
import RecallDrive
import RecallStorage

public enum RestoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case notEncrypted(String)
    case notOnDrive(String)
    case severalOnDrive(String)
    case incompleteOnDrive(String)

    public var description: String {
        switch self {
        case .notEncrypted(let file): "\(file) is not an encrypted media file."
        case .notOnDrive(let file): "Google Drive has no copy of \(file)."
        case .severalOnDrive(let file): "Google Drive has more than one copy of \(file)."
        case .incompleteOnDrive(let file):
            "Google Drive's copy of \(file) has no ID, size or checksum."
        }
    }
}

extension DriveFile {
    func isOlder(than other: DriveFile) -> Bool {
        (createdTime ?? "", id) < (other.createdTime ?? "", other.id)
    }

    static func onlyCopy(of file: String, in listed: [DriveFile]) throws -> DriveFile {
        let copies = listed.filter { $0.name == file }
        guard let copy = copies.first else { throw RestoreError.notOnDrive(file) }
        guard copies.count == 1 else { throw RestoreError.severalOnDrive(file) }
        let id = copy.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, (copy.size ?? 0) > 0, !(copy.md5Checksum ?? "").isEmpty else {
            throw RestoreError.incompleteOnDrive(file)
        }
        return copy
    }
}

public struct MediaRestorer: Sendable {
    let connect: @Sendable () async throws -> DriveClient
    let mediaFolder: MediaFolder
    let find: @Sendable (DriveClient, String) async throws -> DriveFile

    init(
        connect: @escaping @Sendable () async throws -> DriveClient,
        mediaFolder: MediaFolder,
        find: @escaping @Sendable (DriveClient, String) async throws -> DriveFile
    ) {
        self.connect = connect
        self.mediaFolder = mediaFolder
        self.find = find
    }

    public init(drive: DriveClient, mediaFolder: MediaFolder) {
        self.init(connect: { drive }, mediaFolder: mediaFolder) { drive, file in
            try DriveFile.onlyCopy(of: file, in: try await drive.list())
        }
    }

    public func restore(_ file: String) async throws -> Bool {
        guard file.hasSuffix(".enc") else { throw RestoreError.notEncrypted(file) }
        let url = try mediaFolder.url(for: file)
        if FileManager.default.fileExists(atPath: url.path) { return false }
        let drive = try await connect()
        let copy = try await find(drive, file)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try await drive.download(copy, to: url)
        return true
    }
}
