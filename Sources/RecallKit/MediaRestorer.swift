import Foundation
import RecallDrive
import RecallStorage

public enum RestoreError: Error, Equatable, Sendable, CustomStringConvertible {
    case notEncrypted(String)
    case notOnDrive(String)
    case severalOnDrive(String)

    public var description: String {
        switch self {
        case .notEncrypted(let file): "\(file) is not an encrypted media file."
        case .notOnDrive(let file): "Google Drive has no copy of \(file)."
        case .severalOnDrive(let file): "Google Drive has more than one copy of \(file)."
        }
    }
}

public struct MediaRestorer: Sendable {
    let drive: DriveClient
    let mediaFolder: MediaFolder

    public init(drive: DriveClient, mediaFolder: MediaFolder) {
        self.drive = drive
        self.mediaFolder = mediaFolder
    }

    public func restore(_ file: String) async throws -> Bool {
        guard file.hasSuffix(".enc") else { throw RestoreError.notEncrypted(file) }
        let url = try mediaFolder.url(for: file)
        if FileManager.default.fileExists(atPath: url.path) { return false }
        let copies = try await drive.list().filter { $0.name == file }
        guard let copy = copies.first else { throw RestoreError.notOnDrive(file) }
        guard copies.count == 1 else { throw RestoreError.severalOnDrive(file) }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try await drive.download(copy, to: url)
        return true
    }
}
